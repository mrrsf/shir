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
        // "… רמיקס" and "… הרמיקס הרשמי" without a dash or brackets say the same as with them.
        if let r = main.range(of: #"\s+((the\s+)?(official\s+)?remix|ה?רמיקס)(\s+(official|ה?רשמי))?\s*$"#, options: [.regularExpression, .caseInsensitive]), !plain(String(main[..<r.lowerBound])).isEmpty { extra += " remix"; main = String(main[..<r.lowerBound]) }
        let e = " " + extra.lowercased().replacingOccurrences(of: "הרמיקס", with: "רמיקס") + " "
        var name = plain(main); if name.isEmpty { name = plain(title) }
        return (name, Set(kinds.filter { k in e.contains(k) && e.range(of: "(?<![\\p{L}])" + k + "(?![\\p{L}])", options: .regularExpression) != nil }.map { $0 == "a cappella" || $0 == "אקפלה" ? "acapella" : $0 == "רמיקס" ? "remix" : $0 == "לייב" ? "live" : $0 }))
    }
    private static func script(_ s: String) -> Bool { s.unicodeScalars.contains { (0x05D0...0x05EA).contains($0.value) } }
    /// The guests a title names: "Shivti (feat. Gelf)".
    static func guests(_ title: String) -> [String] {
        guard let r = title.range(of: #"(?i)[\s(\[](feat\.?|ft\.?|featuring|with)\s"#, options: .regularExpression) else { return [] }
        let rest = title[r.upperBound...].prefix { !")]".contains($0) }
        return rest.replacingOccurrences(of: #"\s*(,|&|\band\b)\s*"#, with: "\u{1}", options: .regularExpression).split(separator: "\u{1}").map(String.init)
    }
    /// On a singer's own channel a title can hold the song in both alphabets, the singer and more: "וודקה I חיים שלמה מאיעס | Vodka I …".
    /// Each piece by itself; none when it's somebody's cover, lesson or mashup.
    private static func pieces(_ title: String) -> [(name: String, kind: Set<String>)] {
        if title.range(of: #"(?i)\b(cover|mashup|tutorial|lesson|piano|karaoke|reaction|medley|teaser|preview|snippet)\b|קאבר|קריוקי|מחרוזת|טיזר"#, options: .regularExpression) != nil { return [] }
        let l = title.replacingOccurrences(of: #"\s+[|I–—/\\-]+\s+"#, with: "\u{1}", options: .regularExpression).split(separator: "\u{1}").map(String.init)
        guard l.count > 1 else { return [] }
        let remix = title.range(of: #"(?i)\bremix\b|רמיקס"#, options: .regularExpression) != nil
        return l.map { p in var x = parts(p); if remix { x.kind.insert("remix") }; return x }
    }
    /// One letter more, less or different, in a name long enough for that to be a spelling ("אחד יחד ומיוחד", "אחד יחיד ומיוחד").
    private static func nearly(_ a: String, _ b: String) -> Bool { min(a.count, b.count) >= 8 && script(a) == script(b) && SameArtist.oneApart(a, b) }
    /// 0 = not the same song; higher = surer. Up to 2 it's put to you, never added by itself.
    static func score(_ s: Song, title: String, artists: [String], album: String, seconds: Int = 0) -> Int {
        let a = parts(s.title), b = parts(title)
        let apart = s.seconds.map { $0 > 0 && seconds > 0 ? abs($0 - seconds) : -1 } ?? -1      // -1: not known
        let exact = a.name == b.name && a.kind == b.kind
        // Spotify has it in English letters and YouTube in Hebrew ones (or the other way round): the singer and the exact length tell.
        let spelled = !exact && a.kind == b.kind && script(s.title) != script(title) && apart >= 0 && apart <= 1
        let close = !exact && a.kind == b.kind && apart >= 0 && apart <= 2 && nearly(a.name, b.name)
        let piece = !exact && pieces(title).contains { $0.name == a.name && $0.kind == a.kind } && apart <= 15
        guard exact || spelled || close || piece else { return 0 }
        let wants = [s.artist] + (s.others ?? []) + guests(s.title)
        let have = (artists + guests(title)).flatMap { [$0] + $0.components(separatedBy: " - ") }
        let same = wants.contains { w in let want = plain(w); return have.contains { h in
            let x = plain(h); guard !x.isEmpty, !want.isEmpty else { return false }
            return x == want || (x.count > 5 && want.count > 5 && (x.contains(want) || want.contains(x))) || (script(h) != script(w) && SameArtist.same(h, w) == true)      // "Moshe Klein", "משה קליין"
        } }
        // One of them in Hebrew letters, the other in English: the names can't be compared, so the album has to agree.
        let other = !same && !artists.isEmpty && artists.allSatisfy { script($0) != script(s.artist) } && !s.album.isEmpty && plain(s.album) == plain(album)
        // A remix filed under its label: the same remixer in the title and the same length.
        let mixer = !same && exact && a.kind.contains("remix") && apart >= 0 && apart <= 2 && plain(s.title) == plain(title) && plain(s.title).count >= a.name.count + 10
        guard same || other || mixer else { return 0 }
        if spelled || close || mixer { return same || mixer ? 2 : 0 }
        // The same recording has the same length. Far off is another version: only if there's nothing better.
        let n = 1 + (same ? 2 : 1) + (!s.album.isEmpty && plain(s.album) == plain(album) ? 1 : 0) + (apart < 0 ? 0 : apart <= 3 ? 4 : apart > 15 ? -10 : 0)
        return piece ? (same ? min(n, apart >= 0 && apart <= 3 ? 3 : 2) : 0) : n
    }
}
