import Foundation

/// What the filter needs to know about a song (mirrors the fields KosherWhitelist.kt reads from SongItem).
public struct KosherSong: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var artists: [String]
    public var canonicalArtists: [String]?
    public var isLocal: Bool
    public var isUploaded: Bool
    public var podcastId: String?
    public var musicVideoType: String?
    public var thumbnail: String?
    public var albumYear: String?
    /// The album it's on, when known (the app uses it to keep out recordings with no singing, e.g. piano albums).
    public var album: String?
    /// YouTube artist IDs in the same order as `artists` ("" where YouTube gave none).
    public var artistIds: [String]?

    public init(id: String, title: String, artists: [String], canonicalArtists: [String]? = nil, isLocal: Bool = false,
                isUploaded: Bool = false, podcastId: String? = nil, musicVideoType: String? = nil,
                thumbnail: String? = nil, albumYear: String? = nil, album: String? = nil, artistIds: [String]? = nil) {
        self.id = id; self.title = title; self.artists = artists; self.canonicalArtists = canonicalArtists
        self.isLocal = isLocal; self.isUploaded = isUploaded; self.podcastId = podcastId
        self.musicVideoType = musicVideoType; self.thumbnail = thumbnail; self.albumYear = albumYear; self.album = album; self.artistIds = artistIds
    }
}

public struct KosherAlbum: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var artists: [String]
    public var year: String?
    public var thumbnail: String?
    public var artistIds: [String]?
    public init(id: String, title: String, artists: [String], year: String? = nil, thumbnail: String? = nil, artistIds: [String]? = nil) {
        self.id = id; self.title = title; self.artists = artists; self.year = year; self.thumbnail = thumbnail; self.artistIds = artistIds
    }
}

public struct KosherPlaylist: Equatable, Sendable {
    public var id: String
    public var author: String?
    public var isLocal: Bool
    public var isEditable: Bool
    public var inLibrary: Bool
    public init(id: String, author: String?, isLocal: Bool = false, isEditable: Bool = false, inLibrary: Bool = false) {
        self.id = id; self.author = author; self.isLocal = isLocal; self.isEditable = isEditable; self.inLibrary = inLibrary
    }
}

/// Kinds of items the app shows, for `allows(_:)`.
public enum KosherItem {
    case song(KosherSong)
    case artist(name: String, id: String)
    case album(KosherAlbum)
    case podcast, episode
    case playlist(KosherPlaylist)
    case browse(isPodcast: Bool)
    case other
}

/// Kosher artist allow-list: only listed artists are shown; female vocalists are hidden unless the Female Music
/// switch is on. Seeded from the bundled Mostly Music catalog, refreshed from the store at most once a day.
/// Port of KosherWhitelist.kt.
public final class KosherWhitelist: @unchecked Sendable {
    static let store = "https://mostlyshop.com"
    static let refreshIntervalMs: Int64 = 24 * 60 * 60 * 1000
    static let minArtists = 150

    public let settings: KosherSettings
    public let rules: KosherRemoteRules
    private let http: KosherHTTPGet
    private let lock = NSLock()

    private var allowed: Set<String> = []
    private var female: Set<String> = []
    private var loaded = false
    private var trusted: Set<String> = []
    private var blocked: Set<String> = []
    private var extraAllowed: Set<String> = []
    private var extraFemale: Set<String> = []
    private var okIDs: Set<String> = []        // artists the admin approved by YouTube ID
    private var blockedIDs: Set<String> = []
    /// Off only in the tests that compare with the old name-only Kotlin rules.
    public var checkIdentity = true
    private var rulesLoaded = false
    private var refreshStarted = false
    /// Set to false (e.g. in tests) to stop the filter starting network refreshes on first use.
    public var autoRefresh = true

    public init(settings: KosherSettings, rules: KosherRemoteRules? = nil, http: @escaping KosherHTTPGet = KosherHTTP.urlSession) {
        self.settings = settings
        self.http = http
        self.rules = rules ?? KosherRemoteRules(settings: settings, http: http)
        self.rules.onRulesChanged = { [weak self] in self?.rulesChanged() }
    }

    public var enabled: Bool { settings.kosherFilterEnabled }
    public var femaleMusicEnabled: Bool { settings.kosherFemaleMusic }

    // MARK: Normalisation

    public static func normalize(_ raw: String) -> String {
        var units: [UInt16] = []
        for u in KotlinString.lowercase(raw).utf16 where KotlinString.isLetterOrDigit(u) || u == 0x20 { units.append(u) }
        // Collapse runs of spaces (the only whitespace left), then trim.
        var collapsed: [UInt16] = []
        for u in units where !(u == 0x20 && collapsed.last == 0x20) { collapsed.append(u) }
        while collapsed.first == 0x20 { collapsed.removeFirst() }
        while collapsed.last == 0x20 { collapsed.removeLast() }
        var s = String(decoding: collapsed, as: UTF16.self)
        if s.hasPrefix("the ") { s = String(s.dropFirst(4)) }
        return s
    }

    // Mostly Music's catalog also lists label/SKU codes ("NATIONAL", "GOLD"...) and generic words as "artists".
    // Those would let in secular acts with the same name (e.g. "The National"), so they never count.
    static let junkNames: Set<String> = [
        "artists", "case", "route", "tours", "heidi", "mona", "acapella", "harmonica", "nostalgia", "deejays",
        "shabbos", "nondrm", "expires and nondrm", "na", "sefer", "skullcandy", "circle", "loop", "y2k", "az",
        "jam", "zing", "olturix", "tellur", "fulminare", "zealot", "chassidic", "breslov", "carlebach",
        "for kids in yiddish", "new kids titles", "chol hamoed special", "concord music", "kosher vids",
    ]
    static let keepUpperCase: Set<String> = ["MBD", "HASC"]

    public static func isCatalogJunk(_ raw: String) -> Bool {
        let t = KotlinString.trim(raw)
        if keepUpperCase.contains(t) { return false }
        // All-caps single words are label/SKU codes, not artist names.
        let units = t.utf16.compactMap(Unicode.Scalar.init)
        let noLower = !t.utf16.contains { u in Unicode.Scalar(u)?.properties.isLowercase ?? false }
        if noLower && !t.utf16.contains(0x20) && units.contains(where: KotlinString.isLetter) { return true }
        return junkNames.contains(normalize(t))
    }

    static func normSet<S: Sequence>(_ names: S, dropJunk: Bool = false) -> Set<String> where S.Element == String {
        var out = Set<String>()
        for n in names {
            if dropJunk && isCatalogJunk(n) { continue }
            let v = normalize(n)
            if !v.isEmpty { out.insert(v) }
        }
        return out
    }

    // MARK: Loading

    private func ensureLoaded() {
        if loaded { return }
        loaded = true
        let cached = settings.kosherWhitelistCache
        if !KotlinString.trim(cached).isEmpty && applyCache(cached) { return }
        allowed = Self.normSet(KosherSeed.artists, dropJunk: true)
        female = Self.normSet(KosherSeed.female)
    }

    @discardableResult
    private func applyCache(_ text: String) -> Bool {
        do {
            guard let obj = try KJson.object(try KJson.parse(text)) else { return false }
            let a = try (KJson.array(obj["artists"]) ?? []).compactMap { try KJson.contentOrNull($0) }
            let f = try (KJson.array(obj["female"]) ?? []).compactMap { try KJson.contentOrNull($0) }
            if a.count < Self.minArtists { return false }
            allowed = Self.normSet(a + KosherSeed.artists, dropJunk: true)
            female = Self.normSet(f + KosherSeed.female)
            return true
        } catch {
            return false
        }
    }

    private func ensureRules() {
        if rulesLoaded { return }
        rulesLoaded = true
        let r = rules.current()
        trusted = Self.normSet(r.trusted)
        blocked = Self.normSet(r.blocked)
        extraAllowed = Self.normSet(r.extraArtists)
        extraFemale = Self.normSet(r.extraFemale)
        okIDs = Set((r.extraArtists + r.trusted).filter(KosherIdentity.isID))
        blockedIDs = Set(r.blocked.filter(KosherIdentity.isID))
    }

    /// Called after new admin rules arrive.
    public func rulesChanged() { lock.lock(); rulesLoaded = false; lock.unlock() }

    private func prepare() {
        ensureLoaded()
        ensureRules()
        guard autoRefresh else { return }
        rules.refreshIfDue()
        if !refreshStarted {
            refreshStarted = true
            Task { await self.refresh(force: false) }
        }
    }

    /// Normalised allowed / female sets after loading (for tests).
    func loadedSets() -> (allowed: Set<String>, female: Set<String>) {
        lock.lock(); defer { lock.unlock() }
        ensureLoaded(); return (allowed, female)
    }

    // MARK: Rules

    private func isFemale(_ n: String) -> Bool { female.contains(n) || extraFemale.contains(n) }
    private func isListed(_ n: String) -> Bool { allowed.contains(n) || extraAllowed.contains(n) || trusted.contains(n) }

    /// Song/album rule:
    ///  1. any "never allow" artist -> blocked (beats everything)
    ///  2. any female vocalist while Female Music is off -> blocked
    ///  3. any trusted artist -> allowed, even if a co-artist isn't on the list
    ///  4. otherwise EVERY credited artist must be on the kosher list (female ones count when Female Music is on)
    ///
    /// A name alone isn't enough when other singers share it (every "Akiva" on YouTube): one-word names, and longer
    /// names known to be shared, only count for the artist IDs checked by hand (kosher_ids.json). `ids` nil = only the
    /// name is known and being asked about (search suggestions); "" = YouTube gave no ID for that credit.
    private func namesAllowed(_ credits: [String], ids creditIDs: [String]? = nil) -> Bool {
        // YouTube joins one singer's two spellings into one name ("ישי ריבו - Ishay Ribo"): each is checked, with his ID.
        var names: [String] = [], ids: [String]? = creditIDs == nil ? nil : []
        for (i, raw) in credits.enumerated() {
            for part in Self.spellings(raw) {
                names.append(part)
                ids?.append(creditIDs!.indices.contains(i) ? creditIDs![i] : "")
            }
        }
        var norm: [String] = []
        var byID = Set<String>(), other = Set<String>()     // names proven by ID / names that are somebody else
        for (i, raw) in names.enumerated() {
            let n = Self.normalize(raw)
            if n.isEmpty { continue }
            if !norm.contains(n) { norm.append(n) }
            guard checkIdentity else { continue }
            let id = ids.map { $0.indices.contains(i) ? $0[i] : "" }
            if let id, !id.isEmpty, blockedIDs.contains(id) { return false }
            if let id, !id.isEmpty, KosherIdentity.ids.contains(id) || okIDs.contains(id) { byID.insert(n) }
            else if KosherIdentity.needsID(n) {
                if id == nil ? KosherIdentity.names[n] == nil : !(id!.isEmpty && KosherIdentity.unmistakable(n)) { other.insert(n) }
            }
        }
        func isListed(_ n: String) -> Bool { byID.contains(n) || (!other.contains(n) && self.isListed(n)) }
        func isTrusted(_ n: String) -> Bool { !other.contains(n) && trusted.contains(n) }
        if norm.isEmpty { return false }
        if norm.contains(where: blocked.contains) { return false }
        let femaleOn = femaleMusicEnabled
        if !femaleOn && norm.contains(where: isFemale) { return false }
        if norm.contains(where: isTrusted) { return true }
        return norm.allSatisfy { isListed($0) || (femaleOn && isFemale($0)) }
    }

    /// "איתי דוד - Itay David" -> both names. Only a Hebrew half joined to a non-Hebrew one counts, so other names with a
    /// dash stay whole. Both halves go through every rule, so a joined name never lets in more than its parts would.
    static func spellings(_ name: String) -> [String] {
        func hebrew(_ s: String) -> Bool { s.unicodeScalars.contains { (0x5D0 ... 0x5EA).contains($0.value) } }
        for sep in [" - ", " – ", " | ", " / ", "-"] {
            let p = name.components(separatedBy: sep).map(KotlinString.trim)
            if p.count == 2, !normalize(p[0]).isEmpty, !normalize(p[1]).isEmpty, hebrew(p[0]) != hebrew(p[1]) { return p }
        }
        return [name]
    }

    /// The rule applied to a list of credited artist names (no enabled check), for callers with raw names.
    public func artistsAllowed(_ names: [String], ids: [String]? = nil) -> Bool {
        lock.lock(); defer { lock.unlock() }
        prepare()
        return namesAllowed(names, ids: ids)
    }

    /// A single song/video the admin blocked by its YouTube ID.
    public func isBlockedSong(_ id: String) -> Bool {
        if id.isEmpty { return false }
        return rules.current().blockedSongs.contains(id)
    }

    /// True if an artist with this name may be shown (used for search suggestions).
    public func allowsArtistName(_ name: String) -> Bool {
        if !enabled { return true }
        return artistsAllowed([name])
    }

    public static func isPodcastSong(_ song: KosherSong) -> Bool {
        song.podcastId != nil || song.musicVideoType == "MUSIC_VIDEO_TYPE_PODCAST_EPISODE"
    }

    public func allowsSong(_ song: KosherSong) -> Bool {
        if !enabled || song.isLocal || song.isUploaded { return true }
        if Self.isPodcastSong(song) { return false }
        if isBlockedSong(song.id) { return false }
        if KosherIdentity.works.contains(song.id) { return true }
        // Judge by the credited artists; the canonical list is only a fallback.
        let credited = song.artists.isEmpty ? (song.canonicalArtists ?? []) : song.artists
        return artistsAllowed(credited, ids: song.artists.isEmpty ? [] : song.artistIds ?? [])
    }

    /// True if this item should be shown under the current kosher settings.
    public func allows(_ item: KosherItem) -> Bool {
        if !enabled { return true }
        switch item {
        case let .song(s): return allowsSong(s)
        case let .artist(name, id): return artistsAllowed([name], ids: [id])
        case let .album(a): return KosherIdentity.works.contains(a.id) || artistsAllowed(a.artists, ids: a.artistIds ?? [])
        case .podcast, .episode: return false
        case let .playlist(p): return allowsPlaylist(p)
        case let .browse(isPodcast): return !isPodcast
        case .other: return true // moods/genres browse items: whatever they open is filtered on its own
        }
    }

    /// The user's own playlists always show. Other playlists only show when their creator is on the kosher list.
    public func allowsPlaylist(_ item: KosherPlaylist) -> Bool {
        if !enabled || item.isLocal || item.isEditable || item.inLibrary { return true }
        if item.id == "LM" || item.id == "SE" { return true } // Liked Music / Episodes for Later
        guard let author = item.author, !KotlinString.trim(author).isEmpty else {
            lock.lock(); prepare(); lock.unlock()
            return false
        }
        return artistsAllowed(Self.splitAuthor(author))
    }

    public static func splitAuthor(_ author: String) -> [String] {
        KotlinString.split(author, [",", "&", " x ", " and "]).map(KotlinString.trim)
    }

    // MARK: Store refresh (Mostly Music public Shopify catalog)

    public func refresh(force: Bool = false) async {
        let now = nowMillis()
        if !force && !KotlinString.trim(settings.kosherWhitelistCache).isEmpty &&
            now - settings.kosherWhitelistUpdatedAt < Self.refreshIntervalMs { return }
        let titles = await collect("\(Self.store)/collections.json?limit=250", "collections", "title", maxPages: 10)
        let vendors = await collect("\(Self.store)/products.json?limit=250", "products", "vendor", maxPages: 40)
        let femaleVendors = await collect("\(Self.store)/collections/female-vocalists/products.json?limit=250", "products", "vendor", maxPages: 5)
        let artists = Self.distinct((titles + vendors).map(KotlinString.trim).filter(Self.looksLikeArtist))
        if artists.count < Self.minArtists { return } // a bad fetch must never shrink the list
        let femaleNames = Self.distinct(femaleVendors.map(KotlinString.trim).filter(Self.looksLikeArtist))
        let cache = "{\"artists\":" + KJson.stringArray(artists) + ",\"female\":" + KJson.stringArray(femaleNames) + "}"
        lock.lock()
        settings.kosherWhitelistCache = cache
        settings.kosherWhitelistUpdatedAt = now
        applyCache(cache)
        lock.unlock()
    }

    private func collect(_ base: String, _ listKey: String, _ field: String, maxPages: Int) async -> [String] {
        var out: [String] = []
        for page in 1 ... maxPages {
            guard let arr = await fetchArray("\(base)&page=\(page)", listKey), !arr.isEmpty else { break }
            for el in arr {
                if let o = el as? [String: Any], let v = try? KJson.contentOrNull(o[field]) { out.append(v) }
            }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
        }
        return out
    }

    private func fetchArray(_ url: String, _ key: String) async -> [Any]? {
        guard let u = URL(string: url) else { return nil }
        for attempt in 0 ..< 3 {
            guard let (status, data) = try? await http(u) else { return nil }
            if status == 429 {
                try? await Task.sleep(nanoseconds: UInt64(8_000 * (attempt + 1)) * 1_000_000)
                continue
            }
            if !(200 ..< 300).contains(status) { return nil }
            guard let root = try? KJson.object(try KJson.parse(String(decoding: data, as: UTF8.self))) else { return nil }
            return (try? KJson.array(root[key])) ?? []
        }
        return nil
    }

    static func distinct(_ a: [String]) -> [String] {
        var seen = Set<String>(); return a.filter { seen.insert($0).inserted }
    }

    static let labelMarkers = [
        "production", "studio", " films", "graphic", "entertainment", " media", "samvix", "toveedo", "iceberg",
        "greentec", "goldstar", "naki radio", " zing", "shazak", "cchf", "bonei olam", "chofetz chaim",
        "project inspire", "torah umesorah", "aderet", "sameach", "regal", "chazak", "neuhaus", "singular",
        "dream catch", "double m", "factor", "morah music", "zichron", "mostlymusic", "mostly music", "garbose",
        "kol neshama", "limelight", "mrm music", "menucha", "hachai", "judaica press", "artscroll", "israel bookshop",
    ]
    static let categoryMarkers = [
        "book", "novel", "thriller", "dvd", " cd ", "mp3", "usb", "video", "player", "speaker", "charger", "cable",
        "headphone", "earphone", "microphone", "memory", "flash drive", "flashlight", "playjector", "electronic",
        "blowout", "featured", "assorted", " section", " new ", "newly", "popular ", " top ", "pre-order",
        "coming soon", "wholesale", "daily deal", "cyber", "black friday", "gift card", "cross-sell", "one product",
        "test ", "available", "owned by", " singles", "single song", "single cover", "sheet music", "songbook",
        "playbook", "playback", " services", " tours", "digital album", "download", "chanuk", "pesach", "passover",
        "succos", "sukkos", "sukkah", "shavuos", "purim", "lag baomer", "lag ba", "tisha", "rosh hashana",
        "yom kippur", "three weeks", "tu b", "shabbos ", "wedding", "holiday", "seasonal", "midwinter", "mid winter",
        "fall sale", "toys", "fitness", "workout", "comedy", "humor", "documentar", "concert", "musical", "parenting",
        "halacha", "history", "holocaust", "inspiration", "middos", "biography", "cookbook", "haggad", "megil",
        "pirkei", "parsha", "torah related", "torah/tanach", "torah live", " program", "rental", "wonders",
        "products", "owned", "album download", "niflaos", "shape kosher", "short stories", "tween", "teen novel",
        "stage of life", "living torah", "museum", "endnote", "emunah", "eternity", "growth", "grovais", "growise",
        "portable",
    ]
    static let categoryExact: Set<String> = [
        "music", "audio", "videos", "all", "free", "english", "yiddish", "israeli", "israel", "kosher", "children",
        "childrens videos", "children books", "comics", "instrumental", "instrumental music", "dance/fitness",
        "female music", "female vocalists", "solo artists", "services", "new", "fitness", "humor sale",
        "high holidays", "holidays", "weddings +", "womens only", "womens performances", "women's cinema",
        "mp3 collections", "mp3 players", "usb collections", "video downloads", "video rentals", "digital album",
        "one product", "test collection", "audio books", "nigun music", "naki radio", "groups", "choirs", "cantorial",
        "sephardic/ladino", "klezmer/jazz", "yiddish music", "yiddish concerts", "hebrew videos", "kids titles",
        "boys only", "on sale", "new albums", "audio book",
    ]

    public static func looksLikeArtist(_ name: String) -> Bool {
        let t = KotlinString.lowercase(KotlinString.trim(name))
        if KotlinString.length(t) < 2 || categoryExact.contains(t) { return false }
        if categoryMarkers.contains(where: { t.contains($0) }) { return false }
        if labelMarkers.contains(where: { t.contains($0) }) { return false }
        return true
    }
}
