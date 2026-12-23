import Foundation

// Plain Foundation code: names, tags and the camera protocol. Tested on Linux (Tests in test/main.swift).

/// A file or folder name every player accepts (memory cards use FAT).
func safeName(_ s: String, max: Int = 70) -> String {
    let bad = CharacterSet(charactersIn: "\\/:*?\"<>|").union(.controlCharacters).union(.newlines)
        .union(CharacterSet(charactersIn: "\u{200e}\u{200f}\u{202a}\u{202b}\u{202c}\u{202d}\u{202e}\u{2066}\u{2067}\u{2068}\u{2069}"))
    var t = String(String.UnicodeScalarView(s.unicodeScalars.map { bad.contains($0) ? " " : $0 }))
    t = t.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    t = String(t.prefix(max))
    while t.utf8.count > 180 { t.removeLast() }
    while let l = t.last, l == "." || l == " " { t.removeLast() }
    while t.first == "." { t.removeFirst() }
    return t.isEmpty ? "Unknown" : t
}

struct SongTags { var title = "", artist = "", albumArtist = "", album = "", year = "", number = 0, cover: Data? = nil, artists: [String] = [], mixed = false, genres: [String] = [], kind = "", gain: Double? = nil }

/// ID3v2.3 with UTF-16 text: the version cheap players and old phones read, Hebrew included.
func id3(_ t: SongTags) -> Data {
    func be(_ n: Int) -> Data { Data([UInt8(n >> 24 & 255), UInt8(n >> 16 & 255), UInt8(n >> 8 & 255), UInt8(n & 255)]) }
    func frame(_ id: String, _ body: Data) -> Data { Data(id.utf8) + be(body.count) + Data([0, 0]) + body }
    func text(_ id: String, _ s: String) -> Data {
        guard !s.isEmpty else { return Data() }
        var b = Data([1, 0xFF, 0xFE]); for u in s.utf16 { b.append(UInt8(u & 255)); b.append(UInt8(u >> 8)) }
        return frame(id, b)
    }
    var f = text("TIT2", t.title) + text("TPE1", t.artist) + text("TPE2", t.albumArtist) + text("TALB", t.album) + text("TYER", String(t.year.prefix(4)))
    if t.number > 0 { f += frame("TRCK", Data([0]) + Data(String(t.number).utf8)) }
    if t.mixed { f += text("TCMP", "1") }      // different singers, one album
    func several(_ v: [String]) -> Data {      // UTF-16 values with an empty character between them
        var b = Data([1]); for (i, x) in v.enumerated() { if i > 0 { b += Data([0, 0]) }; b += Data([0xFF, 0xFE]); for u in x.utf16 { b.append(UInt8(u & 255)); b.append(UInt8(u >> 8)) } }; return b
    }
    if t.artists.count > 1 { f += frame("TXXX", several(["ARTISTS"] + t.artists)) }      // each singer on his own, so Auxio lists duets under both
    if !t.genres.isEmpty { f += frame("TCON", several(t.genres)) }
    if !t.kind.isEmpty { f += frame("TXXX", several(["RELEASETYPE"] + t.kind.split(separator: "+").map(String.init))) }
    if let g = t.gain { f += frame("TXXX", several(["REPLAYGAIN_TRACK_GAIN", String(format: "%.2f dB", locale: Locale(identifier: "en_US_POSIX"), g)])) }
    if let c = t.cover { f += frame("APIC", Data([0]) + Data("image/jpeg".utf8) + Data([0, 3, 0]) + c) }
    f += Data(count: 256)
    let n = f.count
    return Data("ID3".utf8) + Data([3, 0, 0, UInt8(n >> 21 & 127), UInt8(n >> 14 & 127), UInt8(n >> 7 & 127), UInt8(n & 127)]) + f
}

/// A playlist file as Auxio imports it: its name, then where each song is, seen from the playlist's own folder.
func m3u(_ name: String, _ paths: [[String]]) -> Data { Data(("#EXTM3U\n#PLAYLIST:\(name)\n" + paths.map { "../" + $0.joined(separator: "/") }.joined(separator: "\n") + "\n").utf8) }

/// The camera protocol (PTP) that Android phones speak over a cable.
enum PTP {
    enum Op: UInt16 { case storageIDs = 0x1004, storageInfo = 0x1005, handles = 0x1007, objectInfo = 0x1008, get = 0x1009, delete = 0x100B, sendInfo = 0x100C, send = 0x100D }
    static let ok: UInt16 = 0x2001, root: UInt32 = 0xFFFF_FFFF, folder: UInt16 = 0x3001, mp3: UInt16 = 0x3009

    static func command(_ op: Op, _ id: UInt32, _ p: [UInt32]) -> Data {
        var w = Writer(); w.u32(UInt32(12 + p.count * 4)); w.u16(1); w.u16(op.rawValue); w.u32(id); p.forEach { w.u32($0) }; return w.d
    }
    struct Reply { var code: UInt16; var params: [UInt32]; var data: Data }
    /// iOS hands back the answer and the data as two blobs; tell them apart by what's in them, not by order.
    static func reply(_ blobs: [Data]) -> Reply? {
        var r: Reply?, data = Data()
        for b in blobs where !b.isEmpty {
            var x = Reader(b)
            let len = x.u32(), type = x.u16(), code = x.u16()
            if r == nil, b.count >= 12, b.count <= 32, Int(len) == b.count, type == 3 {
                _ = x.u32(); var ps: [UInt32] = []; while x.left >= 4 { ps.append(x.u32()) }
                r = Reply(code: code, params: ps, data: Data())
            } else if b.count >= 12, Int(len) == b.count, type == 2 { data = Data(b.dropFirst(12)) } else { data = b }
        }
        r?.data = data; return r
    }
    static func info(storage: UInt32, parent: UInt32, name: String, format: UInt16, size: Int) -> Data {
        var w = Writer(); w.u32(storage); w.u16(format); w.u16(0); w.u32(UInt32(clamping: size)); w.u16(0)
        for _ in 0..<6 { w.u32(0) }
        w.u32(parent); w.u16(format == folder ? 1 : 0); w.u32(0); w.u32(0)
        w.str(name); w.str(""); w.str(""); w.str(""); return w.d
    }
    struct Object { var handle: UInt32, format: UInt16, size: Int, parent: UInt32, name: String, modified = ""; var isFolder: Bool { format == PTP.folder } }
    static func object(_ d: Data, _ h: UInt32) -> Object {
        var r = Reader(d); _ = r.u32(); let f = r.u16(); _ = r.u16(); let s = r.u32(); _ = r.u16(); for _ in 0..<6 { _ = r.u32() }
        let p = r.u32(); _ = r.u16(); _ = r.u32(); _ = r.u32(); let n = r.str(), made = r.str(), mod = r.str()
        return Object(handle: h, format: f, size: Int(s), parent: p, name: n, modified: mod.isEmpty ? made : mod)
    }
    struct Storage: Hashable { var id: UInt32, total: Int64, free: Int64, name: String, readOnly: Bool }
    static func storage(_ d: Data, _ id: UInt32) -> Storage {
        var r = Reader(d); _ = r.u16(); _ = r.u16(); let access = r.u16(); let t = r.u64(), f = r.u64(); _ = r.u32()
        return Storage(id: id, total: Int64(clamping: t), free: Int64(clamping: f), name: r.str(), readOnly: access != 0)
    }
    static func list(_ d: Data) -> [UInt32] { var r = Reader(d); let n = Int(r.u32()); return (0..<min(n, r.left / 4)).map { _ in r.u32() } }

    struct Writer { var d = Data()
        mutating func u16(_ v: UInt16) { d.append(UInt8(v & 255)); d.append(UInt8(v >> 8)) }
        mutating func u32(_ v: UInt32) { u16(UInt16(v & 0xFFFF)); u16(UInt16(v >> 16)) }
        mutating func str(_ s: String) { if s.isEmpty { d.append(0); return }; let u = Array(s.utf16.prefix(253)); d.append(UInt8(u.count + 1)); u.forEach { u16($0) }; u16(0) }
    }
    struct Reader { let b: [UInt8]; var o = 0; init(_ d: Data) { b = [UInt8](d) }
        var left: Int { b.count - o }
        mutating func u8() -> UInt8 { guard o < b.count else { return 0 }; o += 1; return b[o - 1] }
        mutating func u16() -> UInt16 { let a = u8(); return UInt16(a) | UInt16(u8()) << 8 }
        mutating func u32() -> UInt32 { let a = u16(); return UInt32(a) | UInt32(u16()) << 16 }
        mutating func u64() -> UInt64 { let a = u32(); return UInt64(a) | UInt64(u32()) << 32 }
        mutating func str() -> String { let n = Int(u8()); guard n > 0 else { return "" }; var u = (0..<n).map { _ in u16() }; while u.last == 0 { u.removeLast() }; return String(decoding: u, as: UTF16.self) }
    }
}
