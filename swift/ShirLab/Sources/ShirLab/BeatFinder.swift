import Foundation

/// What a song's sound says about it: its speed, its key, where its beats fall and where the music really starts and ends.
struct SongBeat: Codable, Sendable, Equatable {
    var bpm: Double                 // 60…180
    var key: Int                    // 0…11 = C…B
    var minor: Bool
    var first = 0.0                 // the first beat of the music, in seconds
    var last = 0.0                  // where the music dies down
    var lastBeat = 0.0              // a beat near the end, to line the next song up with
    var endBpm = 0.0                // the speed near the end (live players drift)
    var whole = true                // from the whole song (false: only a short sample, good for the labels)
    /// The DJ's wheel: neighbours on it sound right together.
    var camelot: String { let i = minor ? [5, 12, 7, 2, 9, 4, 11, 6, 1, 8, 3, 10][key] : [8, 3, 10, 5, 12, 7, 2, 9, 4, 11, 6, 1][key]; return "\(i)\(minor ? "A" : "B")" }
    var hour: Int { Int(camelot.dropLast())! }
}

enum BeatFinder {
    static let rate = 11025.0
    private static let hop = 128            // 11.6 ms
    /// `x`: the song in mono at 11,025 samples a second.
    static func find(_ x: [Float], whole: Bool = true) -> SongBeat? {
        guard x.count > Int(rate * 12) else { return nil }
        // Loudness every 0.25 s: where the music starts and dies down.
        let q = Int(rate / 4); var loud: [Float] = []
        for i in stride(from: 0, to: x.count - q, by: q) { var e: Float = 0; for j in i..<(i + q) { e += x[j] * x[j] }; loud.append((e / Float(q)).squareRoot()) }
        let typical = loud.sorted()[loud.count * 6 / 10]
        guard typical > 0 else { return nil }
        let a = loud.firstIndex { $0 > typical * 0.22 } ?? 0, b = loud.lastIndex { $0 > typical * 0.3 } ?? loud.count - 1
        let start = Double(a) / 4, end = min(Double(x.count) / rate, Double(b + 1) / 4)

        let on = onsets(x), perSec = rate / Double(hop)
        guard let bpm = tempo(on, perSec) else { return nil }
        let (k, minor) = key(x)
        // Beats near the start and near the end, each by themselves.
        let head = Array(on[min(on.count - 1, Int(start * perSec))..<min(on.count, Int((start + 24) * perSec))])
        let tailFrom = max(0, end - 32), tail = Array(on[min(on.count - 1, Int(tailFrom * perSec))..<min(on.count, Int(end * perSec))])
        let h = phase(head, bpm, perSec), t = phase(tail, bpm, perSec)
        let step = 60 / t.bpm; var lb = tailFrom + t.at; while lb + step < end { lb += step }
        return SongBeat(bpm: bpm, key: k, minor: minor, first: start + h.at, last: end, lastBeat: lb, endBpm: t.bpm, whole: whole)
    }

    /// How much new sound begins at each moment, lows and highs apart so a kick isn't drowned by strings.
    private static func onsets(_ x: [Float]) -> [Float] {
        let n = 512, fft = FFT(n), win = (0..<n).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(n))) }
        let count = max(0, (x.count - n) / hop)
        // About 12 bands on a musical scale.
        var edges: [Int] = [1, 3, 5, 7, 10, 14, 19, 26, 36, 50, 70, 98, 136, 190, 256]; edges = edges.filter { $0 <= n / 2 }
        var before = [Float](repeating: 0, count: edges.count), out = [Float](repeating: 0, count: count)
        var re = [Float](repeating: 0, count: n), im = re
        for f in 0..<count {
            for i in 0..<n { re[i] = x[f * hop + i] * win[i]; im[i] = 0 }
            fft.run(&re, &im)
            var sum: Float = 0
            for b in 0..<(edges.count - 1) {
                var e: Float = 0; for i in edges[b]..<edges[b + 1] { e += (re[i] * re[i] + im[i] * im[i]).squareRoot() }
                let l = log1p(e * 40); sum += max(0, l - before[b]) * (b < 3 ? 1.6 : 1); before[b] = l
            }
            out[f] = sum
        }
        // Against its own surroundings (about 0.4 s to either side), so quiet and loud parts count alike.
        let w = 35; var acc = [Float](repeating: 0, count: count + 1); for i in 0..<count { acc[i + 1] = acc[i] + out[i] }
        return (0..<count).map { i in let l = max(0, i - w), r = min(count, i + w); return max(0, out[i] - (acc[r] - acc[l]) / Float(r - l)) }
    }
    private static func tempo(_ on: [Float], _ perSec: Double) -> Double? {
        let maxLag = Int(perSec * 60 / 40) * 2 + 4; guard on.count > maxLag * 3 else { return nil }
        // How alike the song is to itself a little later, in pieces of 12 s so a break doesn't spoil it.
        var ac = [Double](repeating: 0, count: maxLag)
        let piece = Int(perSec * 12)
        for s in stride(from: 0, to: max(1, on.count - maxLag), by: piece) {
            let e = min(on.count - maxLag, s + piece); guard e - s > piece / 2 else { continue }
            var own: Float = 0; for i in s..<e { own += on[i] * on[i] }; guard own > 0 else { continue }
            for l in 20..<maxLag { var v: Float = 0; for i in s..<e { v += on[i] * on[i + l] }; ac[l] += Double(v / own) }
        }
        func at(_ l: Double) -> Double { let i = Int(l); guard i + 1 < maxLag else { return 0 }; let f = l - Double(i); return ac[i] * (1 - f) + ac[i + 1] * f }
        var best = 0.0, bpm = 0.0
        for t in stride(from: 60.0, through: 185, by: 0.25) {
            let l = perSec * 60 / t
            // The beat itself, two and four of them, and half of one.
            let v = at(l) + 0.7 * at(2 * l) + 0.5 * at(4 * l) + 0.35 * at(l / 2) + 0.25 * at(3 * l)
            let like = exp(-0.5 * pow(log2(t / 115) / 0.62, 2))     // the speeds people tap along to
            if v * like > best { best = v * like; bpm = t }
        }
        guard best > 0 else { return nil }
        func m(_ x: Double) -> Double { (-3...3).map { at(x + Double($0) / 2) }.max()! }
        let l0 = perSec * 60 / bpm, bar = m(4 * l0)
        if bar > 0 {
            // Three quick beats heard as two slow ones.
            if m(l0 * 2 / 3) > 0.6 * bar, m(l0 * 4 / 3) > 0.95 * bar, m(l0 / 2) < 0.3 * bar, m(l0 * 1.5) < 0.3 * bar, bpm * 1.5 < 190 { bpm *= 1.5 }
            // A slow song whose half beats are played too: every other "beat" is much weaker.
            else if bpm >= 125, m(l0) < 0.8 * m(2 * l0) { bpm /= 2 }
        }
        // Sharpen over the whole song: a comb of beats has to stay on them.
        var top = 0.0, fine = bpm
        for t in stride(from: bpm - 1.5, through: bpm + 1.5, by: 0.05) {
            let l = perSec * 60 / t; var v = 0.0; for k in [1.0, 2, 3, 4, 6, 8] { v += at(k * l) }
            if v > top { top = v; fine = t }
        }
        return (fine * 10).rounded() / 10
    }
    /// The speed within 2% that fits this part best, and the time of its first beat.
    private static func phase(_ on: [Float], _ bpm: Double, _ perSec: Double) -> (at: Double, bpm: Double) {
        guard on.count > 40 else { return (0, bpm) }
        var best = -1.0, r = (at: 0.0, bpm: bpm)
        for t in stride(from: bpm * 0.985, through: bpm * 1.015, by: bpm * 0.0025) {
            let l = perSec * 60 / t
            for p in stride(from: 0.0, to: l, by: 1) {
                var v = 0.0, c = 0.0, i = p
                while i + 1 < Double(on.count) { let k = Int(i); v += Double(max(on[k], on[k + 1])); c += 1; i += l }
                if c > 0, v / c > best { best = v / c; r = (p / perSec, t) }
            }
        }
        return (r.at + 256 / rate, r.bpm)       // the middle of the first window
    }
    private static func key(_ x: [Float]) -> (Int, Bool) {
        let n = 4096, fft = FFT(n), win = (0..<n).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(n))) }
        var chroma = [Double](repeating: 0, count: 12)
        let bins: [(Int, Int)] = (1..<n / 2).compactMap { i in let f = Double(i) * rate / Double(n); guard f > 65, f < 2100 else { return nil }
            let m = 69 + 12 * log2(f / 440); let r = m.rounded(); return abs(m - r) < 0.35 ? (i, ((Int(r) % 12) + 12) % 12) : nil }
        var re = [Float](repeating: 0, count: n), im = re
        for s in stride(from: 0, to: x.count - n, by: n) {
            for i in 0..<n { re[i] = x[s + i] * win[i]; im[i] = 0 }
            fft.run(&re, &im)
            var c = [Double](repeating: 0, count: 12)
            // Only peaks: the notes, not the noise between them.
            func mag(_ i: Int) -> Float { re[i] * re[i] + im[i] * im[i] }
            for (i, p) in bins where mag(i) > mag(i - 1) && mag(i) >= mag(i + 1) { c[p] += Double(mag(i).squareRoot()) }
            let t = c.reduce(0, +); if t > 0 { for p in 0..<12 { chroma[p] += c[p] / t } }
        }
        let major = [5.0, 2.0, 3.5, 2.0, 4.5, 4.0, 2.0, 4.5, 2.0, 3.5, 1.5, 4.0], minor = [5.0, 2.0, 3.5, 4.5, 2.0, 4.0, 2.0, 4.5, 3.5, 2.0, 3.6, 2.6]
        func fit(_ p: [Double], _ k: Int) -> Double {
            let ma = p.reduce(0, +) / 12, mb = chroma.reduce(0, +) / 12; var s = 0.0, u = 0.0, v = 0.0
            for i in 0..<12 { let a = p[i] - ma, b = chroma[(i + k) % 12] - mb; s += a * b; u += a * a; v += b * b }
            return u * v > 0 ? s / (u * v).squareRoot() : 0
        }
        var best = -2.0, r = (0, false)
        for k in 0..<12 { for (p, m) in [(major, false), (minor, true)] { let f = fit(p, k); if f > best { best = f; r = (k, m) } } }
        return r
    }

    /// A plain radix-2 FFT, prepared once.
    private final class FFT {
        let n: Int; private var rev: [Int], cosT: [Float], sinT: [Float]
        init(_ n: Int) {
            self.n = n; let bits = Int(log2(Double(n)).rounded())
            rev = (0..<n).map { i in var r = 0, v = i; for _ in 0..<bits { r = r << 1 | v & 1; v >>= 1 }; return r }
            cosT = (0..<n / 2).map { Float(cos(2 * Double.pi * Double($0) / Double(n))) }; sinT = (0..<n / 2).map { Float(-sin(2 * Double.pi * Double($0) / Double(n))) }
        }
        func run(_ re: inout [Float], _ im: inout [Float]) {
            re.withUnsafeMutableBufferPointer { re in im.withUnsafeMutableBufferPointer { im in rev.withUnsafeBufferPointer { rev in cosT.withUnsafeBufferPointer { ct in sinT.withUnsafeBufferPointer { st in
                for i in 0..<n where rev[i] > i { re.swapAt(i, rev[i]); im.swapAt(i, rev[i]) }
                var size = 2
                while size <= n {
                    let half = size / 2, step = n / size
                    var s = 0
                    while s < n {
                        for k in 0..<half {
                            let c = ct[k * step], d = st[k * step], j = s + k + half, i = s + k
                            let tr = re[j] * c - im[j] * d, ti = re[j] * d + im[j] * c
                            re[j] = re[i] - tr; im[j] = im[i] - ti; re[i] += tr; im[i] += ti
                        }
                        s += size
                    }
                    size *= 2
                }
            } } } } }
        }
    }

    // MARK: Putting songs in order
    /// How far apart two songs are for a DJ: 0 = the same key and speed.
    static func apart(_ a: SongBeat, _ b: SongBeat) -> Double {
        let d = abs(a.hour - b.hour), ring = Double(min(d, 12 - d))
        let keys = a.minor == b.minor ? ring : ring == 0 ? 0.6 : ring + 1
        return keys + tempoGap(a.bpm, b.bpm) * 22
    }
    /// 0 = the same speed (half or double counts as the same, a little worse).
    static func tempoGap(_ a: Double, _ b: Double) -> Double { [1.0, 2, 0.5].map { abs(log2(a * $0 / b)) + ($0 == 1 ? 0 : 0.05) }.min()! }
    /// The order that makes every change from one song to the next as smooth as possible. The first song stays first.
    static func order(_ s: [SongBeat?]) -> [Int] {
        let known = s.indices.filter { s[$0] != nil }, rest = s.indices.filter { s[$0] == nil }
        guard known.count > 2 else { return Array(s.indices) }
        func d(_ i: Int, _ j: Int) -> Double { apart(s[i]!, s[j]!) }
        var path = [known[0]], left = Array(known.dropFirst())
        while !left.isEmpty { let k = left.indices.min { d(path.last!, left[$0]) < d(path.last!, left[$1]) }!; path.append(left.remove(at: k)) }
        // Turn stretches round while that helps.
        var better = true, rounds = 0
        while better, rounds < 12 {
            better = false; rounds += 1
            for i in 1..<path.count - 1 { for j in (i + 1)..<path.count {
                let now = d(path[i - 1], path[i]) + (j + 1 < path.count ? d(path[j], path[j + 1]) : 0)
                let new = d(path[i - 1], path[j]) + (j + 1 < path.count ? d(path[i], path[j + 1]) : 0)
                if new < now - 0.001 { path[i...j].reverse(); better = true }
            } }
        }
        return path + rest
    }
}
