import Foundation

/// The order for shuffle: every song once before any comes again, an artist's songs spread over the whole list instead of in
/// clumps, and what you heard lately towards the end. (Also used by the Watch.)
enum Shuffle {
    struct Song { var id: String, title: String, artists: [String], album: String = ""
        /// The same for two recordings of one song by one singer.
        var name: String { Shuffle.bare(title) + "|" + Shuffle.plain(artists.first ?? "") } }

    private static func plain(_ s: String) -> String { String(s.lowercased().folding(options: .diacriticInsensitive, locale: nil).unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init)) }
    /// A title without what's in brackets or after a dash: "Song (Live)" is that song again.
    private static func bare(_ s: String) -> String {
        let t = plain(s.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression).replacingOccurrences(of: #"\s+-\s.*$"#, with: "", options: .regularExpression))
        return t.isEmpty ? plain(s) : t
    }
    private struct Card { var id: String, title: String, whole: String, artists: Set<String>, first: String, album: String
        init(_ s: Song) { id = s.id; title = Shuffle.bare(s.title); whole = Shuffle.plain(s.title); let a = s.artists.map(Shuffle.plain).filter { !$0.isEmpty }; artists = Set(a); first = a.first ?? ""; album = Shuffle.plain(s.album) } }

    /// Positions in `list`, in the order to play them. `after`: what plays just before (the latest last). `heard`: ids, latest first.
    /// The same song in the list twice is played once.
    static func order(_ list: [Song], after: [Song] = [], heard: [String] = []) -> [Int] {
        let cards = list.map(Card.init); var seen = Set<String>(), pool: [Int] = []
        for i in cards.indices where seen.insert(cards[i].id).inserted && seen.insert("\(cards[i].whole)|\(cards[i].first)").inserted { pool.append(i) }
        // How lately: 1 = just now, 0 = not among the last ones.
        var lately: [String: Double] = [:]; for (k, id) in heard.enumerated() where lately[id] == nil { lately[id] = 1 - Double(k) / Double(max(1, heard.count)) }
        var place: [Int: Double] = [:]
        for (_, l) in Dictionary(grouping: pool, by: { cards[$0].first }) {
            // An artist's songs at even distances, starting anywhere; the ones not heard lately first.
            let mine = l.map { ($0, Double.random(in: 0..<1) + (lately[cards[$0].id] ?? 0)) }.sorted { $0.1 < $1.1 }.map(\.0), n = Double(l.count), from = Double.random(in: 0..<1)
            for (k, i) in mine.enumerated() { place[i] = (Double(k) + from * 0.8 + Double.random(in: 0..<0.2)) / n * (1 - 0.45 * (lately[cards[i].id] ?? 0)) + 0.45 * (lately[cards[i].id] ?? 0) }
        }
        return spaced(pool.sorted { place[$0]! < place[$1]! }, cards, after.map(Card.init))
    }
    /// The same order as far as possible, without an artist following himself.
    static func space(_ list: [Song], after: [Song] = []) -> [Int] { spaced(Array(list.indices), list.map(Card.init), after.map(Card.init)) }

    private static func spaced(_ order: [Int], _ cards: [Card], _ after: [Card]) -> [Int] {
        var left = order, out: [Int] = [], last = after
        var many = Dictionary(grouping: order, by: { cards[$0].first }).mapValues(\.count)
        while !left.isEmpty {
            var best = 0, low = Double.infinity
            // An artist with as many songs left as all others together goes every other time from here, or he'd fill the end.
            let most = many.max { $0.value < $1.value }
            // More than half the list is his: then he can't be kept apart, and it's even all through instead.
            let toomany = (most?.value ?? 0) * 2 > left.count + 1
            let full = toomany ? nil : most.flatMap { $0.value * 2 >= left.count && last.last?.artists.contains($0.key) != true ? $0.key : nil }
            for k in 0..<left.count {
                if full == nil, k >= 16 { break }
                if let full, cards[left[k]].first != full { continue }
                let c = cards[left[k]]; var bad = Double(k)
                for (back, b) in last.suffix(10).reversed().enumerated() {
                    if back < 3, !c.artists.isDisjoint(with: b.artists) { bad += [toomany ? 7 : 1000, 9, 4][back] }
                    if back < 1, !c.album.isEmpty, c.album == b.album { bad += 20 }
                    if c.title == b.title { bad += 400 / Double(back + 1) }
                }
                if bad < low { low = bad; best = k }
                if full != nil, bad < Double(k) + 1 { break }
            }
            let i = left.remove(at: best); many[cards[i].first]! -= 1; out.append(i); last.append(cards[i])
        }
        return out
    }
}
