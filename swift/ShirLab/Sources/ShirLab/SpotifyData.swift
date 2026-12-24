import Foundation

/// Reads the files Spotify sends you ("Download your data" on its website): the account data (playlists, liked songs, the last
/// year) and the extended streaming history (everything you ever played). No Spotify sign-in, so it works for anyone with Shir.
struct SpotifyData: Codable, Sendable {
    struct Song: Codable, Hashable, Sendable { var title: String; var artist: String; var album: String; var seconds: Int? = nil; var others: [String]? = nil; var isrc: String? = nil }   // others: the guests; isrc: the recording's own worldwide ID
    struct List: Codable, Sendable { var name: String; var songs: [Song]; var key: String? = nil; var id: String { key ?? name } }   // key: two playlists with one name stay apart
    struct Play: Codable, Sendable { var song: Song; var at: Double }
    var lists: [List] = []
    var liked: [Song] = []
    var artists: [String] = []
    var plays: [Play] = []
    var closed: [String] = []        // playlists Spotify didn't open up (made by others)
    var isEmpty: Bool { lists.isEmpty && liked.isEmpty && artists.isEmpty && plays.isEmpty }

    /// `files`: name and contents, zips included. `inflate` unpacks one deflated file (its packed bytes, its real size).
    static func read(_ files: [(String, Data)], inflate: (Data, Int) -> Data?) -> SpotifyData {
        var out = SpotifyData(), short: [Play] = [], long: [Play] = []
        let day = DateFormatter(); day.locale = Locale(identifier: "en_US_POSIX"); day.timeZone = TimeZone(identifier: "UTC"); day.dateFormat = "yyyy-MM-dd HH:mm"
        let iso = ISO8601DateFormatter()
        func song(_ d: [String: Any], _ t: String, _ a: String, _ b: String) -> Song? {
            guard let t = d[t] as? String, let a = d[a] as? String, !t.isEmpty, !a.isEmpty else { return nil }
            return Song(title: t, artist: a, album: d[b] as? String ?? "")
        }
        func take(_ name: String, _ data: Data) {
            guard name.lowercased().hasSuffix(".json"), let j = try? JSONSerialization.jsonObject(with: data) else { return }
            if let o = j as? [String: Any] {
                for p in o["playlists"] as? [[String: Any]] ?? [] {
                    let s = (p["items"] as? [[String: Any]] ?? []).compactMap { ($0["track"] as? [String: Any]).flatMap { song($0, "trackName", "artistName", "albumName") } }
                    if !s.isEmpty { out.lists.append(List(name: p["name"] as? String ?? "Playlist", songs: s)) }
                }
                out.liked += (o["tracks"] as? [[String: Any]] ?? []).compactMap { song($0, "track", "artist", "album") }
                // Only the library file has both; other files use "artists" for other things.
                if o["tracks"] != nil { out.artists += (o["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String } }
            } else if let l = j as? [[String: Any]] {
                for e in l {
                    if let end = e["endTime"] as? String, let at = day.date(from: end), (e["msPlayed"] as? Double ?? 0) >= 30_000, let s = song(e, "trackName", "artistName", "-") {
                        short.append(Play(song: s, at: at.timeIntervalSince1970))
                    } else if let ts = e["ts"] as? String, let at = iso.date(from: ts), (e["ms_played"] as? Double ?? 0) >= 30_000,
                              let s = song(e, "master_metadata_track_name", "master_metadata_album_artist_name", "master_metadata_album_album_name") {
                        long.append(Play(song: s, at: at.timeIntervalSince1970))
                    }
                }
            }
        }
        for (n, d) in files {
            if d.starts(with: [0x50, 0x4B, 0x03, 0x04]) { for (n, d) in unzip(d, inflate) { take(n, d) } } else { take(n, d) }
        }
        // Both downloads cover the last year: the full history wins, the other only adds what's outside it.
        if let a = long.map(\.at).min(), let b = long.map(\.at).max() { short.removeAll { $0.at >= a - 60 && $0.at <= b + 60 } }
        var seen = Set<String>()
        out.plays = (long + short).sorted { $0.at < $1.at }.filter { seen.insert("\(Int($0.at))|\($0.song.title)").inserted }
        var s = Set<Song>(); out.liked = out.liked.filter { s.insert($0).inserted }
        return out
    }

    /// The .json files in a zip, found through the list at its end.
    static func unzip(_ z: Data, _ inflate: (Data, Int) -> Data?) -> [(String, Data)] {
        let b = [UInt8](z), n = b.count
        func u16(_ i: Int) -> Int { i + 1 < n ? Int(b[i]) | Int(b[i + 1]) << 8 : 0 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        guard n > 22, let end = stride(from: n - 22, through: max(0, n - 65_557), by: -1).first(where: { u32($0) == 0x0605_4B50 }) else { return [] }
        var p = u32(end + 16), out: [(String, Data)] = []
        for _ in 0..<u16(end + 10) {
            guard p + 46 <= n, u32(p) == 0x0201_4B50 else { break }
            let method = u16(p + 10), packed = u32(p + 20), size = u32(p + 24), nl = u16(p + 28), at = u32(p + 42)
            guard p + 46 + nl <= n else { break }
            let name = String(decoding: b[(p + 46)..<(p + 46 + nl)], as: UTF8.self)
            p += 46 + nl + u16(p + 30) + u16(p + 32)
            guard name.lowercased().hasSuffix(".json"), size < 200_000_000, at + 30 <= n else { continue }
            let from = at + 30 + u16(at + 26) + u16(at + 28)
            guard from + packed <= n else { continue }
            let raw = Data(b[from..<(from + packed)])
            if method == 0 { out.append((name, raw)) } else if method == 8, let d = inflate(raw, size) { out.append((name, d)) }
        }
        return out
    }

    // MARK: Matching with YouTube Music
    /// A name without case, accents, vowel points and punctuation.
    static func plain(_ s: String) -> String {
        let t = s.replacingOccurrences(of: "&", with: " and ").folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        return String(String.UnicodeScalarView(t.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && !CharacterSet.nonBaseCharacters.contains($0) }))
    }
    /// Words in brackets or after a dash that make it another recording: these have to be the same on both sides.
    private static let kinds = ["live", "acapella", "a cappella", "acoustic", "remix", "vocal", "instrumental", "karaoke", "reprise", "medley", "extended", "sped", "slowed", "unplugged", "לייב", "ווקאלי", "אקפלה", "רמיקס"]
    static func parts(_ title: String) -> (name: String, kind: Set<String>) {
        var main = "", extra = "", depth = 0
        for c in title { if "([{".contains(c) { depth += 1; extra += " " } else if ")]}".contains(c) { depth = max(0, depth - 1) } else if depth > 0 { extra.append(c) } else { main.append(c) } }
        if let r = main.range(of: " - ") { extra += " " + main[r.upperBound...]; main = String(main[..<r.lowerBound]) }
        if let r = main.range(of: #"\s(feat\.?|ft\.?|featuring)\s"#, options: [.regularExpression, .caseInsensitive]) { main = String(main[..<r.lowerBound]) }
        let e = " " + extra.lowercased() + " "
        var name = plain(main); if name.isEmpty { name = plain(title) }
        return (name, Set(kinds.filter { k in e.contains(k) && e.range(of: "(?<![\\p{L}])" + k + "(?![\\p{L}])", options: .regularExpression) != nil }.map { $0 == "a cappella" ? "acapella" : $0 }))
    }
    private static func script(_ s: String) -> Bool { s.unicodeScalars.contains { (0x05D0...0x05EA).contains($0.value) } }
    /// 0 = not the same song; higher = surer.
    static func score(_ s: Song, title: String, artists: [String], album: String, seconds: Int = 0) -> Int {
        let a = parts(s.title), b = parts(title)
        let apart = s.seconds.map { $0 > 0 && seconds > 0 ? abs($0 - seconds) : -1 } ?? -1      // -1: not known
        // Spotify has it in English letters and YouTube in Hebrew ones (or the other way round): the singer and the exact length tell.
        let spelled = a.name != b.name && a.kind == b.kind && script(s.title) != script(title) && apart >= 0 && apart <= 1
        guard (a.name == b.name && a.kind == b.kind) || spelled else { return 0 }
        let want = plain(s.artist)
        let have = artists.flatMap { [$0] + $0.components(separatedBy: " - ") }.map(plain).filter { !$0.isEmpty }
        let same = have.contains { $0 == want || ($0.count > 5 && want.count > 5 && ($0.contains(want) || want.contains($0))) }
        // One of them in Hebrew letters, the other in English: the names can't be compared, so the album has to agree.
        let other = !same && artists.allSatisfy { script($0) != script(s.artist) } && !s.album.isEmpty && plain(s.album) == plain(album)
        guard same || other else { return 0 }
        if spelled { return same ? 2 : 0 }
        // The same recording has the same length. Far off is another version: only if there's nothing better.
        return 1 + (same ? 2 : 1) + (!s.album.isEmpty && plain(s.album) == plain(album) ? 1 : 0) + (apart < 0 ? 0 : apart <= 3 ? 4 : apart > 15 ? -10 : 0)
    }
}
