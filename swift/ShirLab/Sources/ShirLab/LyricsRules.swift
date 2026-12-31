import Foundation

/// Which words may be shown with a song. (Also used by the Watch.)
enum LyricsRules {
    /// Safety net for a kosher app (the same list as entry.js): lyrics with crude words are never shown.
    private static let crude = try! NSRegularExpression(pattern: #"\b(?:mother)?f(?:[u\*@#]+ck|[\*@#]+k)\w*|\bsh[i1!\*@#]+t(?:s|ty|ting|head|show)?\b|\bb[i1!\*@#]+tch\w*|\bn[i1!\*@#]+gg(?:a|as|az|er|ers)\b|\p{L}\*+\p{L}|\b(?:pussy|dicks?|cocks?|thots?|hoes?|whores?|sluts?|assholes?|bastards?|goddamn|sexy|sex|porn\w*|boobs?|booty|twerk\w*|weed|cocaine|xanax|glocks?|te quiero|mamacita|prostitut\w*|strippers?|orgasm\w*|lingerie|panties|nipples?)\b|(?<!\p{L})(?:סקס|סקסי|סקסית|שרמוטה|זונה|בן זונה|כוסית|כוס אמק)(?!\p{L})"#, options: .caseInsensitive)
    static func clean(_ s: String) -> Bool { crude.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) == nil }

    private static func bare(_ s: String) -> String {
        SameArtist.norm(s.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression).replacingOccurrences(of: #"\s+-\s.*$"#, with: "", options: .regularExpression))
    }
    /// Clearly the same song: the same title (what's in brackets may differ), one of its singers, and about the same length.
    static func same(_ title: String, _ artist: String, _ seconds: Double, as t: (title: String, artists: [String], seconds: Double)) -> Bool {
        let a = bare(title), b = bare(t.title), off = seconds > 0 && t.seconds > 0 ? abs(seconds - t.seconds) : nil
        guard !a.isEmpty, a == b, clean(title + " " + artist) else { return false }
        switch SameArtist.any(t.artists, artist) {
        case true?: return (off ?? 0) <= 6
        case false?: return false
        case nil: return off.map { $0 <= 1.5 } ?? false
        }
    }
}
