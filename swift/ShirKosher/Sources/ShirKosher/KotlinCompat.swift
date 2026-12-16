import Foundation

// Helpers that reproduce Kotlin/JVM string and JSON semantics exactly, so the port behaves like the app.

enum KotlinString {
    /// Kotlin `String.lowercase()` (JVM: `toLowerCase(Locale.ROOT)`).
    /// Kotlin `lowercase()` (Java `toLowerCase(Locale.ROOT)`), including Java's final-sigma rule, which
    /// Foundation on Linux does not apply: a capital sigma ending a word becomes "ς".
    static func lowercase(_ s: String) -> String {
        let scalars = Array(s.unicodeScalars)
        guard scalars.contains("\u{03A3}") else { return s.lowercased() }
        func cased(_ c: Unicode.Scalar) -> Bool { c.properties.isCased }
        func ignorable(_ c: Unicode.Scalar) -> Bool { c.properties.isCaseIgnorable }
        var out = ""
        for (i, c) in scalars.enumerated() {
            guard c == "\u{03A3}" else { out += String(c).lowercased(); continue }
            var j = i - 1
            while j >= 0 && ignorable(scalars[j]) { j -= 1 }
            let before = j >= 0 && cased(scalars[j])
            var k = i + 1
            while k < scalars.count && ignorable(scalars[k]) { k += 1 }
            let after = k < scalars.count && cased(scalars[k])
            out += before && !after ? "\u{03C2}" : "\u{03C3}"
        }
        return out
    }

    /// Kotlin `Char.isLetterOrDigit()` on one UTF-16 unit: letters (L*) or decimal digits (Nd). Surrogates are neither.
    static func isLetterOrDigit(_ u: UInt16) -> Bool {
        guard let scalar = Unicode.Scalar(u) else { return false }
        return isLetter(scalar) || scalar.properties.generalCategory == .decimalNumber
    }

    static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: return true
        default: return false
        }
    }

    /// Kotlin `Char.isWhitespace()`: Java `Character.isWhitespace || Character.isSpaceChar`.
    static func isWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isWhitespace { return true }
        switch scalar.properties.generalCategory {
        case .spaceSeparator, .lineSeparator, .paragraphSeparator: return true
        default: return false
        }
    }

    /// Kotlin `String.trim()`.
    static func trim(_ s: String) -> String {
        let scalars = Array(s.unicodeScalars)
        var start = 0, end = scalars.count
        while start < end, isWhitespace(scalars[start]) { start += 1 }
        while end > start, isWhitespace(scalars[end - 1]) { end -= 1 }
        var out = String.UnicodeScalarView()
        out.append(contentsOf: scalars[start ..< end])
        return String(out)
    }

    /// Kotlin `String.length` (UTF-16 units).
    static func length(_ s: String) -> Int { s.utf16.count }

    /// Kotlin `String.split(vararg delimiters)` (literal, case-sensitive, keeps empty parts).
    static func split(_ s: String, _ delimiters: [String]) -> [String] {
        let u = Array(s.utf16)
        let ds = delimiters.map { Array($0.utf16) }
        var parts: [String] = []
        var current: [UInt16] = []
        var i = 0
        outer: while i < u.count {
            for d in ds where !d.isEmpty && i + d.count <= u.count && Array(u[i ..< i + d.count]) == d {
                parts.append(String(decoding: current, as: UTF16.self))
                current = []
                i += d.count
                continue outer
            }
            current.append(u[i])
            i += 1
        }
        parts.append(String(decoding: current, as: UTF16.self))
        return parts
    }

    /// Kotlin `substringBefore(delimiter)`.
    static func substringBefore(_ s: String, _ delimiter: String) -> String {
        guard let r = s.range(of: delimiter) else { return s }
        return String(s[s.startIndex ..< r.lowerBound])
    }
}

/// Mirrors the parts of kotlinx.serialization's JsonElement API the app uses: `.jsonObject`, `.jsonArray`,
/// `.jsonPrimitive` (each throws when the element is of another kind) and `contentOrNull`.
enum KJson {
    struct WrongType: Error {}

    static func parse(_ text: String) throws -> Any {
        try JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])
    }

    static func object(_ v: Any?) throws -> [String: Any]? {
        guard let v else { return nil }
        guard let o = v as? [String: Any] else { throw WrongType() }
        return o
    }

    static func array(_ v: Any?) throws -> [Any]? {
        guard let v else { return nil }
        guard let a = v as? [Any] else { throw WrongType() }
        return a
    }

    /// `.jsonPrimitive.contentOrNull`: strings and numbers/booleans give their text, JSON null gives nil.
    static func contentOrNull(_ v: Any?) throws -> String? {
        guard let v else { return nil }
        if v is NSNull { return nil }
        if let s = v as? String { return s }
        if v is [Any] || v is [String: Any] { throw WrongType() }
        if let n = v as? NSNumber { return n.stringValue }
        return "\(v)"
    }

    /// kotlinx `JsonObject/JsonArray.toString()` (compact; same string escaping).
    static func quote(_ s: String) -> String {
        var out = "\""
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{8}": out += "\\b"
            case "\u{C}": out += "\\f"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }

    static func stringArray(_ items: [String]) -> String { "[" + items.map(quote).joined(separator: ",") + "]" }
}
