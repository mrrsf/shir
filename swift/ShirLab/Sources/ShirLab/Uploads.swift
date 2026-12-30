import Foundation
import ShirKosher
import UIKit

/// Music added on the Shir admin page, for songs YouTube Music doesn't have. Everyone signed in can stream it, and it shows
/// where YouTube's music does: search, album pages, the singer's own page and new releases. The kosher filter judges it by the
/// singers' names like anything else.
/// Details: Firestore "uploads"; sound: Firebase Storage, only for signed-in accounts (the rules decide).
/// IDs: song "shirup-…", album "MPREup-…" (so the app treats it as a real album), singers YouTube doesn't have "shirup-a-…".
@MainActor final class Uploads {
    static let shared = Uploads()
    struct Song: Codable, Sendable { var id: String; var title: String; var artists: [ArtistRef]; var duration: Int; var size: Int }
    struct Album: Codable, Sendable {
        var id: String; var title: String; var artists: [ArtistRef]; var year: String; var kind: String; var thumb: String; var songs: [Song]
        var addedAt: Double? = nil
        var date: String? = nil         // when it really came out, "2026-09-18" (looked up by Shir Admin)
        var before: String? = nil       // the singer's next older release on YouTube, which gives an order but no dates
        /// When it's news: its release date if known, else when it was added.
        var newsAt: Double { date.flatMap { try? Date($0 + "T12:00:00Z", strategy: .iso8601) }.map { $0.timeIntervalSince1970 * 1000 } ?? addedAt ?? 0 }
        var item: AlbumItem { AlbumItem(id: id, title: title, artists: artists, year: year.isEmpty ? nil : year, thumb: thumb, kind: kind) }
        var tracks: [Track] { songs.map(track) }
        func track(_ s: Song) -> Track {
            Track(id: s.id, title: s.title, artists: s.artists, album: AlbumRef(id: id, name: title), thumb: thumb, duration: s.duration, videoType: "song")
        }
    }
    private(set) var list: [Album] = []
    /// What's on the server, and first the songs this phone's owner added from Files (OwnSongs), which show in the same places.
    var all: [Album] { OwnSongs.shared.albums + list }
    var tracks: [Track] { all.flatMap(\.tracks) }

    /// A song added only on a phone, whose file is gone (or never was here: the account carries the lists to other phones),
    /// is the same song from the server if it was added for everyone too. nil = nothing to play. Other songs stay as they are.
    func still(_ t: Track) -> Track? {
        guard OwnSongs.isOwn(t.id), !Library.shared.hasAudio(t.id) else { return t }
        func n(_ s: String) -> String { KosherWhitelist.normalize(s) }
        return list.lazy.flatMap(\.tracks).first { x in n(x.title) == n(t.title) && x.artists.contains { a in t.artists.contains { n($0.name) == n(a.name) } } }
    }

    nonisolated static func isUpload(_ songId: String) -> Bool { songId.hasPrefix("shirup-") }
    nonisolated static func isUpload(album id: String) -> Bool { id.hasPrefix("MPREup-") }
    nonisolated static func isUpload(artist id: String) -> Bool { id.hasPrefix("shirup-a-") }
    /// The artist ID as the kosher filter should see it: ours says nothing about who the singer is, so only the name counts.
    nonisolated static func filterID(_ id: String) -> String { isUpload(artist: id) ? "" : id }

    // MARK: The list
    private static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("uploads.json")
    private static let documents = "https://firestore.googleapis.com/v1/projects/shir-project/databases/(default)/documents"
    private var asked = Date.distantPast
    private var asking: Task<Void, Never>?

    private init() {
        if let d = try? Data(contentsOf: Self.file), let l = try? JSONDecoder().decode([Album].self, from: d) { list = l }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Uploads.shared.refresh(after: 120) }
        }
        Task { try? await Task.sleep(nanoseconds: 1_500_000_000); self.refresh(after: 0) }
    }
    /// Looks for newly added music, unless it was done in the last `after` seconds.
    func refresh(after: Double) {
        guard Date().timeIntervalSince(asked) > after, asking == nil, Account.shared.signedIn else { return }
        asking = Task { await load(); asking = nil }
    }
    private func load() async {
        // The admin's phone also gets what's marked "Only me"; anyone else asking for that is refused.
        var got: [Album]?
        if Kosher.shared.isAdminDevice { got = await query(sharedOnly: false) }
        if got == nil { got = await query(sharedOnly: true) }
        guard let got else { return }     // no network: keep what we have
        asked = Date(); defer { Library.shared.tidyOwn() }
        let new = got.sorted { ($0.addedAt ?? 0) > ($1.addedAt ?? 0) }
        guard let d = try? Self.stable.encode(new), d != (try? Self.stable.encode(list)) else { return }
        list = new
        try? FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: Self.file, options: .atomic)
        Backend.shared.addLog("uploads: \(new.count) albums and singles")
        Kosher.shared.uploadsChanged()
    }
    private static let stable: JSONEncoder = { let e = JSONEncoder(); e.outputFormatting = .sortedKeys; return e }()
    private func query(sharedOnly: Bool) async -> [Album]? {
        guard let token = try? await Account.shared.token() else { return nil }
        var q: [String: Any] = ["from": [["collectionId": "uploads"]]]
        if sharedOnly { q["where"] = ["fieldFilter": ["field": ["fieldPath": "shared"], "op": "EQUAL", "value": ["booleanValue": true]]] }
        var r = URLRequest(url: URL(string: Self.documents + ":runQuery")!)
        r.httpMethod = "POST"; r.timeoutInterval = 15
        r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization"); r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["structuredQuery": q])
        guard let (d, h) = try? await URLSession.shared.data(for: r), (h as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return Self.read(d)
    }
    nonisolated static func read(_ d: Data) -> [Album]? {
        guard let rows = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return nil }
        return rows.compactMap { row in
            guard let f = (row["document"] as? [String: Any])?["fields"] as? [String: Any],
                  let s = (f["json"] as? [String: Any])?["stringValue"] as? String,
                  var a = try? JSONDecoder().decode(Album.self, from: Data(s.utf8)), !a.songs.isEmpty else { return nil }
            let at = f["addedAt"] as? [String: Any]
            a.addedAt = (at?["integerValue"] as? String).flatMap(Double.init) ?? at?["doubleValue"] as? Double
            return a
        }
    }

    // MARK: Where it shows
    func page(_ id: String) async throws -> AlbumPage {
        if !list.contains(where: { $0.id == id }) { await load() }
        guard let a = list.first(where: { $0.id == id }) else { throw Self.gone }
        return AlbumPage(title: a.title, artists: a.artists, year: a.year, thumb: a.thumb, songs: a.tracks, kind: a.kind)
    }
    private static let gone = NSError(domain: "Shir", code: 5, userInfo: [NSLocalizedDescriptionKey: "this isn't in Shir any more"])
    private static func same(_ r: ArtistRef, _ id: String, _ name: String) -> Bool {
        if !id.isEmpty, r.id == id { return true }
        // Known to be another YouTube page: not this singer, whatever the name. One-word names are shared by many singers.
        if r.id.hasPrefix("UC") && id.hasPrefix("UC") { return false }
        guard name.contains(" ") else { return false }
        return KosherWhitelist.normalize(r.name) == name || (SameArtist.hebrew(r.name) != SameArtist.hebrew(name) && SameArtist.same(r.name, name) == true)
    }
    /// A singer's page with what was added for him: his albums and singles in the discography, his songs after the popular ones.
    func adding(to p: ArtistPage, _ id: String) -> ArtistPage {
        let all = all, name = KosherWhitelist.normalize(p.name)
        let his = all.filter { $0.artists.contains { Self.same($0, id, name) } }
        let songs = all.flatMap(\.tracks).filter { $0.artists.contains { Self.same($0, id, name) } }
        // Anything of ours already on the page goes first, so a deleted album doesn't stay on a kept page.
        var p = p
        p.albums.removeAll { Self.isUpload(album: $0.id) || OwnSongs.isOwn(album: $0.id) }; p.songs.removeAll { Self.isUpload($0.id) || OwnSongs.isOwn($0.id) }
        if !his.isEmpty {
            // Newest first. Ours stand among his other releases by date where that's known, else first in their year.
            let placed = his.filter { a in a.before.map { b in p.albums.contains { $0.id == b } } ?? false }
            p.albums = releases(his.filter { a in !placed.contains { $0.id == a.id } }.map(\.item) + p.albums, .all)
            for a in placed.sorted(by: { ($0.date ?? "") > ($1.date ?? "") }) { if let i = p.albums.firstIndex(where: { $0.id == a.before }) { p.albums.insert(a.item, at: i) } }
        }
        p.songs += songs
        return p
    }
    /// The page of a singer who was added here: his YouTube page if he turns out to have one, else one made from what's here.
    func artist(_ id: String) async throws -> ArtistPage {
        if !list.contains(where: { $0.songs.contains { $0.artists.contains { $0.id == id } } }) { await load() }
        guard let name = list.lazy.flatMap({ $0.artists + $0.songs.flatMap(\.artists) }).first(where: { $0.id == id })?.name else { throw Self.gone }
        let n = KosherWhitelist.normalize(name)
        if n.contains(" "), let r = try? await Backend.shared.search(name, "artist"),
           let a = r.artists.first(where: { KosherWhitelist.normalize($0.name) == n && Kosher.shared.ok($0) }), let p = try? await Backend.shared.artist(a.id) { return p }
        let art = list.first { $0.artists.contains { $0.id == id } }?.thumb ?? list.first { $0.songs.contains { $0.artists.contains { $0.id == id } } }?.thumb ?? ""
        return adding(to: ArtistPage(name: name, thumb: art, songs: [], albums: [], artists: []), id)
    }
    /// What plays after one of these songs: more by the same singer, as YouTube Music would go on from his own songs.
    func upNext(_ id: String) async -> [Track] {
        guard let t = tracks.first(where: { $0.id == id }), let who = t.artists.first else { return [] }
        var page = who.id
        if page.isEmpty {       // songs from Files only know the singer's name
            let n = KosherWhitelist.normalize(who.name)
            page = (try? await Backend.shared.search(who.name, "artist"))?.artists.first { KosherWhitelist.normalize($0.name) == n && Kosher.shared.ok($0) }?.id ?? ""
        }
        guard !page.isEmpty, let p = try? await Backend.shared.artist(page) else { return [] }
        func added(_ s: String) -> Bool { Self.isUpload(s) || OwnSongs.isOwn(s) }
        let ours = p.songs.filter { added($0.id) && $0.id != id }
        guard let seed = p.songs.first(where: { !added($0.id) && Kosher.shared.ok($0) }) else { return ours }
        return Array(ours.prefix(3)) + ((try? await Backend.shared.upNext(seed.id)) ?? [])
    }
    /// Songs, albums and singers that fit what's typed. The caller applies the kosher filter.
    func find(_ q: String) -> (songs: [Track], albums: [AlbumItem], artists: [ArtistItem]) {
        let typed = AlbumIndex.words(q)
        guard typed.joined().count >= 2 else { return ([], [], []) }
        func fits(_ title: String, _ who: [ArtistRef]) -> Bool {
            let w = AlbumIndex.words(title + " " + who.map(\.name).joined(separator: " "))
            return typed.allSatisfy { t in w.contains { $0.hasPrefix(t) } }
        }
        var singers: [ArtistItem] = []
        for a in list { for r in a.artists where Self.isUpload(artist: r.id) && !singers.contains(where: { $0.id == r.id }) && fits("", [r]) { singers.append(ArtistItem(id: r.id, name: r.name, thumb: a.thumb)) } }
        let all = all
        return (Array(all.flatMap(\.tracks).filter { fits($0.title, $0.artists) }.prefix(8)),
                Array(all.filter { $0.songs.count > 1 && fits($0.title, $0.artists) }.map(\.item).prefix(6)), singers)
    }
    /// Home's new releases start with what was added in the last 30 days.
    func onHome(_ c: KosherHomeFeed.Content) -> KosherHomeFeed.Content {
        let since = (Date().timeIntervalSince1970 - 30 * 86_400) * 1000
        let new = list.filter { $0.newsAt > since }.prefix(6).map { Kosher.ka($0.item) }
        guard !new.isEmpty else { return c }
        var c = c; c.latestReleases = new + c.latestReleases; return c
    }

    // MARK: The sound
    /// Fetches the song in order, so it plays while it comes in (StreamLoader), with new tries when the signal drops.
    func download(_ job: DownloadJob) {
        job.native = true
        Task {
            var song = list.lazy.flatMap(\.songs).first { $0.id == job.videoId }
            if song == nil { await load(); song = list.lazy.flatMap(\.songs).first { $0.id == job.videoId } }
            guard let song, song.size > 0, let url = URL(string: "https://firebasestorage.googleapis.com/v0/b/files.shir.invalid/o/uploads%2F\(song.id).m4a?alt=media") else { job.fail("this song isn't in Shir any more"); return }
            var at = 0
            while at < song.size {
                // Small first piece: sound starts sooner.
                guard let d = await piece(url, at, min(song.size, at + (at == 0 ? 262_144 : 1_048_576)) - 1), !d.isEmpty else { job.fail("the song couldn't be fetched"); return }
                if at == 0 { job.started(length: song.size, durationMs: Double(song.duration) * 1000) }
                job.append(d); at += d.count
            }
            job.complete()
        }
    }
    private func piece(_ url: URL, _ from: Int, _ to: Int) async -> Data? {
        for wait in [0, 0.5, 1, 2, 4, 6] {
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
            guard let token = try? await Account.shared.token() else { continue }
            var r = URLRequest(url: url); r.timeoutInterval = 15
            r.setValue("Firebase " + token, forHTTPHeaderField: "Authorization"); r.setValue("bytes=\(from)-\(to)", forHTTPHeaderField: "Range")
            guard let (d, h) = try? await URLSession.shared.data(for: r) else { continue }
            let code = (h as? HTTPURLResponse)?.statusCode ?? 0
            if code == 206 { return d }
            if code == 200 { return from < d.count ? d.subdata(in: from ..< min(d.count, to + 1)) : nil }
            Backend.shared.addLog("uploads: piece \(from) of \(url.lastPathComponent) refused (\(code))")
            if code == 403 || code == 404 { return nil }
        }
        return nil
    }
}

/// A link to share. Music that isn't on YouTube has none there: those share Shir itself.
func songLink(_ id: String) -> URL { URL(string: Uploads.isUpload(id) || OwnSongs.isOwn(id) ? "https://site.shir.invalid" : "https://music.youtube.com/watch?v=\(id)")! }
func albumLink(_ id: String) -> URL { URL(string: Uploads.isUpload(album: id) || OwnSongs.isOwn(album: id) ? "https://site.shir.invalid" : "https://music.youtube.com/browse/\(id)")! }
func artistLink(_ id: String) -> URL { URL(string: Uploads.isUpload(artist: id) ? "https://site.shir.invalid" : "https://music.youtube.com/channel/\(id)")! }
