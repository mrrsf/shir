import Foundation
import ShirKosher

/// Wraps the ShirKosher package (1:1 port of the Kotlin filter) for the app's own models.
@MainActor
final class Kosher: ObservableObject {
    static let shared = Kosher()
    let settings = UserDefaultsKosherSettings()
    let whitelist: KosherWhitelist
    let feed: KosherHomeFeed
    @Published var home: KosherHomeFeed.Content?
    @Published var pendingHome: KosherHomeFeed.Content?   // fresh feed waiting; never swapped in under the user's finger
    @Published var femaleMusic: Bool { didSet { settings.kosherFemaleMusic = femaleMusic; objectWillChange.send() } }
    @Published var filterEnabled: Bool { didSet { settings.kosherFilterEnabled = filterEnabled } }
    /// Stays unlocked on this phone after the password was entered once, until "Lock admin" or a new admin password.
    @Published var adminUnlocked = UserDefaults.standard.bool(forKey: "adminDevice")
    private func checkAdmin() {
        guard adminUnlocked else { return }
        let now = whitelist.rules.current().adminPasswordHash, was = UserDefaults.standard.string(forKey: "adminHash")
        if was == nil { UserDefaults.standard.set(now, forKey: "adminHash") } else if was != now { lock() }
    }
    @Published var rulesVersion = 0 { didSet { SpotifyImport.shared.rulesChanged() } }   // bumps when rules change, so screens re-filter

    init() {
        whitelist = KosherWhitelist(settings: settings)
        femaleMusic = settings.kosherFemaleMusic
        filterEnabled = settings.kosherFilterEnabled
        feed = KosherHomeFeed(whitelist: whitelist) { q, filter in
            let type: String
            switch filter { case .artist: type = "artist"; case .song: type = "song"; case .album: type = "album"; case .video: type = "video" }
            let r = try await Backend.shared.search(q, type)
            return KosherSearchResults(
                artists: r.artists.map { KosherArtist(id: $0.id, title: $0.name, thumbnail: $0.thumb) },
                songs: r.songs.map { Kosher.ks($0) },
                albums: r.albums.map { Kosher.ka($0) })
        }
        feed.onChanged = { [weak self] in Task { @MainActor in self?.offer(self?.feedNow()) } }
        // Admin rules (blocked / trusted / extra artists) first, then the store catalogue; re-filter everything after each.
        Task {
            await whitelist.rules.refresh(); _ = await loadAllowed(); checkAdmin()
            whitelist.rulesChanged(); rulesVersion += 1
            await whitelist.refresh()
            rulesVersion += 1
        }
    }

    nonisolated static func ks(_ t: Track) -> KosherSong {
        KosherSong(id: t.id, title: t.title, artists: t.artists.map(\.name), musicVideoType: t.videoType, thumbnail: t.thumb, album: t.album?.name, artistIds: t.artists.map { Uploads.filterID($0.id) })
    }

    // MARK: No singing
    // Piano, karaoke, relaxation and other instrumental recordings are kept out everywhere: YouTube often credits them to
    // the singer who wrote the song (e.g. the "Key Notes" piano albums under Abie Rotenberg), so the artist check alone
    // lets them through and you hear no words.
    nonisolated static let noVocalsPattern = try! NSRegularExpression(
        pattern: #"\b(instrumentals?|karaoke|piano|minus one|playback|backing tracks?|music box|lullab\w*|relax\w*|sleep music|meditation|no vocals|without vocals|key notes)\b|ללא מילים|בלי מילים|כלי נגינה|פסנתר|קריוקי"#,
        options: [.caseInsensitive])
    nonisolated static func noVocals(_ title: String, _ album: String?) -> Bool {
        let text = title + " " + (album ?? "")
        return noVocalsPattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
    /// Songs hidden with "No singing" (from a song's menu), kept on this phone. Starts with the one that slipped through.
    @Published private(set) var noSinging: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "noSinging") ?? ["77FsST1bUI0"])
    func hideNoSinging(_ t: Track) {
        noSinging.insert(t.id); UserDefaults.standard.set(Array(noSinging), forKey: "noSinging")
        rulesVersion += 1
        if Player.shared.current?.id == t.id { Player.shared.next() }
    }
    func singing(_ id: String, _ title: String, _ album: String?) -> Bool { !noSinging.contains(id) && !Kosher.noVocals(title, album) }
    nonisolated static func ka(_ a: AlbumItem) -> KosherAlbum {
        KosherAlbum(id: a.id, title: a.title, artists: a.artists.map(\.name), year: a.year, thumbnail: a.thumb, artistIds: a.artists.map { Uploads.filterID($0.id) })
    }
    private static func refs(_ names: [String], _ ids: [String]?) -> [ArtistRef] {
        names.enumerated().map { i, n in ArtistRef(name: n, id: ids.flatMap { $0.indices.contains(i) ? $0[i] : nil } ?? "") }
    }
    static func track(_ s: KosherSong) -> Track {
        Track(id: s.id, title: s.title, artists: refs(s.artists, s.artistIds), album: nil,
              thumb: s.thumbnail ?? "", duration: 0, videoType: s.musicVideoType)
    }
    static func album(_ a: KosherAlbum) -> AlbumItem {
        AlbumItem(id: a.id, title: a.title, artists: refs(a.artists, a.artistIds), year: a.year, thumb: a.thumbnail ?? "")
    }

    func ok(_ t: Track) -> Bool {
        if t.videoType == "video" && !Prefs.shared.musicVideos { return false }
        guard singing(t.id, t.title, t.album?.name), !mixedUp(t.artists.map(\.id), t.id) else { return false }
        if approved(t.id) || whitelist.allowsSong(Kosher.ks(t)) { return true }
        // Saved by an older Shir, which didn't keep the artist's ID: your own liked and downloaded songs go by name.
        return t.artists.contains { $0.id.isEmpty } && (Library.shared.isLiked(t) || Library.shared.isDownloaded(t))
            && !whitelist.isBlockedSong(t.id) && whitelist.artistsAllowed(t.artists.map(\.name))
    }
    func okSong(_ s: KosherSong) -> Bool { (s.musicVideoType != "video" || Prefs.shared.musicVideos) && singing(s.id, s.title, s.album) && !mixedUp(s.artistIds ?? [], s.id) && (approved(s.id) || whitelist.allowsSong(s)) }
    func okAlbum(_ a: KosherAlbum) -> Bool { !Kosher.noVocals(a.title, nil) && !mixedUp(a.artistIds ?? [], a.id) && whitelist.allows(.album(a)) }
    func okItem(_ i: KosherFeedItem) -> Bool {
        switch i { case let .song(s): return okSong(s); case let .album(a): return okAlbum(a); case let .artist(a): return whitelist.allows(.artist(name: a.title, id: a.id)) }
    }
    func ok(_ a: AlbumItem) -> Bool { !Kosher.noVocals(a.title, nil) && !mixedUp(a.artists.map(\.id), a.id) && whitelist.allows(.album(Kosher.ka(a))) }
    func ok(_ a: ArtistItem) -> Bool { whitelist.allows(.artist(name: a.name, id: Uploads.filterID(a.id))) }
    func filter(_ r: SearchResults) -> SearchResults {
        SearchResults(songs: r.songs.filter(ok), albums: r.albums.filter(ok), artists: r.artists.filter(ok))
    }

    /// Home as YouTube has it, plus what was added on the admin page.
    private func feedNow() -> KosherHomeFeed.Content? { feed.content().map(Uploads.shared.onHome) }
    /// Music was added or taken away: open searches look again, and Home has it next time.
    func uploadsChanged() { rulesVersion += 1; offer(feedNow()); SpotifyImport.shared.useAdded() }
    func loadHome() {
        home = feedNow()
        Task { await feed.load(startedAt: nowMillis()); offer(feedNow()) }
    }
    /// First feed shows straight away; later ones wait behind a "New picks" button.
    func offer(_ c: KosherHomeFeed.Content?) {
        guard let c, c != home else { return }
        if home == nil { home = c } else { pendingHome = c }
    }
    func applyPending() { if let p = pendingHome { home = p; pendingHome = nil } }
    func refreshNow() async {
        // Also quietly re-read the admin rules; if that fails the last saved rules stay in use.
        async let rules: Void = refreshRules()
        await feed.load(startedAt: 0); if let c = feedNow() { home = c }; pendingHome = nil
        await rules
    }
    func refreshRules() async {
        await whitelist.rules.refresh(); _ = await loadAllowed(); checkAdmin()
        whitelist.rulesChanged(); rulesVersion += 1
    }

    /// While you search: the newest kosher list, at most every 30 seconds, so a singer who was just added is found
    /// without a relaunch. Screens only change when the list did.
    func freshen() {
        Uploads.shared.refresh(after: 30)
        guard Date().timeIntervalSince(freshened) > 30 else { return }
        freshened = Date()
        Task {
            let before = whitelist.rules.current()
            await whitelist.rules.refresh()
            let more = await loadAllowed()
            if more || whitelist.rules.current() != before { whitelist.rulesChanged(); rulesVersion += 1 }
        }
    }
    private var freshened = Date.distantPast

    // MARK: Single songs the admin approved
    // For when YouTube leaves out the trusted singer who's on a song, so its credits alone would keep it out.
    private(set) var allowedSongs = Set(UserDefaults.standard.stringArray(forKey: "allowedSongs") ?? [])
    /// YouTube sometimes puts several singers with one name on one page (every "TAI"). From such a page (its UC… ID is in this
    /// list) only the songs in allowedSongs and the releases in this list (MPRE… IDs) show, so nothing new slips in.
    private var picked = Set(UserDefaults.standard.stringArray(forKey: "pickedOnly") ?? [])
    private func mixedUp(_ artists: [String], _ id: String) -> Bool { !picked.isEmpty && artists.contains(where: picked.contains) && !approved(id) && !picked.contains(id) }
    private func approved(_ id: String) -> Bool { allowedSongs.contains(id) && !whitelist.isBlockedSong(id) }
    /// Reads the list; if that fails the last one stays in use. True if it changed.
    private func loadAllowed() async -> Bool {
        var r = URLRequest(url: URL(string: KosherRemoteRules.rulesURL.absoluteString + "?mask.fieldPaths=allowedSongs&mask.fieldPaths=pickedOnly")!)
        r.cachePolicy = .reloadIgnoringLocalCacheData; r.timeoutInterval = 15
        guard let (d, a) = try? await URLSession.shared.data(for: r), (a as? HTTPURLResponse)?.statusCode == 200, let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return false }
        func list(_ k: String) -> Set<String> { let f = (j["fields"] as? [String: Any])?[k] as? [String: Any]; return Set(((f?["arrayValue"] as? [String: Any])?["values"] as? [[String: Any]] ?? []).compactMap { $0["stringValue"] as? String }) }
        let new = list("allowedSongs"), only = list("pickedOnly")
        guard new != allowedSongs || only != picked else { return false }
        allowedSongs = new; UserDefaults.standard.set(new.sorted(), forKey: "allowedSongs")
        picked = only; UserDefaults.standard.set(only.sorted(), forKey: "pickedOnly"); return true
    }

    /// Kosher artist names for what's typed. The list of names is prepared once, and again when the rules or switches change.
    func suggestions(_ q: String) -> [String] {
        let key = "\(rulesVersion) \(femaleMusic) \(filterEnabled)"
        if names == nil || namesKey != key { names = KosherSearch.ArtistIndex(whitelist: whitelist); namesKey = key }
        return names!.suggest(q)
    }
    private var names: KosherSearch.ArtistIndex?
    private var namesKey = ""

    func unlock(_ pw: String) -> Bool {
        let ok = whitelist.rules.tryUnlock(pw); adminUnlocked = ok
        if ok { UserDefaults.standard.set(true, forKey: "adminDevice"); UserDefaults.standard.set(whitelist.rules.current().adminPasswordHash, forKey: "adminHash") }
        return ok
    }
    func lock() { whitelist.rules.lockAdmin(); adminUnlocked = false; filterEnabled = true; ["adminDevice", "adminHash"].forEach(UserDefaults.standard.removeObject) }
    /// The admin's own phone: unlocked with the admin password once (Settings), until locked again. Only it gets the
    /// "No singing" and "Wrong lyrics" tools; friends never see them.
    var isAdminDevice: Bool { adminUnlocked || UserDefaults.standard.bool(forKey: "adminDevice") }
}
