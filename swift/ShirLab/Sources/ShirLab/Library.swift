import Foundation

struct Playlist: Codable, Identifiable, Hashable {
    var id = UUID().uuidString
    var name: String
    var tracks: [Track] = []
    var about: String? = nil            // the description
    var mix: Bool? = nil                // Mix is on: songs run into each other on the beat
    var joins: [String: String]? = nil  // a change you picked yourself, by the two songs around it
    var weekly: Double? = nil           // adds 3 fitting songs every Friday; when it last did
    var cover: Double? = nil            // your own picture, when it was set (the file is on this phone)
}

/// One tile in "Jump back in".
enum RecentPlay: Identifiable {
    case song(Track), album(AlbumItem), list(PlayedList)
    var id: String { switch self { case let .song(t): t.id; case let .album(a): a.id; case let .list(l): l.id } }
    var track: Track? { if case let .song(t) = self { t } else { nil } }
}

/// Liked songs, playlists, downloads and the audio cache. Stored as JSON in Application Support.
@MainActor
final class Library: ObservableObject {
    static let shared = Library()
    @Published var liked: [Track] = [] { didSet { save() } }
    @Published var playlists: [Playlist] = [] { didSet { save(); if !loading { PlaylistHistory.shared.changed(from: oldValue, to: playlists) } } }
    @Published var downloads: [Track] = [] { didSet { save() } }   // kept offline
    @Published var recent: [Track] = [] { didSet { save() } }
    @Published var followed: [ArtistItem] = [] { didSet { save() } }
    @Published var albums: [AlbumItem] = [] { didSet { save() } }   // albums downloaded whole: they show in Your Library, like Spotify

    private struct Store: Codable { var liked: [Track]; var playlists: [Playlist]; var downloads: [Track]; var recent: [Track]; var followed: [ArtistItem]?; var albums: [AlbumItem]? }
    private let storeURL: URL
    let audioDir: URL
    private var loading = true

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        storeURL = base.appendingPathComponent("library.json")
        audioDir = base.appendingPathComponent("Audio", isDirectory: true)
        try? FileManager.default.createDirectory(at: audioDir, withIntermediateDirectories: true)
        if let d = try? Data(contentsOf: storeURL), let s = try? JSONDecoder().decode(Store.self, from: d) {
            liked = s.liked; playlists = s.playlists; downloads = s.downloads; recent = s.recent; followed = s.followed ?? []; albums = s.albums ?? []
        }
        loading = false
        trimCache()
    }

    /// The files on the phone changed hands (Accounts): read them again.
    func reload() {
        loading = true; defer { loading = false }
        let s = (try? Data(contentsOf: storeURL)).flatMap { try? JSONDecoder().decode(Store.self, from: $0) }
        liked = s?.liked ?? []; playlists = s?.playlists ?? []; downloads = s?.downloads ?? []; recent = s?.recent ?? []; followed = s?.followed ?? []; albums = s?.albums ?? []
        origins = (try? Data(contentsOf: Self.originsFile)).flatMap { try? JSONDecoder().decode(Origins.self, from: $0) } ?? Origins()
    }

    private func save() {
        guard !loading else { return }
        let s = Store(liked: liked, playlists: playlists, downloads: downloads, recent: recent, followed: followed, albums: albums)
        if let d = try? JSONEncoder().encode(s) { try? d.write(to: storeURL, options: .atomic) }
        Account.shared.localChanged()
    }

    func isFollowing(_ id: String) -> Bool { followed.contains { $0.id == id } }
    func toggleFollow(_ a: ArtistItem) { if isFollowing(a.id) { followed.removeAll { $0.id == a.id } } else { followed.insert(a, at: 0) } }

    func isLiked(_ t: Track) -> Bool { liked.contains { $0.id == t.id } }
    func toggleLike(_ t: Track) { if isLiked(t) { liked.removeAll { $0.id == t.id } } else { liked.insert(t, at: 0) }; Haptics.like() }

    func addRecent(_ t: Track) { recent.removeAll { $0.id == t.id }; recent.insert(t, at: 0); if recent.count > 50 { recent.removeLast(recent.count - 50) } }

    // Which station or playlist a recent song was played from.
    private struct Origins: Codable { var from: [String: String] = [:]; var lists: [String: PlayedList] = [:] }
    private static let originsFile = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("playedLists.json")
    private var origins = (try? Data(contentsOf: Library.originsFile)).flatMap { try? JSONDecoder().decode(Origins.self, from: $0) } ?? Origins()
    /// Called just before the song goes to the front of the recent ones.
    func played(_ t: Track, from l: PlayedList?) {
        let was = origins.from[t.id]
        origins.from[t.id] = l?.id
        if let l { origins.lists[l.id] = l }
        guard l != nil || was != nil else { return }
        let ids = Set(recent.map(\.id)).union([t.id])
        origins.from = origins.from.filter { ids.contains($0.key) }
        let used = Set(origins.from.values)
        origins.lists = origins.lists.filter { used.contains($0.key) }
        if let d = try? JSONEncoder().encode(origins) { try? d.write(to: Self.originsFile, options: .atomic) }
    }

    /// "Jump back in": what you played lately, newest first. Two or more songs from one album show as that album, once.
    var jumpBackIn: [RecentPlay] {
        func cover(_ t: Track) -> String { String(t.thumb.prefix { $0 != "=" }) }
        func own(_ t: Track) -> AlbumRef? { t.album.flatMap { $0.id.hasPrefix("MPRE") ? $0 : nil } }
        // Songs that came on by themselves don't say which album they're from; the cover tells.
        var byCover: [String: AlbumRef] = [:]
        for t in recent where !t.thumb.isEmpty { if let a = own(t), !a.name.isEmpty, byCover[cover(t)] == nil { byCover[cover(t)] = a } }
        let albums = recent.map { own($0) ?? ($0.thumb.isEmpty ? nil : byCover[cover($0)]) }
        var groups: [String: [Track]] = [:], names: [String: String] = [:]
        for (t, a) in zip(recent, albums) where origins.from[t.id] == nil { if let a { groups[a.id, default: []].append(t); if !a.name.isEmpty, names[a.id] == nil { names[a.id] = a.name } } }
        var out: [RecentPlay] = [], done = Set<String>()
        for (t, a) in zip(recent, albums) {
            // Played from a station or playlist: that shows, once, instead of its songs.
            if let l = origins.from[t.id].flatMap({ origins.lists[$0] }) { if done.insert(l.id).inserted { out.append(.list(l)) }; continue }
            guard let a, let g = groups[a.id], g.count > 1, let name = names[a.id] else { out.append(.song(t)); continue }
            guard done.insert(a.id).inserted else { continue }
            // The artist who's on all of them (guests come and go from song to song).
            let all = t.artists.filter { x in g.allSatisfy { $0.artists.contains { $0.name == x.name } } }
            out.append(.album(AlbumItem(id: a.id, title: name, artists: all.isEmpty ? Array(t.artists.prefix(1)) : all, year: nil, thumb: t.art)))
        }
        return Array(out.prefix(15))
    }

    func newPlaylist(_ name: String) -> Playlist { let p = Playlist(name: name); playlists.append(p); return p }
    func add(_ t: Track, to p: Playlist) {
        guard let i = playlists.firstIndex(where: { $0.id == p.id }), !playlists[i].tracks.contains(where: { $0.id == t.id }) else { return }
        playlists[i].tracks.append(t)
    }
    func remove(_ t: Track, from p: Playlist) {
        guard let i = playlists.firstIndex(where: { $0.id == p.id }) else { return }
        playlists[i].tracks.removeAll { $0.id == t.id }
    }
    func deletePlaylist(_ p: Playlist) { playlists.removeAll { $0.id == p.id } }

    // Audio files.
    func fileURL(_ id: String) -> URL { audioDir.appendingPathComponent("\(id).m4a") }
    func hasAudio(_ id: String) -> Bool { FileManager.default.fileExists(atPath: fileURL(id).path) }
    func isDownloaded(_ t: Track) -> Bool { downloads.contains { $0.id == t.id } && hasAudio(t.id) }

    /// In-flight audio downloads, shared by playback, prefetch and offline downloads.
    private var inflight: [String: DownloadJob] = [:]
    func job(for id: String) -> DownloadJob {
        if let j = inflight[id], j.error == nil { return j }
        let j = Backend.shared.startDownload(id, to: fileURL(id))
        inflight[id] = j
        j.onUpdate.append { [weak self, weak j] in
            guard let self, let j, j.done || j.error != nil else { return }
            if self.inflight[id] === j { self.inflight[id] = nil }
            self.objectWillChange.send()
        }
        return j
    }

    func download(_ t: Track) {
        if !downloads.contains(where: { $0.id == t.id }) { downloads.insert(t, at: 0) }
        guard !hasAudio(t.id) else { return }
        _ = job(for: t.id)
    }
    /// Downloads a whole album and puts it in Your Library; again removes it (and its songs' downloads).
    func isDownloaded(album id: String) -> Bool { albums.contains { $0.id == id } }
    /// Albums you have only some songs of downloaded: they show in Your Library (and under Downloaded) too, with how
    /// many songs are on the phone. Singles (the album is just the song) stay in Downloaded only.
    var partAlbums: [(album: AlbumItem, count: Int)] {
        var order: [String] = [], found: [String: (album: AlbumItem, count: Int)] = [:]
        for t in downloads where hasAudio(t.id) {
            guard let a = t.album, a.id.hasPrefix("MPRE"), !a.name.isEmpty, !FullAlbums.maybeSingle(t), !isDownloaded(album: a.id) else { continue }
            if found[a.id] == nil { order.append(a.id); found[a.id] = (AlbumItem(id: a.id, title: a.name, artists: t.artists, year: nil, thumb: t.thumb), 0) }
            found[a.id]!.count += 1
        }
        return order.compactMap { found[$0] }
    }
    func toggleDownload(album a: AlbumItem, songs: [Track]) {
        if isDownloaded(album: a.id) {
            albums.removeAll { $0.id == a.id }
            songs.forEach(removeDownload)
        } else {
            albums.insert(a, at: 0)
            songs.forEach(download)
        }
    }
    func removeDownload(_ t: Track) { downloads.removeAll { $0.id == t.id }; try? FileManager.default.removeItem(at: fileURL(t.id)); if OwnSongs.isOwn(t.id) { dropOwn([t]) } }
    /// Removing the download of a song you added yourself removes the song: also from the lists that would still offer it.
    private func dropOwn(_ ts: [Track]) {
        let left = Set(downloads.compactMap { $0.album?.id }), gone = Set(ts.compactMap { $0.album?.id }).subtracting(left)
        albums.removeAll { gone.contains($0.id) }
        tidyOwn()
    }
    /// Recently played and searched: a song of your own whose file is gone becomes the one added for everyone, or goes.
    func tidyOwn() {
        if recent.contains(where: { Uploads.shared.still($0)?.id != $0.id }) {
            var seen = Set<String>(); recent = recent.compactMap(Uploads.shared.still).filter { seen.insert($0.id).inserted }
        }
        RecentSearches.shared.tidyOwn()
    }
    /// Removes several downloads at once. A whole album you take songs out of goes back to being a part album.
    func removeDownloads(_ ts: [Track]) {
        let ids = Set(ts.map(\.id)), gone = Set(ts.compactMap { $0.album?.id })
        downloads.removeAll { ids.contains($0.id) }
        albums.removeAll { gone.contains($0.id) }
        ids.forEach { try? FileManager.default.removeItem(at: fileURL($0)) }
        let own = ts.filter { OwnSongs.isOwn($0.id) }; if !own.isEmpty { dropOwn(own) }
    }
    func unlike(_ ts: [Track]) { let ids = Set(ts.map(\.id)); liked.removeAll { ids.contains($0.id) } }
    func remove(_ ts: [Track], from p: Playlist) {
        guard let i = playlists.firstIndex(where: { $0.id == p.id }) else { return }
        let ids = Set(ts.map(\.id))
        playlists[i].tracks.removeAll { ids.contains($0.id) }
    }

    /// Keeps the non-download audio cache under ~300 MB (oldest first).
    func trimCache(limit: Int = 300 * 1024 * 1024) {
        let keep = Set(downloads.map(\.id))
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: audioDir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) else { return }
        var items = files.compactMap { u -> (URL, Date, Int)? in
            let id = u.deletingPathExtension().lastPathComponent
            if keep.contains(id) { return nil }
            let v = try? u.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            return (u, v?.contentModificationDate ?? .distantPast, v?.fileSize ?? 0)
        }.sorted { $0.1 < $1.1 }
        var total = items.reduce(0) { $0 + $1.2 }
        while total > limit, !items.isEmpty { let f = items.removeFirst(); try? fm.removeItem(at: f.0); total -= f.2 }
    }
}
