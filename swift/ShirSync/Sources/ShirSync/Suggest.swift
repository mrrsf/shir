import Foundation
import ShirKosher

func songKey(_ s: String) -> String { String(String.UnicodeScalarView(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })) }

/// Everything a singer has out: every album, EP and single, song by song, plus songs on other people's albums.
@MainActor final class Catalog: ObservableObject {
    struct Group: Identifiable { var id: String; var title: String; var year: String; var thumb: String; var kind: String; var picks: [Pick] }
    private static var all: [String: Catalog] = [:]
    static func of(_ a: ArtistItem) -> Catalog { if let c = all[a.id] { return c }; let c = Catalog(a); all[a.id] = c; return c }
    static func forget() { all = [:] }
    let artist: ArtistItem
    @Published private(set) var page: ArtistPage?
    @Published private(set) var releases: [AlbumItem] = []
    @Published private(set) var groups: [Group] = []
    @Published private(set) var checked = 0
    @Published private(set) var done = false
    @Published private(set) var failed = false
    @Published private(set) var missed = 0
    private var job: Task<Void, Never>?
    private init(_ a: ArtistItem) { artist = a }
    var count: Int { groups.reduce(0) { $0 + $1.picks.count } }
    var picks: [Pick] { groups.flatMap(\.picks) }
    /// The first five, set once: they don't move while the rest is being counted.
    var top: [Pick] { Array((page?.songs ?? []).filter(Kosher.shared.ok).prefix(5)).map { Pick(track: $0, album: $0.album?.name ?? "") } }
    var albums: [AlbumItem] { releases.filter { ($0.kind ?? "Album") == "Album" } }
    var singles: [AlbumItem] { releases.filter { ($0.kind ?? "Album") != "Album" } }

    func load(again: Bool = false) {
        if again, job == nil { page = nil; done = false; failed = false; groups = []; missed = 0; checked = 0 }
        guard job == nil, !done else { return }
        failed = false
        job = Task { await run(); job = nil }
    }
    private struct More: Codable { var songs: [Track]; var albums: [AlbumItem]? = nil }
    private func run() async {
        let k = Kosher.shared
        let p: ArtistPage
        await k.settled()
        do { p = try await Backend.shared.artist(artist.id) } catch { failed = true; return }
        page = p
        // On a singer's own page YouTube leaves his name off the albums: without it the filter would drop them all.
        // Each song on them is still checked by its own singers below.
        func own(_ l: [AlbumItem]) -> [AlbumItem] {
            l.map { a in var a = a; if a.artists.isEmpty { a.artists = [ArtistRef(name: p.name.isEmpty ? artist.name : p.name, id: artist.id)] }; return a }.filter(k.ok)
        }
        if p.fullAlbums == true { releases = own(p.albums) }
        let more = try? await Backend.shared.call("artistMore", [artist.id, p.name, [Any](), p.fullAlbums != true], as: More.self)
        if p.fullAlbums != true { var ids = Set<String>(); releases = own(ShirSync.releases(((more?.albums ?? []) + p.albums).filter { ids.insert($0.id).inserted }, .all)) }
        // Five albums at a time.
        var pages: [String: AlbumPage] = [:], todo = releases.map(\.id)[...]
        func get(_ id: String) async -> (String, AlbumPage?) {
            if let x = try? await Backend.shared.album(id) { return (id, x) }
            try? await Task.sleep(nanoseconds: 800_000_000); return (id, try? await Backend.shared.album(id))
        }
        await withTaskGroup(of: (String, AlbumPage?).self) { g in
            for _ in 0..<5 { if let id = todo.popFirst() { g.addTask { await get(id) } } }
            for await (id, x) in g { if let x { pages[id] = x } else { missed += 1 }; checked += 1; if let n = todo.popFirst() { g.addTask { await get(n) } } }
        }
        // A single that's also on an album counts once, with the album.
        var seen = Set<String>(), ids = Set<String>(), made: [String: Group] = [:]
        for a in albums + singles {
            guard let x = pages[a.id] else { continue }
            let single = (a.kind ?? "Album") != "Album"
            var picks: [Pick] = []
            for (i, t) in x.songs.enumerated() {
                var t = t; if t.thumb.isEmpty { t.thumb = x.thumb }; if t.artists.isEmpty { t.artists = x.artists }
                let key = songKey(t.title)
                guard k.ok(t), ids.insert(t.id).inserted, !(single && seen.contains(key)) else { continue }
                seen.insert(key); picks.append(Pick(track: t, album: x.title, year: x.year, number: single && x.songs.count == 1 ? 0 : i + 1, kind: a.kind ?? "Album", by: x.artists.first?.name))
            }
            if !picks.isEmpty { made[a.id] = Group(id: a.id, title: x.title, year: x.year, thumb: x.thumb.isEmpty ? a.thumb : x.thumb, kind: a.kind ?? "Album", picks: picks) }
        }
        var out = (albums + singles).compactMap { made[$0.id] }
        let rest = ((more?.songs ?? []) + p.songs).filter { $0.videoType != "video" && k.ok($0) && !ids.contains($0.id) && seen.insert(songKey($0.title)).inserted && ids.insert($0.id).inserted }
        if !rest.isEmpty { out.append(Group(id: "rest", title: "With other singers", year: "", thumb: rest[0].thumb, kind: "", picks: rest.map { Pick(track: $0, album: $0.album?.name ?? "") })) }
        groups = out; done = true
        Backend.shared.addLog("catalogue \(p.name): \(releases.count) releases, \(count) songs, \(missed) missed")
    }
}

/// A playlist Shir Sync suggests.
struct Mix: Hashable, Identifiable {
    enum Kind: Hashable { case played([Track]), theme([String]), essentials(String, ArtistItem?) }
    var id: String, title: String, sub: String, kind: Kind
}

@MainActor final class Suggest: ObservableObject {
    static let shared = Suggest()
    @Published private(set) var forYou: [Mix] = []
    @Published private(set) var counts: [String: Int] = [:]          // plays in Shir, by song
    @Published private(set) var ready: [String: [Track]] = [:]       // songs of the suggestions already looked up
    @Published private(set) var faces: [String: ArtistItem] = [:]
    private struct Kept: Codable { var at: Date; var songs: [Track] }
    private let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("suggest.json")
    private var kept: [String: Kept] = [:]
    private var started = false
    private var looking: [String: Task<[Track], Never>] = [:]

    static let themes: [Mix] = [
        ("Shabbos Table", "Zemiros and Shabbos songs", ["shabbos zemiros", "shabbos songs", "zemiros shabbos", "yom zeh mechubad", "lecha dodi"]),
        ("Kumzitz", "Slow and heartfelt", ["kumzitz", "acoustic jewish songs", "slow jewish songs", "shlomo carlebach songs", "kumzitz live"]),
        ("Simcha Dance", "Wedding and dancing songs", ["jewish wedding dance", "simcha dance", "jewish dance music", "freilach", "od yishama"]),
        ("Chassidic Classics", "Songs everyone knows", ["chassidic songs", "chassidish music", "chassidic classics", "chassidic wedding songs", "chabad niggunim"]),
        ("Classic Hits", "Jewish music through the years", ["classic jewish music", "mbd classics", "avraham fried classics", "jewish hits", "best jewish songs"]),
        ("Acapella", "Voices only", ["jewish acapella", "acapella sefira", "maccabeats", "acapella medley jewish", "sefirah acapella"]),
        ("Niggunim", "Sung from the heart", ["niggun", "niggunim", "chassidic niggun", "breslov niggun", "carlebach niggun"]),
    ].map { Mix(id: "theme-" + $0.0, title: $0.0, sub: $0.1, kind: .theme($0.2)) }

    init() { if let d = try? Data(contentsOf: file), let k = try? JSONDecoder().decode([String: Kept].self, from: d) { kept = k; ready = k.mapValues(\.songs) } }

    /// Singers you follow first, then well-known ones.
    var essentials: [Mix] {
        let k = Kosher.shared, mine = Account.shared.lib.followed.filter(k.ok)
        var seen = Set<String>()
        let a = mine.map { (Kosher.halves([ArtistRef(name: $0.name, id: "")])[0].name, Optional($0)) } + KosherHomeFeed.featuredNames.filter { k.whitelist.allowsArtistName($0) }.map { ($0, faces[$0]) }
        return Array(a.filter { seen.insert($0.0).inserted }.prefix(14)).map { Mix(id: "ess-" + $0.0, title: "\($0.0) Essentials", sub: "His best-known songs", kind: .essentials($0.0, $0.1)) }
    }
    func start() {
        guard !started else { return }
        started = true
        Task {
            await Kosher.shared.settled(); await plays()
            await Backend.shared.waitReady()
            for m in Self.themes { _ = await songs(m) }                      // one after the other, quietly, so covers fill in
            for m in essentials.prefix(8) { _ = await songs(m) }
        }
    }
    func plays() async {
        guard let all = await Account.shared.plays() else { return }
        let k = Kosher.shared, now = Date().timeIntervalSince1970, day = 86400.0
        var n: [String: (t: Track, plays: Int, last: Double, recent: Double)] = [:]
        for (t, at) in all { var x = n[t.id] ?? (t, 0, 0, 0); x.plays += 1; x.last = max(x.last, at); x.recent += exp(-(now - at) / (14 * day)); n[t.id] = x }
        counts = n.mapValues(\.plays)
        let good = n.values.filter { k.ok($0.t) }, span = now - (all.map(\.1).min() ?? now)
        var out: [Mix] = []
        let most = good.filter { $0.plays > 1 }.sorted { ($0.plays, $0.last) > ($1.plays, $1.last) }.prefix(50).map(\.t)
        if most.count > 3 { out.append(Mix(id: "most", title: "Most Played", sub: "What you play most in Shir", kind: .played(Array(most)))) }
        if span > 21 * day {     // until there's a few weeks of listening these would be the same songs again
            let rep = good.filter { $0.recent > 1.2 }.sorted { $0.recent > $1.recent }.prefix(30).map(\.t)
            if rep.count > 3 { out.append(Mix(id: "repeat", title: "On Repeat", sub: "Your last few weeks", kind: .played(Array(rep)))) }
            let old = good.filter { $0.plays > 2 && now - $0.last > 30 * day }.sorted { $0.plays > $1.plays }.prefix(30).map(\.t)
            if old.count > 3 { out.append(Mix(id: "old", title: "Forgotten Favourites", sub: "Loved, then left for a while", kind: .played(Array(old)))) }
        }
        var ids = Set<String>(); let lately = all.sorted { $0.1 > $1.1 }.map(\.0).filter { k.ok($0) && ids.insert($0.id).inserted }.prefix(40)
        if lately.count > 3 { out.append(Mix(id: "lately", title: "Played Lately", sub: "Newest first", kind: .played(Array(lately)))) }
        forYou = out
    }
    /// A suggestion's songs; looked up once a day.
    func songs(_ m: Mix) async -> [Track] {
        let k = Kosher.shared
        if case let .played(t) = m.kind { return t.filter(k.ok) }
        if let c = kept[m.id], Date().timeIntervalSince(c.at) < 86400 { return c.songs.filter(k.ok) }
        if let l = looking[m.id] { return await l.value }
        let t = Task { await look(m) }; looking[m.id] = t; defer { looking[m.id] = nil }
        let r = await t.value
        if r.count > 3 { kept[m.id] = Kept(at: Date(), songs: r); ready[m.id] = r; if let d = try? JSONEncoder().encode(kept) { try? d.write(to: file, options: .atomic) } }
        return r.isEmpty ? (ready[m.id] ?? []).filter(k.ok) : r
    }
    private func look(_ m: Mix) async -> [Track] {
        let k = Kosher.shared
        switch m.kind {
        case let .played(t): return t
        case let .theme(qs):
            let lists = await withTaskGroup(of: (Int, [Track]).self) { g in
                for (i, q) in qs.enumerated() { g.addTask { (i, (try? await Backend.shared.search(q, "song"))?.songs ?? []) } }
                var o = Array(repeating: [Track](), count: qs.count); for await (i, t) in g { o[i] = t.filter { $0.videoType != "video" && k.ok($0) } }; return o
            }
            var out: [Track] = [], ids = Set<String>(), per: [String: Int] = [:]      // a song from each search in turn, at most 3 a singer
            for n in 0..<(lists.map(\.count).max() ?? 0) { for l in lists where n < l.count {
                let t = l[n], a = t.artists.first?.name ?? ""
                if per[a, default: 0] < 3, ids.insert(songKey(t.title)).inserted { per[a, default: 0] += 1; out.append(t) } } }
            return Array(out.prefix(40))
        case let .essentials(name, known):
            var a = known
            if a == nil { a = (try? await Backend.shared.search(name, "artist"))?.artists.first(where: { k.ok($0) && Kosher.halves([ArtistRef(name: $0.name, id: "")]).contains { songKey($0.name) == songKey(name) } }) ; if let a { faces[name] = a } }
            var out = (a == nil ? nil : try? await Backend.shared.artist(a!.id))?.songs ?? []
            out += ((try? await Backend.shared.search(name, "song"))?.songs ?? []).filter { t in t.artists.contains { x in x.id == a?.id || Kosher.halves([x]).contains { songKey($0.name) == songKey(name) } } }
            var ids = Set<String>(); return Array(out.filter { $0.videoType != "video" && k.ok($0) && ids.insert(songKey($0.title)).inserted }.prefix(25))
        }
    }
    #if DEBUG
    func demo(_ t: [Track]) { forYou = [Mix(id: "most", title: "Most Played", sub: "What you play most in Shir", kind: .played(t)), Mix(id: "lately", title: "Played Lately", sub: "Newest first", kind: .played(t.reversed()))]; for (i, x) in t.enumerated() { counts[x.id] = 40 - i * 3 } }
    #endif
}
