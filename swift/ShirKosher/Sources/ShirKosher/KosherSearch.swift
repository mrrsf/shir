import Foundation

/// A section of search results (mirrors SearchSummary in the Kotlin app).
public struct KosherSearchSection: Equatable, Sendable {
    public var title: String
    public var songs: [KosherSong]
    public var isTopResult: Bool
    public init(title: String, songs: [KosherSong], isTopResult: Bool = false) {
        self.title = title; self.songs = songs; self.isTopResult = isTopResult
    }
}

/// Makes kosher search useful instead of mostly empty. Port of KosherSearch.kt.
public enum KosherSearch {
    private static let noiseInTitle = try! NSRegularExpression(
        pattern: #"\s*[\(\[][^\)\]]*(official|video|audio|lyric|live|remaster|version|clip|hd|4k)[^\)\]]*[\)\]]"#,
        options: [.caseInsensitive]
    )

    /// Kosher artist names matching what the user has typed so far, best matches first.
    public static func artistSuggestions(_ query: String, limit: Int = 6, whitelist: KosherWhitelist) -> [String] {
        if !whitelist.enabled { return [] }
        let q = KosherWhitelist.normalize(query)
        if q.isEmpty { return [] }
        let rules = whitelist.rules.current()
        let preferred = Set((rules.trusted + KosherHomeFeed.featuredNames).map(KosherWhitelist.normalize))
        var seen = Set<String>()
        var ranked: [(name: String, rank: Int, pref: Int, order: Int)] = []
        for name in rules.trusted + rules.extraArtists + KosherSeed.artists {
            let n = KosherWhitelist.normalize(name)
            guard seen.insert(n).inserted else { continue } // distinctBy(normalize)
            guard whitelist.allowsArtistName(name) else { continue }
            let rank: Int
            if n.hasPrefix(q) { rank = 0 }
            else if n.split(separator: " ", omittingEmptySubsequences: false).contains(where: { $0.hasPrefix(q) }) { rank = 1 }
            else if KotlinString.length(q) >= 3 && n.contains(q) { rank = 2 }
            else { continue }
            ranked.append((name, rank, preferred.contains(n) ? 0 : 1, ranked.count))
        }
        // Kotlin's sortedWith is stable, so ties keep list order.
        ranked.sort { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            if a.pref != b.pref { return a.pref < b.pref }
            let la = KotlinString.length(a.name), lb = KotlinString.length(b.name)
            if la != lb { return la < lb }
            return a.order < b.order
        }
        return ranked.prefix(limit).map(\.name)
    }

    /// The title cleaning used to look for kosher covers of hidden songs ("Song (Official Video) - X" -> "Song").
    public static func cleanTitle(_ title: String) -> String {
        let ns = title as NSString
        let stripped = noiseInTitle.stringByReplacingMatches(in: title, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        return KotlinString.trim(KotlinString.substringBefore(stripped, " - "))
    }

    /// Searches run for hidden (secular) songs: "<title> cover" and "<title> acapella" for up to two titles.
    public static func coverQueries(hiddenSongs: [KosherSong]) -> [String] {
        var seen = Set<String>()
        let titles = hiddenSongs.map { cleanTitle($0.title) }
            .filter { KotlinString.length($0) >= 2 }
            .filter { seen.insert(KotlinString.lowercase($0)).inserted }
            .prefix(2)
        return titles.flatMap { ["\($0) cover", "\($0) acapella"] }
    }

    /// Extra sections above the normal (filtered) results: kosher versions of hidden songs, or popular kosher music
    /// when nothing is left. `searchSongs` runs a song search (the app's YouTube search).
    public static func enrich(
        query: String,
        unfiltered: [KosherSearchSection],
        filtered: [KosherSearchSection],
        whitelist: KosherWhitelist,
        quickPicks: [KosherSong],
        searchSongs: (String) async throws -> [KosherSong]
    ) async -> [KosherSearchSection] {
        if !whitelist.enabled { return filtered }
        let shownIds = Set(filtered.flatMap { $0.songs.map(\.id) })
        let hidden = unfiltered.flatMap(\.songs).filter { !shownIds.contains($0.id) && !KosherWhitelist.isPodcastSong($0) }
        var extra: [KosherSearchSection] = []
        if !hidden.isEmpty {
            var versions: [KosherSong] = []
            for variant in coverQueries(hiddenSongs: hidden) {
                let songs = (try? await searchSongs(variant)) ?? []
                versions += songs.filter(whitelist.allowsSong)
            }
            var seen = Set<String>()
            let unique = versions.filter { seen.insert($0.id).inserted }.filter { !shownIds.contains($0.id) }.prefix(10)
            if !unique.isEmpty { extra.append(KosherSearchSection(title: "Kosher versions", songs: Array(unique))) }
        }
        if filtered.isEmpty && extra.isEmpty && !quickPicks.isEmpty {
            extra.append(KosherSearchSection(title: "Nothing kosher found for \"\(query)\". Try these", songs: Array(quickPicks.prefix(10))))
        }
        if extra.isEmpty { return filtered }
        // Keep YouTube's top result first if there is one, then our sections, then the rest.
        let top = Array(filtered.prefix { $0.isTopResult })
        return top + extra + Array(filtered.dropFirst(top.count))
    }
}
