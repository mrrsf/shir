import Foundation

/// The picture of a song's sound: how loud its lows, middle and highs are, 100 times a second.
struct MixWave: Sendable {
    static let perSec = 100.0
    var low: [Float], mid: [Float], high: [Float]
    /// `x`: the song in mono at BeatFinder.rate.
    init(_ x: [Float]) {
        let rate = BeatFinder.rate, step = rate / Self.perSec, n = Int(Double(x.count) / step)
        low = .init(repeating: 0, count: n); mid = low; high = low
        let a = Float(1 - exp(-2 * Double.pi * 190 / rate)), b = Float(1 - exp(-2 * Double.pi * 3200 / rate))
        var l1: Float = 0, l2: Float = 0, m1: Float = 0, m2: Float = 0
        for k in 0..<n {
            var l: Float = 0, m: Float = 0, h: Float = 0
            for i in Int(Double(k) * step)..<min(x.count, Int(Double(k + 1) * step)) {
                let v = x[i]; l1 += (v - l1) * a; l2 += (l1 - l2) * a; m1 += (v - m1) * b; m2 += (m1 - m2) * b
                l = max(l, abs(l2)); m = max(m, abs(m2 - l2)); h = max(h, abs(v - m2))
            }
            low[k] = l; mid[k] = m; high[k] = h
        }
        func top(_ v: [Float]) -> Float { let s = v.sorted(); return s.isEmpty ? 1 : max(0.0001, s[min(s.count - 1, s.count * 995 / 1000)]) }
        let whole = max(top(low), top(mid))
        for k in 0..<n { low[k] = min(1, low[k] / whole); mid[k] = min(1, mid[k] / whole); high[k] = min(0.6, high[k] / whole * 0.8) }
    }
    private func loud(_ i: Int) -> Float { max(low[i], mid[i]) }
    /// Where the song has really died away: its own fade-out belongs to the change. Looked for up to `most` seconds after `from`.
    func gone(after from: Double, most: Double) -> Double {
        let a = max(0, Int(from * Self.perSec)), b = min(low.count, a + Int(most * Self.perSec)); guard a < b else { return from }
        for i in a..<b where i % 5 == 0 { if (i..<min(b, i + 25)).allSatisfy({ loud($0) < 0.07 }) { return Double(i) / Self.perSec } }
        return Double(b) / Self.perSec
    }
    /// How many beats after `at` the song properly comes in, when it starts out quieter: 4, 8 or 16; nil if it's there from the start.
    func entry(at: Double, step: Double) -> Int? {
        func power(_ from: Double, _ to: Double) -> Float { let a = max(0, Int(from * Self.perSec)), b = min(low.count, Int(to * Self.perSec)); guard a < b else { return 0 }; var s: Float = 0; for i in a..<b { s += low[i] * low[i] + mid[i] * mid[i] }; return s / Float(b - a) }
        return [8, 16, 4].compactMap { n -> (Int, Float)? in
            let t = at + Double(n) * step, before = power(at, t - step / 2), after = power(t, t + 8 * step)
            return before > 0 && after > before * 2 ? (n, after / before) : nil
        }.max { $0.1 < $1.1 }?.0
    }
    /// Its first `secs` seconds are much quieter than the song usually is.
    func quietStart(at: Double, secs: Double) -> Bool {
        func power(_ a: Int, _ b: Int) -> Float { guard a < b else { return 0 }; var s: Float = 0; for i in a..<b { s += low[i] * low[i] + mid[i] * mid[i] }; return s / Float(b - a) }
        let a = max(0, Int(at * Self.perSec)), b = min(low.count, a + Int(secs * Self.perSec)); return b > a && power(a, b) < 0.4 * power(0, low.count)
    }
    /// Which of four beats starting at `at` is the one of the bar: the one where the bass comes in hardest.
    func one(at: Double, step: Double, beats: Int) -> Int {
        var sum = [Float](repeating: 0, count: 4)
        for k in 0..<beats {
            let i = Int((at + Double(k) * step) * Self.perSec); guard i > 6, i + 6 < low.count else { continue }
            let before = low[(i - 6)...(i - 2)].min() ?? 0, now = low[(i - 1)...(i + 6)].max() ?? 0
            sum[k % 4] += max(0, now - before) + 0.4 * now
        }
        return sum.indices.max { sum[$0] < sum[$1] } ?? 0
    }
}

extension MixTimes {
    /// How B's speed relates to A's: half and double time go together too.
    static func ratio(_ a: SongBeat, _ b: SongBeat) -> (r: Double, off: Double) {
        let out = a.endBpm > 0 ? a.endBpm : a.bpm
        let r = [1.0, 2, 0.5].min { abs(log2(out / (b.bpm * $0))) < abs(log2(out / (b.bpm * $1))) }!
        return (r, abs(out / (b.bpm * r) - 1))
    }
    /// Where the two meet: the change ends as the first song's music does, and bar falls on bar. Your own spots win.
    static func place(_ a: SongBeat, _ b: SongBeat, _ wa: MixWave?, _ wb: MixWave?, _ k: MixLook) -> MixTimes? {
        guard a.whole, b.whole, !k.off else { return nil }
        let stepA = 60 / (a.endBpm > 0 ? a.endBpm : a.bpm), (r, off) = ratio(a, b), stepB = 60 / (b.bpm * r), beats = Double(k.bars * 4)
        let inAt = k.inAt ?? max(0, b.first)
        // The first song's own ending, fade and all, is under the change: it's over just as the song has died away.
        let over = min(wa?.gone(after: a.last - 0.5, most: beats * stepA * 0.6) ?? a.last, a.last + beats * stepA * 0.6)
        var outAt = k.outAt ?? a.lastBeat + ((over - a.lastBeat) / stepA).rounded(.up) * stepA - beats * stepA
        if k.outAt == nil, let wa, let wb {
            // Which beat of its bar each song is on where they meet.
            let own = 60 / b.bpm, kb = wb.one(at: b.first, step: own, beats: 32), place = Int((Double((4 - kb) % 4) * r).rounded()) % 4
            let from = a.lastBeat - 48 * stepA
            if from > 0 {
                let ka = wa.one(at: from, step: stepA, beats: 44), n = Int(((outAt - from) / stepA).rounded())
                outAt -= Double((((n - ka - place) % 4) + 4) % 4) * stepA
            }
        }
        guard outAt > 5, beats * stepA < 60 else { return nil }
        return MixTimes(outAt: outAt, inAt: inAt, beats: beats, stepA: stepA, stepB: stepB, matched: k.match && off <= MixSound.furthest)
    }
}
extension MixLook {
    /// What suits these two, by their speed and key, how the first one ends and how the second one starts.
    static func auto(_ a: SongBeat, _ b: SongBeat, _ wa: MixWave?, _ wb: MixWave?) -> MixLook {
        let (r, off) = MixTimes.ratio(a, b), d = abs(a.hour - b.hour), ring = min(d, 12 - d), step = 60 / (a.endBpm > 0 ? a.endBpm : a.bpm)
        // It stops dead rather than dying away: something has to ring on after it.
        let dead = (wa?.gone(after: a.last - 0.5, most: 6) ?? a.last) - a.last < 0.6
        let entry = wb?.entry(at: b.first, step: 60 / (b.bpm * r)), soft = entry != nil || wb?.quietStart(at: b.first, secs: 16 * step) == true
        var k: MixLook
        if off > MixSound.furthest || !(ring <= 1 || (ring == 2 && a.minor == b.minor)) {
            // Speeds or keys that don't go together: one dissolves into the other, and isn't there for long.
            k = MixLook(.dissolve, bars: off > MixSound.furthest ? 2 : 4)
        } else if soft {
            // A quiet beginning goes under the first song's end: that one thins out while the next opens up, and the bass changes
            // over last, just as the new song properly comes in.
            k = MixLook(.rise, bars: 4); k.effect = dead ? .reverbOut : .reverbCut
            if let n = entry { k.bars = max(2, n / 4) }
        } else {
            // It's there from its first beat: an even crossfade, opening up from its lows, the bass changing over halfway.
            k = MixLook(.fade, bars: 4); k.filter = .lowIn; if dead { k.effect = .reverbOut }
        }
        while k.bars > 2, Double(k.bars * 4) * step > 12 { k.bars /= 2 }
        k.preset = MixPreset.allCases.first { p in p != MixPreset.none && p.recipe == (k.volume, k.eq, k.filter, k.effect, k.loop) }
        return k
    }
}
