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
    @Published var adminUnlocked = false
    @Published var rulesVersion = 0   // bumps when rules change, so screens re-filter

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
        feed.onChanged = { [weak self] in Task { @MainActor in self?.offer(self?.feed.content()) } }
        // Admin rules (blocked / trusted / extra artists) first, then the store catalogue; re-filter everything after each.
        Task {
            await whitelist.rules.refresh()
            whitelist.rulesChanged(); rulesVersion += 1
            await whitelist.refresh()
            rulesVersion += 1
        }
    }

    nonisolated static func ks(_ t: Track) -> KosherSong {
        KosherSong(id: t.id, title: t.title, artists: t.artists.map(\.name), musicVideoType: t.videoType, thumbnail: t.thumb)
    }
    nonisolated static func ka(_ a: AlbumItem) -> KosherAlbum {
        KosherAlbum(id: a.id, title: a.title, artists: a.artists.map(\.name), year: a.year, thumbnail: a.thumb)
    }
    static func track(_ s: KosherSong) -> Track {
        Track(id: s.id, title: s.title, artists: s.artists.map { ArtistRef(name: $0, id: "") }, album: nil,
              thumb: s.thumbnail ?? "", duration: 0, videoType: s.musicVideoType)
    }
    static func album(_ a: KosherAlbum) -> AlbumItem {
        AlbumItem(id: a.id, title: a.title, artists: a.artists.map { ArtistRef(name: $0, id: "") }, year: a.year, thumb: a.thumbnail ?? "")
    }

    func ok(_ t: Track) -> Bool {
        if t.videoType == "video" && !Prefs.shared.musicVideos { return false }
        return whitelist.allowsSong(Kosher.ks(t))
    }
    func okSong(_ s: KosherSong) -> Bool { (s.musicVideoType != "video" || Prefs.shared.musicVideos) && whitelist.allowsSong(s) }
    func okAlbum(_ a: KosherAlbum) -> Bool { whitelist.allows(.album(a)) }
    func okItem(_ i: KosherFeedItem) -> Bool {
        switch i { case let .song(s): return okSong(s); case let .album(a): return okAlbum(a); case let .artist(a): return whitelist.allows(.artist(name: a.title)) }
    }
    func ok(_ a: AlbumItem) -> Bool { whitelist.allows(.album(Kosher.ka(a))) }
    func ok(_ a: ArtistItem) -> Bool { whitelist.allows(.artist(name: a.name)) }
    func filter(_ r: SearchResults) -> SearchResults {
        SearchResults(songs: r.songs.filter(ok), albums: r.albums.filter(ok), artists: r.artists.filter(ok))
    }

    func loadHome() {
        home = feed.content()
        Task { await feed.load(startedAt: nowMillis()); offer(feed.content()) }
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
        await feed.load(startedAt: 0); if let c = feed.content() { home = c }; pendingHome = nil
        await rules
    }
    func refreshRules() async {
        await whitelist.rules.refresh()
        whitelist.rulesChanged(); rulesVersion += 1
    }

    /// Kosher artist names for what's typed. The list of names is prepared once, and again when the rules or switches change.
    func suggestions(_ q: String) -> [String] {
        let key = "\(rulesVersion) \(femaleMusic) \(filterEnabled)"
        if names == nil || namesKey != key { names = KosherSearch.ArtistIndex(whitelist: whitelist); namesKey = key }
        return names!.suggest(q)
    }
    private var names: KosherSearch.ArtistIndex?
    private var namesKey = ""

    func unlock(_ pw: String) -> Bool { let ok = whitelist.rules.tryUnlock(pw); adminUnlocked = ok; return ok }
    func lock() { whitelist.rules.lockAdmin(); adminUnlocked = false; filterEnabled = true }
}
