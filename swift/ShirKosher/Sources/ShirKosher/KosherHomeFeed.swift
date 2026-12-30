import Foundation

/// A kosher artist found by search (mirrors the ArtistItem fields the feed uses).
public struct KosherArtist: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var thumbnail: String?
    public init(id: String, title: String, thumbnail: String? = nil) { self.id = id; self.title = title; self.thumbnail = thumbnail }
}

/// A home-page tile: artist or song (speed dial mixes both, like the Kotlin YTItem list).
public enum KosherFeedItem: Codable, Equatable, Sendable {
    case artist(KosherArtist)
    case song(KosherSong)
    case album(KosherAlbum)
    public var id: String {
        switch self { case let .artist(a): return a.id; case let .song(s): return s.id; case let .album(a): return a.id }
    }
}

public struct KosherHomeSection: Codable, Equatable, Sendable {
    public var title: String
    public var items: [KosherFeedItem]
    public var subtitle: String?
    public init(title: String, items: [KosherFeedItem], subtitle: String? = nil) { self.title = title; self.items = items; self.subtitle = subtitle }
}

/// Search kinds the feed runs (the app's YouTube search filters).
public enum KosherSearchFilter: Sendable { case artist, song, album, video }

/// What a search returns; the app maps its YouTube results into these.
public struct KosherSearchResults: Sendable {
    public var artists: [KosherArtist] = []
    public var songs: [KosherSong] = []
    public var albums: [KosherAlbum] = []
    public init(artists: [KosherArtist] = [], songs: [KosherSong] = [], albums: [KosherAlbum] = []) {
        self.artists = artists; self.songs = songs; self.albums = albums
    }
}

/// Fills the home page with kosher music. Port of KosherHomeFeed.kt: same artists, themes, limits, pacing,
/// section order and cache key. The YouTube search itself is injected (`search`).
public final class KosherHomeFeed: @unchecked Sendable {
    static let refreshIntervalMs: Int64 = 6 * 60 * 60 * 1000
    static let retryMs: Int64 = 60_000
    static let artistsPerLoad = 8
    static let songsPerArtist = 10
    static let albumArtists = 5
    static let videoArtists = 3
    /// Searches run one at a time, spaced out, after a start delay, so the feed never competes with playback.
    static let parallel = 1
    static let startDelayMs: UInt64 = 8_000
    static let gapMs: UInt64 = 700
    public static let speedDialTarget = 18
    public static let quickPicksTarget = 20
    public static let mixIdPrefix = "shirmix:"

    /** Popular, well-known names; each one is still checked against the kosher list before use. */
    public static let featuredNames = [
        "Avraham Fried", "Yaakov Shwekey", "Mordechai Shapiro", "Benny Friedman", "Ishay Ribo", "Shulem Lemmer",
        "Motty Steinmetz", "Lipa Schmeltzer", "Baruch Levine", "Eitan Katz", "Shloime Gertner", "8th Day",
        "Simcha Leiner", "Beri Weber", "Shmueli Ungar", "Joey Newcomb", "Zusha", "Gad Elbaz", "Nissim Black",
        "Mordechai Ben David", "Dovid Gabay", "Uri Davidi", "Yoni Z", "Ari Hill", "Levy Falkowitz",
        "Akiva Turgeman", "Hanan Ben Ari", "Itzik Dadya", "Abie Rotenberg", "Yossi Green",
    ]

    /// Themed mixes: a title and the search used to fill it.
    public static let themes: [(title: String, query: String)] = [
        ("Shabbos Table", "shabbos zemiros"),
        ("Chassidic Classics", "chassidic songs"),
        ("Kumzitz", "kumzitz"),
        ("Simcha & Wedding Dance", "jewish wedding dance"),
        ("Acapella", "jewish acapella"),
        ("Classic Hits", "classic jewish music"),
        ("Niggunim", "niggun"),
    ]

    public struct Mix: Codable, Equatable, Sendable {
        public var title: String
        public var songs: [KosherSong]
    }

    public struct Content: Codable, Equatable, Sendable {
        public var speedDial: [KosherFeedItem]
        public var quickPicks: [KosherSong]
        public var sections: [KosherHomeSection]
        public var latestReleases: [KosherAlbum] = []
        public var featuredAlbums: [KosherAlbum] = []
        public var topSongs: [KosherSong] = []
        public var mixes: [Mix] = []
    }

    public typealias Search = @Sendable (String, KosherSearchFilter) async throws -> KosherSearchResults

    private let whitelist: KosherWhitelist
    private let search: Search
    private let lock = NSLock()
    private var state: Content?
    private var loadedAt: Int64 = 0
    private var loading = false
    private var lastAttemptAt: Int64 = 0
    private var cacheRead = false
    /// Called after a fresh feed was built (the app re-runs its home filter).
    public var onChanged: (() -> Void)?

    public init(whitelist: KosherWhitelist, search: @escaping Search) {
        self.whitelist = whitelist
        self.search = search
    }

    /// Current kosher content (from the saved copy at first), starting a background refresh when due.
    public func content() -> Content? {
        lock.lock()
        if !cacheRead {
            cacheRead = true
            let text = whitelist.settings.kosherHomeFeedCache
            if !KotlinString.trim(text).isEmpty, let c = try? JSONDecoder().decode(Content.self, from: Data(text.utf8)) {
                state = c
                loadedAt = whitelist.settings.kosherHomeFeedUpdatedAt
            }
        }
        let now = nowMillis()
        let due = state == nil || now - loadedAt > Self.refreshIntervalMs
        let current = state
        if !loading && due && now - lastAttemptAt > Self.retryMs {
            loading = true
            lastAttemptAt = now
            let hasContent = state != nil
            Task {
                try? await Task.sleep(nanoseconds: (hasContent ? Self.startDelayMs * 3 : Self.startDelayMs) * 1_000_000)
                await self.load(startedAt: now)
            }
        }
        lock.unlock()
        return current
    }

    public func mixItems() -> [(id: String, title: String, thumbnail: String?, songCount: String)] {
        lock.lock(); defer { lock.unlock() }
        return (state?.mixes ?? []).enumerated().map { i, mix in
            (Self.mixIdPrefix + String(i), mix.title, mix.songs.first?.thumbnail, "\(mix.songs.count) songs")
        }
    }

    public func mixSongs(_ id: String) -> [KosherSong] {
        guard id.hasPrefix(Self.mixIdPrefix), let i = Int(id.dropFirst(Self.mixIdPrefix.count)) else { return [] }
        lock.lock(); defer { lock.unlock() }
        guard let mixes = state?.mixes, mixes.indices.contains(i) else { return [] }
        return mixes[i].songs
    }

    /// Searches run strictly one after another (PARALLEL = 1), each after a 700 ms gap.
    private func searchOne(_ query: String, _ filter: KosherSearchFilter) async -> KosherSearchResults {
        try? await Task.sleep(nanoseconds: Self.gapMs * 1_000_000)
        return (try? await search(query, filter)) ?? KosherSearchResults()
    }

    /// The same song under another name: lower case, without "(Live)", "[...]", "- Live", "feat." or a Hebrew/English half.
    public static func songKey(_ s: KosherSong) -> String {
        var t = s.title.lowercased()
        t = t.replacingOccurrences(of: #"\([^)]*\)|\[[^\]]*\]"#, with: "", options: .regularExpression)
        if let r = t.range(of: " - ") { let a = String(t[..<r.lowerBound]), b = String(t[r.upperBound...])
            t = a.unicodeScalars.contains { $0.value >= 0x0590 && $0.value <= 0x05FF } ? b : a }
        t = t.replacingOccurrences(of: #"\b(feat|ft)\..*"#, with: "", options: .regularExpression)
        t = t.filter { $0.isLetter || $0.isNumber }
        return t + "|" + (s.artists.first ?? "").lowercased()
    }

    private static func distinctById<T>(_ a: [T], _ id: (T) -> String) -> [T] {
        var seen = Set<String>(); return a.filter { seen.insert(id($0)).inserted }
    }

    public func load(startedAt: Int64) async {
        defer { lock.lock(); loading = false; lock.unlock() }
        let wl = whitelist
        let names = Array(Self.featuredNames.shuffled().prefix(Self.artistsPerLoad))
        let albumNames = Array(Self.featuredNames.shuffled().prefix(Self.albumArtists))
        let videoNames = Array(Self.featuredNames.shuffled().prefix(Self.videoArtists))

        var artistResults: [(name: String, artist: KosherArtist?, songs: [KosherSong])] = []
        for name in names {
            let artist = await searchOne(name, .artist).artists.first {
                wl.allows(.artist(name: $0.title, id: $0.id)) && KosherWhitelist.normalize($0.title) == KosherWhitelist.normalize(name)
            }
            let songs = Array(Self.distinctById(await searchOne(name, .song).songs.filter(wl.allowsSong), \.id).prefix(Self.songsPerArtist))
            artistResults.append((name, artist, songs))
        }
        var themeResults: [(String, [KosherSong])] = []
        for (title, query) in Self.themes {
            themeResults.append((title, Self.distinctById(await searchOne(query, .song).songs.filter(wl.allowsSong), \.id)))
        }
        var albumLists: [KosherAlbum] = []
        for name in albumNames {
            albumLists += await searchOne(name, .album).albums.filter { wl.allows(.album($0)) }.prefix(5)
        }
        var videoLists: [KosherSong] = []
        for name in videoNames {
            videoLists += await searchOne(name, .video).songs.filter(wl.allowsSong).prefix(4)
        }
        guard let content = Self.assemble(artistResults: artistResults, themeResults: themeResults,
                                          albums: albumLists, videos: videoLists) else { return }
        lock.lock()
        state = content
        loadedAt = startedAt
        if let data = try? JSONEncoder().encode(content) {
            whitelist.settings.kosherHomeFeedCache = String(decoding: data, as: UTF8.self)
            whitelist.settings.kosherHomeFeedUpdatedAt = startedAt
        }
        lock.unlock()
        onChanged?()
    }

    /// Builds the feed from search results, in the same order and with the same limits as the Kotlin.
    /// `shuffle` is injectable so tests can make the result deterministic.
    static func assemble(
        artistResults: [(name: String, artist: KosherArtist?, songs: [KosherSong])],
        themeResults: [(String, [KosherSong])],
        albums rawAlbums: [KosherAlbum],
        videos rawVideos: [KosherSong],
        shuffle: ([Any]) -> [Any] = { $0.shuffled() }
    ) -> Content? {
        func sh<T>(_ a: [T]) -> [T] { shuffle(a).map { $0 as! T } }
        let albums = distinctById(rawAlbums, \.id)
        let videos = sh(distinctById(rawVideos, \.id))
        // Zemer-style "Latest releases": newest albums/singles first (stable, like sortedByDescending).
        let latestReleases = Array(albums.enumerated().sorted { a, b in
            let ya = Int(a.element.year ?? "") ?? 0, yb = Int(b.element.year ?? "") ?? 0
            return ya != yb ? ya > yb : a.offset < b.offset
        }.map(\.element).prefix(16))
        let latestIds = Set(latestReleases.prefix(8).map(\.id))
        let featuredAlbums = Array(sh(albums.filter { !latestIds.contains($0.id) }).prefix(16))

        let artists = artistResults.compactMap(\.artist)
        let songsByArtist = artistResults.filter { !$0.songs.isEmpty }.map { ($0.artist?.title ?? $0.name, $0.songs) }
        if artists.isEmpty && songsByArtist.isEmpty { return nil }

        var speedDial: [KosherFeedItem] = []
        for i in 0 ..< max(artists.count, songsByArtist.count) {
            if i < artists.count { speedDial.append(.artist(artists[i])) }
            if i < songsByArtist.count, let s = songsByArtist[i].1.first { speedDial.append(.song(s)) }
        }
        let quickPicks = Array(sh(songsByArtist.flatMap { $0.1.dropFirst().prefix(3) }).prefix(quickPicksTarget))

        var sections: [KosherHomeSection] = []
        // Each mix: no near-copies (same song live/remix/with Hebrew title), and nothing an earlier mix already has.
        var used = Set<String>()
        let mixes: [Mix] = themeResults.compactMap { t in
            // Near-copies inside the mix always go. Songs another mix already has only go if this mix
            // still keeps at least 8, so no shelf ends up short or missing.
            var own = Set<String>(), mine: [KosherSong] = []
            for s in t.1 where own.insert(songKey(s)).inserted { mine.append(s) }
            let fresh = mine.filter { !used.contains(songKey($0)) }
            let list = fresh.count >= 8 ? fresh : mine
            list.prefix(20).forEach { used.insert(songKey($0)) }
            return list.count >= 5 ? Mix(title: t.0, songs: Array(list.prefix(20))) : nil
        }
        if artists.count >= 4 { sections.append(.init(title: "Featured artists", items: artists.map { .artist($0) }, subtitle: nil)) }
        // featuredAlbums already has its own shelf ("Popular albums"), so no second "Featured albums" copy.
        if videos.count >= 4 { sections.append(.init(title: "Featured videos", items: videos.prefix(16).map { .song($0) }, subtitle: nil)) }
        for (artistName, songs) in songsByArtist.prefix(4) {
            sections.append(.init(title: "Popular from \(artistName)", items: songs.map { .song($0) }, subtitle: nil))
        }
        let topSongs = Array(sh(distinctById(songsByArtist.flatMap { $0.1.prefix(2) }, \.id)).prefix(20))
        return Content(
            speedDial: Array(distinctById(speedDial, \.id).prefix(speedDialTarget)),
            quickPicks: quickPicks,
            sections: sections,
            latestReleases: latestReleases,
            featuredAlbums: featuredAlbums,
            topSongs: topSongs,
            mixes: mixes
        )
    }
}
