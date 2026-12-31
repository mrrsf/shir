import Foundation

/// Whether two names are the same singer, also when one is in Hebrew and the other in English ("Akiva", "עקיבא").
/// Used for lyrics: "Where You Are" by Nissim Black once got the words of another singer's "Where You Are".
enum SameArtist {
    static func norm(_ s: String) -> String {
        s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .replacingOccurrences(of: #"[\x{0591}-\x{05C7}]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
    static func hebrew(_ s: String) -> Bool { s.unicodeScalars.contains { (0x05D0...0x05EA).contains($0.value) } }

    /// The consonants a name is said with, the same for both alphabets.
    static func sound(_ s: String, v: Character? = "b", w: Character? = "b", h: Character? = nil) -> String {
        var t = norm(s)
        for (a, b) in [("sch", "s"), ("sh", "s"), ("tz", "s"), ("ts", "s"), ("ch", "k"), ("kh", "k"), ("ck", "k"), ("ph", "p"), ("th", "t"), ("x", "ks")] { t = t.replacingOccurrences(of: a, with: b) }
        let map: [Character: Character] = [
            "b": "b", "p": "p", "f": "p", "k": "k", "c": "k", "q": "k", "g": "g", "j": "g", "d": "d", "t": "t",
            "z": "z", "s": "s", "l": "l", "m": "m", "n": "n", "r": "r",
            "ב": "b", "פ": "p", "ף": "p", "כ": "k", "ך": "k", "ח": "k", "ק": "k", "ג": "g", "ד": "d", "ט": "t", "ת": "t",
            "ז": "z", "ס": "s", "ש": "s", "צ": "s", "ץ": "s", "ל": "l", "מ": "m", "ם": "m", "נ": "n", "ן": "n", "ר": "r"]
        var out = ""
        for c in t { if let m = c == "v" ? v : c == "w" ? w : c == "h" ? h : map[c] { if out.last != m { out.append(m) } } }
        return out
    }

    /// nil: written in different alphabets and not recognisable either way.
    static func same(_ a: String, _ b: String) -> Bool? {
        let x = norm(a), y = norm(b)
        guard !x.isEmpty, !y.isEmpty else { return nil }
        if x == y { return true }
        let short = x.count < y.count ? x : y, long = x.count < y.count ? y : x
        // One word inside a longer name proves nothing: "TAI" isn't Chibana Tai. It could still be him (Akiva, Akiva Turgeman): unsure.
        if (" " + long + " ").contains(" " + short + " ") { return short.contains(" ") ? true : nil }
        let p = sound(a), q = sound(b), cross = hebrew(a) != hebrew(b)
        if p == q, p.count >= (cross ? 2 : 4) { return true }
        // English v and w can be ב or a silent-looking ו, and h can be ח or ה: try each.
        if cross {
            let (en, he) = hebrew(a) ? (b, p) : (a, q)
            for v in [Character("b"), nil] { for w in [Character("b"), nil] { for h in [Character("k"), nil] where he.count >= 2 && sound(en, v: v, w: w, h: h) == he { return true } } }
        }
        if min(p.count, q.count) >= 5, oneApart(p, q) { return true }
        return cross ? nil : false
    }
    /// Any of the song's singers against the one the lyrics are filed under ("Nissim Black feat. Eli Dachs").
    static func any(_ ours: [String], _ theirs: String) -> Bool? {
        let split = theirs.replacingOccurrences(of: #"(?i)\s*(?:,|&|/|\bfeat\.?|\bft\.?|\band\b|\bwith\b|\s[xX]\s)\s*"#, with: "\u{1}", options: .regularExpression)
            .split(separator: "\u{1}").map(String.init)
        var unsure = false
        for o in ours { for t in [theirs] + split { switch same(o, t) { case true?: return true; case nil: unsure = true; default: break } } }
        return unsure ? nil : false
    }

    /// At most one letter added, missing or different.
    static func oneApart(_ a: String, _ b: String) -> Bool {
        let s = Array(a), l = Array(b)
        if s.count > l.count { return oneApart(b, a) }
        guard l.count - s.count <= 1 else { return false }
        var i = 0
        while i < s.count, s[i] == l[i] { i += 1 }
        return s.count == l.count ? Array(s.dropFirst(i + 1)) == Array(l.dropFirst(i + 1)) : Array(s.dropFirst(i)) == Array(l.dropFirst(i + 1))
    }
}
