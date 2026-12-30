import Foundation
import ShirKosher

/// Every album, EP and single by the singers on the kosher list, made on Shir's own computer and kept on this phone.
/// YouTube's search shows only what it ranks high, so a kosher album with a common name could be missing from it.
/// It only finds things: everything still goes through the kosher filter before it's shown.
@MainActor final class AlbumIndex {
    static let shared = AlbumIndex()
    struct Entry: Sendable { var album: AlbumItem; var title: [String]; var names: [String] }
    private(set) var list: [Entry] = []
    private static let address = URL(string: "https://lists.shir.invalid/albums.json")!
    private static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("albums.json")

    private init() { Task { await load() } }
    private func load() async {
        let file = Self.file
        if let l = await Task.detached(priority: .utility, operation: { (try? Data(contentsOf: file)).flatMap(Self.read) }).value { list = l }
        let age = ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date).map { -$0.timeIntervalSinceNow } ?? .infinity
        guard list.isEmpty || age > 86_400 else { return }
        var r = URLRequest(url: Self.address); r.cachePolicy = .reloadRevalidatingCacheData
        guard let (d, h) = try? await URLSession.shared.data(for: r), (h as? HTTPURLResponse)?.statusCode == 200 else { return }
        let l = await Task.detached(priority: .utility) { () -> [Entry]? in
            guard let l = Self.read(d), !l.isEmpty else { return nil }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? d.write(to: file, options: .atomic)
            return l
        }.value
        if let l { list = l }
    }
    /// {"artists": [[id, name]], "albums": [[id, title, year, kind, cover, [artist numbers]]]}
    nonisolated private static func read(_ d: Data) -> [Entry]? {
        guard let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let ar = j["artists"] as? [[String]], let al = j["albums"] as? [[Any]] else { return nil }
        return al.compactMap { a in
            guard a.count >= 6, let id = a[0] as? String, let title = a[1] as? String, let year = a[2] as? String, let kind = a[3] as? String,
                  let cover = a[4] as? String, let by = a[5] as? [Int] else { return nil }
            let who = by.compactMap { ar.indices.contains($0) && ar[$0].count == 2 ? ArtistRef(name: ar[$0][1], id: ar[$0][0]) : nil }
            let art = cover.isEmpty ? "" : cover.replacingOccurrences(of: "~", with: "https://yt3.googleusercontent.com/")
                .replacingOccurrences(of: "^", with: "https://lh3.googleusercontent.com/") + "=w544-h544-l90-rj"
            return Entry(album: AlbumItem(id: id, title: title, artists: who, year: year.isEmpty ? nil : year, thumb: art,
                                          kind: kind == "S" ? "Single" : kind == "E" ? "EP" : "Album"),
                         title: words(title), names: words(who.map(\.name).joined(separator: " ")))
        }
    }

    // MARK: Matching
    nonisolated private static let small: Set<String> = ["the", "of", "a", "an", "and", "vol", "volume", "album"]
    /// The words that count, without accents, vowel points or punctuation.
    nonisolated static func words(_ s: String) -> [String] {
        let plain = s.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "").folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let all = plain.split { !$0.isLetter && !$0.isNumber }.map { $0.lowercased() }
        let l = all.filter { !small.contains($0) }
        return l.isEmpty ? all : l
    }
    /// Every typed word begins a word of the title (0 = exactly the title, 1 = in the title, 2 = title and singer together).
    nonisolated static func rank(_ typed: [String], _ title: [String], _ names: [String]) -> Int? {
        guard !typed.isEmpty else { return nil }
        if typed == title { return 0 }
        func has(_ l: [String], _ t: String) -> Bool { l.contains { $0.hasPrefix(t) } }
        var own = 0
        for t in typed { if has(title, t) { own += 1 } else if !has(names, t) { return nil } }
        return own == typed.count ? 1 : own > 0 ? 2 : nil
    }
    static func rank(_ a: AlbumItem, _ q: String) -> Int? { rank(words(q), words(a.title), words(a.artists.map(\.name).joined(separator: " "))) }
    /// The best fitting albums, full albums before singles. `ok` is the kosher filter.
    func find(_ q: String, _ n: Int = 12, _ ok: (AlbumItem) -> Bool) -> [AlbumItem] {
        let t = Self.words(q)
        guard t.joined().count >= 3 else { return [] }
        var got: [(Int, String, AlbumItem)] = []
        for e in list { if let r = Self.rank(t, e.title, e.names) { got.append((r * 3 + (e.album.kind == "Album" ? 0 : e.album.kind == "EP" ? 1 : 2), e.album.year ?? "", e.album)) } }
        got.sort { ($0.0, $1.1) < ($1.0, $0.1) }
        var out: [AlbumItem] = []
        for g in got where out.count < n && ok(g.2) { out.append(g.2) }
        return out
    }
    /// What the likeliest singers have out that fits what's typed, asked from YouTube: covers anything newer than the list.
    static func discographies(_ q: String, _ who: [ArtistRef], _ ok: (AlbumItem) -> Bool) async -> [AlbumItem] {
        var out: [AlbumItem] = []
        for a in who {
            guard let p = try? await Backend.shared.artist(a.id) else { continue }
            // On a singer's own page YouTube leaves his name off the albums.
            out += p.albums.map { x in var x = x; if x.artists.isEmpty { x.artists = [ArtistRef(name: p.name.isEmpty ? a.name : p.name, id: a.id)] }; return x }
                .filter { (rank($0, q) ?? 9) < 2 && ok($0) }
        }
        return out
    }
    /// The singers behind these results, those with a matching title first.
    static func likely(_ songs: [Track], _ albums: [AlbumItem], _ q: String, _ n: Int) -> [ArtistRef] {
        let t = words(q); var count: [String: (ArtistRef, Int, Int)] = [:]
        func add(_ l: [ArtistRef], _ hit: Bool) { for a in l where !a.id.isEmpty { let c = count[a.id] ?? (a, 0, count.count); count[a.id] = (a, c.1 + (hit ? 3 : 1), c.2) } }
        for a in albums { add(a.artists, rank(t, words(a.title), []) != nil) }
        for s in songs { add(s.artists, rank(t, words(s.title), []) != nil || rank(t, words(s.album?.name ?? ""), []) != nil) }
        return count.values.sorted { ($1.1, $0.2) < ($0.1, $1.2) }.prefix(n).map(\.0)
    }
}
