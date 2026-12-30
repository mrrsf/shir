import Foundation

// The sound of one song going into the next: volume, EQ, filter, effects and looping, worked out before it's played.
// Nothing here needs an iPhone, so it can be tried out on any computer.

enum MixVolume: String, Codable, CaseIterable {
    case smooth, overlap, fadeInFadeOut, cutInFadeOut, fadeInCutOut, centerCut, crossfade, fadeInFastOut
    var label: String { switch self { case .smooth: "Smooth crossfade"; case .overlap: "Overlap"; case .fadeInFadeOut: "Fade in fade out"; case .cutInFadeOut: "Cut in fade out"; case .fadeInCutOut: "Fade in cut out"; case .centerCut: "Center cut"; case .crossfade: "Crossfade"; case .fadeInFastOut: "Fade in fast out" } }
}
enum MixEQ: String, Codable, CaseIterable {
    case none, centerSwap, endSwap, startSwap, threeBand, quickBassCut, longBassCut, startFadeOut, bassFadeOut
    var label: String { switch self { case .none: "None"; case .centerSwap: "Center bass swap"; case .endSwap: "End bass swap"; case .startSwap: "Start bass swap"; case .threeBand: "3-band fade"; case .quickBassCut: "Quick bass cut"; case .longBassCut: "Long bass cut"; case .startFadeOut: "Start fade out"; case .bassFadeOut: "Bass fade out" } }
}
enum MixFilter: String, Codable, CaseIterable {
    case none, lowOut, lowIn, lowInLowOut, lowInHighOut, highOut, highIn, highInHighOut, highInLowOut, highHalfOut, noiseOut
    var label: String { switch self { case .none: "None"; case .lowOut: "Low-pass out"; case .lowIn: "Low-pass in"; case .lowInLowOut: "Low-pass in, low-pass out"; case .lowInHighOut: "Low-pass in, high-pass out"; case .highOut: "High-pass out"; case .highIn: "High-pass in"; case .highInHighOut: "High-pass in, high-pass out"; case .highInLowOut: "High-pass in, low-pass out"; case .highHalfOut: "High-pass half out"; case .noiseOut: "Noise out end" } }
    var out: (low: Bool, amount: Double)? { switch self { case .lowOut, .lowInLowOut, .highInLowOut: (true, 1); case .highOut, .lowInHighOut, .highInHighOut: (false, 1); case .highHalfOut: (false, 0.5); default: nil } }
    var into: Bool? { switch self { case .lowIn, .lowInLowOut, .lowInHighOut: true; case .highIn, .highInHighOut, .highInLowOut: false; default: nil } }
}
enum MixEffect: String, Codable, CaseIterable {
    case none, reverbCenter, reverbCut, reverbOut, delayHalfCut, delayThreeCut, echoHalfCut, echoHalfOut, echoThreeCut, echoThreeOut, echoOneCut, echoOneOut
    var label: String { switch self { case .none: "None"; case .reverbCenter: "Reverb out center"; case .reverbCut: "Reverb cut end"; case .reverbOut: "Reverb out end"; case .delayHalfCut: "Delay ½ cut end"; case .delayThreeCut: "Delay ¾ cut end"; case .echoHalfCut: "Echo ½ cut end"; case .echoHalfOut: "Echo ½ out end"; case .echoThreeCut: "Echo ¾ cut end"; case .echoThreeOut: "Echo ¾ out end"; case .echoOneCut: "Echo 1 cut end"; case .echoOneOut: "Echo 1 out end" } }
    var reverb: Bool { self == .reverbCenter || self == .reverbCut || self == .reverbOut }
    /// Beats between repeats, and how much comes back each time (a delay repeats once).
    var echo: (beats: Double, back: Float)? { switch self { case .delayHalfCut: (0.5, 0); case .delayThreeCut: (0.75, 0); case .echoHalfCut, .echoHalfOut: (0.5, 0.62); case .echoThreeCut, .echoThreeOut: (0.75, 0.6); case .echoOneCut, .echoOneOut: (1, 0.55); default: nil } }
    /// Goes on ringing after the change.
    var rings: Bool { switch self { case .reverbCenter, .reverbOut, .echoHalfOut, .echoThreeOut, .echoOneOut: true; default: false } }
}
enum MixLoop: String, Codable, CaseIterable {
    case none, one, two, four, eight, sixteen, halving
    var label: String { switch self { case .none: "None"; case .one: "1 beat loop"; case .two: "2 beat loop"; case .four: "4 beat loop"; case .eight: "8 beat loop"; case .sixteen: "16 beat loop"; case .halving: "Loop halving" } }
    /// Where in the song (in beats from the start of the change) it is after `b` of `n` beats.
    func at(_ b: Double, of n: Double) -> Double {
        func turn(_ l: Double) -> Double { b < 0 ? b : b.truncatingRemainder(dividingBy: l) }
        switch self {
        case .none: return b
        case .one: return turn(1); case .two: return turn(2); case .four: return turn(4); case .eight: return turn(8); case .sixteen: return turn(16)
        case .halving:
            guard b > 0 else { return b }
            let x = min(b / n, 0.99999); return turn(x < 0.5 ? n / 4 : x < 0.75 ? n / 8 : x < 0.875 ? n / 16 : n / 32)
        }
    }
}
enum MixPreset: String, Codable, CaseIterable {
    case fade, rise, blend, wave, melt, slam, dissolve, surge, afterglow, none
    var label: String { self == .none ? "No transition" : rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    var icon: String { switch self { case .fade: "chart.line.downtrend.xyaxis"; case .rise: "arrow.up.right"; case .blend: "circle.lefthalf.filled"; case .wave: "water.waves"; case .melt: "drop.fill"; case .slam: "bolt.fill"; case .dissolve: "sparkle"; case .surge: "chart.bar.fill"; case .afterglow: "sun.horizon.fill"; case .none: "minus" } }
    var recipe: (MixVolume, MixEQ, MixFilter, MixEffect, MixLoop) {
        switch self {
        case .fade: (.smooth, .centerSwap, .none, .none, .none)
        case .rise: (.overlap, .endSwap, .lowInHighOut, .none, .none)
        case .blend: (.overlap, .threeBand, .none, .none, .none)
        case .wave: (.fadeInFadeOut, .centerSwap, .lowIn, .none, .none)
        case .melt: (.fadeInFadeOut, .centerSwap, .highIn, .none, .none)
        case .slam: (.centerCut, .none, .none, .none, .none)
        case .dissolve: (.smooth, .bassFadeOut, .none, .reverbOut, .none)
        case .surge: (.fadeInCutOut, .quickBassCut, .highOut, .none, .halving)
        case .afterglow: (.centerCut, .none, .none, .echoThreeOut, .none)
        case .none: (.overlap, .none, .none, .none, .none)
        }
    }
}

/// Everything chosen for one change.
struct MixLook: Codable, Equatable {
    var preset: MixPreset?          // nil: your own
    var bars = 4
    var volume = MixVolume.overlap, eq = MixEQ.none, filter = MixFilter.none, effect = MixEffect.none, loop = MixLoop.none
    var match = true                // beatmatching
    var outAt: Double?, inAt: Double?       // nil: where Shir puts them
    var off: Bool { preset == MixPreset.none }

    init(_ p: MixPreset, bars: Int = 4) { self.bars = bars; use(p) }
    mutating func use(_ p: MixPreset) { preset = p; (volume, eq, filter, effect, loop) = p.recipe }
    var text: String { (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "" }
    init?(text: String) {
        // Chosen in an older Shir.
        switch text { case "blend": self.init(.blend); return; case "fade": self.init(.fade); return; case "cut": self.init(.slam, bars: 2); return; case "none": self.init(.none); return; default: break }
        guard let v = try? JSONDecoder().decode(MixLook.self, from: Data(text.utf8)), [1, 2, 4, 8].contains(v.bars) else { return nil }
        self = v
    }
}

/// The lines on the page and the sound both come from here. x: 0…1 across the change.
enum MixCurve {
    static func ease(_ x: Double) -> Double { let x = min(1, max(0, x)); return x * x * (3 - 2 * x) }
    private static func swap(_ x: Double, at: Double) -> Double { ease((x - at) / 0.03 + 0.5) }
    static func volume(_ v: MixVolume, _ x: Double) -> (a: Double, b: Double) {
        let up = { (t: Double) in sin(min(1, max(0, t)) * .pi / 2) }, down = { (t: Double) in cos(min(1, max(0, t)) * .pi / 2) }
        switch v {
        case .smooth: let s = ease(x); return (down(s), up(s))
        // Both together, but the one that's leaving still leaves gently: it never just stops.
        case .overlap: return (down((x - 0.72) / 0.28), up(x / 0.05))
        case .fadeInFadeOut: return (down((x - 0.5) * 2), up(x * 2))
        case .cutInFadeOut: return (down(x), 1)
        case .fadeInCutOut: return (down((x - 0.96) / 0.04), up(x))
        case .centerCut: return x < 0.5 ? (1, 0) : (0, 1)
        case .crossfade: return (1 - x, x)
        case .fadeInFastOut: return (down((x - 0.75) * 4), up(x))
        }
    }
    struct Bands: Equatable { var low = 1.0, mid = 1.0, high = 1.0 }
    static func eq(_ e: MixEQ, _ x: Double) -> (a: Bands, b: Bands) {
        func bass(_ a: Double, _ b: Double) -> (a: Bands, b: Bands) { (Bands(low: a), Bands(low: b)) }
        switch e {
        case .none: return (Bands(), Bands())
        case .centerSwap: let s = swap(x, at: 0.485); return bass(1 - s, s)
        case .endSwap: let s = swap(x, at: 0.9); return bass(1 - s, s)
        case .startSwap: let s = swap(x, at: 0.06); return bass(1 - s, s)
        case .threeBand:
            let s = swap(x, at: 0.485), h = ease(x * 2), m = ease(x), least = 0.4
            return (Bands(low: 1 - s, mid: 1 - m * (1 - least), high: 1 - h * (1 - least)), Bands(low: s, mid: least + m * (1 - least), high: least + h * (1 - least)))
        case .quickBassCut: return bass(1 - swap(x, at: 0.75), swap(x, at: 0.985))
        case .longBassCut: return bass(1 - swap(x, at: 0.06), swap(x, at: 0.94))
        case .startFadeOut: let s = swap(x, at: 0.06), f = 1 - ease(x); return (Bands(low: 1 - s, mid: f, high: f), Bands(low: s))
        case .bassFadeOut: let s = ease(x); return bass(1 - s, s)
        }
    }
    /// The same, as loudness: middle and highs cross over evenly, so nothing dips, and the leaving song is as good as gone at the end.
    static func gains(_ e: MixEQ, _ x: Double) -> (a: Bands, b: Bands) {
        var g = eq(e, x)
        guard e == .threeBand else { return g }
        let h = ease(x * 2) * .pi / 2, m = ease(x) * .pi / 2
        g.a.mid = max(0.03, cos(m)); g.a.high = max(0.03, cos(h)); g.b.mid = max(0.06, sin(m)); g.b.high = max(0.06, sin(h))
        return g
    }
    /// How far closed each filter is: 0 open, 1 shut.
    static func filter(_ f: MixFilter, _ x: Double) -> (a: Double, b: Double) { ((f.out?.amount ?? 0) * ease(x), f.into == nil ? 0 : 1 - ease(x)) }
    static func noise(_ x: Double) -> Double { pow(min(1, max(0, x)), 2.2) }
    /// How much of the effect there is, and whether the song itself still goes into it.
    static func effect(_ e: MixEffect, _ x: Double) -> (wet: Double, dry: Double) {
        guard e != .none else { return (0, 1) }
        if e == .reverbCenter { return (ease(x * 2), x < 0.5 ? 1 : 0) }
        return (ease((x - 0.15) / 0.75), 1)
    }
}

/// Where the two songs meet, and at what speeds.
struct MixTimes: Equatable {
    var outAt: Double, inAt: Double     // seconds in each song
    var beats: Double                   // length, in beats of the song that's ending
    var stepA: Double, stepB: Double    // seconds per beat (B's counted in A's beats: half and double time go together)
    var matched: Bool
    /// The speed glides from one song's to the other's, so both ends join on at exactly their own speed.
    private func share(_ x: Double) -> Double { MixCurve.ease(x) }
    /// Seconds from the start of the change after `b` beats.
    func seconds(_ b: Double) -> Double {
        guard matched, b > 0 else { return b * stepA }
        let n = 256; var t = 0.0
        for i in 0..<n { let u = (Double(i) + 0.5) / Double(n) * b / beats; t += 1 / (1 / stepA + (1 / stepB - 1 / stepA) * share(u)) }
        return t * b / Double(n)
    }
    var length: Double { seconds(beats) }
    /// Beats after each stretch of `dt` seconds, over the whole change.
    func table(_ dt: Double, _ count: Int) -> [Double] {
        var out = [0.0]; out.reserveCapacity(count + 1); var b = 0.0
        for _ in 0..<count { b += dt * (matched ? 1 / stepA + (1 / stepB - 1 / stepA) * share(b / beats) : 1 / stepA); out.append(b) }
        return out
    }
    func inB(_ b: Double) -> Double { inAt + b * (matched ? stepB : stepA) }
    var outEnd: Double { outAt + beats * stepA }
    var inEnd: Double { inB(beats) }
}

/// Stereo sound at `rate`; `from` = the second in the song it starts at.
struct MixPCM: Sendable { var l: [Float], r: [Float]; var from: Double }

enum MixSound {
    static let rate = 44100.0
    /// Stops being pulled together past this: it would sound wrong.
    static let furthest = 0.10

    static func ring(_ e: MixEffect) -> Double { e.rings ? 4 : 0 }

    /// `lead` seconds of the first song as it is, the change, what still rings, then `tail` seconds of the second as it is.
    static func make(_ a: MixPCM, _ b: MixPCM, _ t: MixTimes, _ k: MixLook, lead: Double, tail: Double) -> MixPCM {
        let len = t.length, ringing = ring(k.effect)
        let L = Int(lead * rate), D = Int(len * rate), total = L + D + Int((ringing + tail) * rate)
        let hop = 512, table = t.table(Double(hop) / rate, D / hop + 2)
        func beat(_ i: Int) -> Double { if i <= 0 { return Double(i) / rate / t.stepA }; let j = min(table.count - 2, i / hop); return table[j] + (table[j + 1] - table[j]) * Double(i - j * hop) / Double(hop) }

        // Each song along the time of the change.
        var A = follow(a, count: L + D, exact: .max) { i in let y = beat(i - L); return t.outAt + (i < L ? Double(i - L) / rate : k.loop.at(y, of: t.beats) * t.stepA) }
        var B = follow(b, count: total - L, exact: D) { i in
            if i >= D { return t.inEnd + (Double(i) - len * rate) / rate }
            return t.matched ? t.inB(beat(i)) : t.inAt + Double(i) / rate }
        let rawA = level([A]), rawB = level([B])          // how loud each is by itself, before anything's done to it
        // EQ, filter and volume.
        shape(&A, from: L, D, bands: { MixCurve.gains(k.eq, $0).a }, on: k.eq != .none)
        shape(&B, from: 0, D, bands: { MixCurve.gains(k.eq, $0).b }, on: k.eq != .none)
        if let o = k.filter.out { sweep(&A, from: L, D, low: o.low) { MixCurve.filter(k.filter, $0).a } }
        if let i = k.filter.into { sweep(&B, from: 0, D, low: i) { MixCurve.filter(k.filter, $0).b } }
        gain(&A, from: L, D) { MixCurve.volume(k.volume, $0).a }
        gain(&B, from: 0, D) { MixCurve.volume(k.volume, $0).b }
        edges(&A, start: false, end: true); edges(&B, start: true, end: false)

        var l = [Float](repeating: 0, count: total), r = l
        // The effect hears the first song and rings on by itself.
        if k.effect != .none {
            var send = MixPCM(l: [Float](repeating: 0, count: D + Int(ringing * rate)), r: [Float](repeating: 0, count: D + Int(ringing * rate)), from: 0)
            for i in 0..<D { let e = MixCurve.effect(k.effect, Double(i) / Double(D)), w = Float(e.wet * (k.effect == .reverbCenter ? min(1, max(0, (0.5 - Double(i) / Double(D)) * 60)) : 1)); send.l[i] = A.l[L + i] * w; send.r[i] = A.r[L + i] * w }
            if k.effect == .reverbCenter { gain(&A, from: L, D) { min(1, max(0, (0.5 - $0) * 60)) } }
            let wet = k.effect.reverb ? reverb(send) : echo(send, step: t.stepA * (k.effect.echo?.beats ?? 1), back: k.effect.echo?.back ?? 0)
            let n = wet.l.count, off = Int(min(rate * 0.35, Double(D) * 0.15))
            for i in 0..<n {
                let end = k.effect.rings ? Float(min(1, Double(n - i) / (rate * 1.5))) : Float(min(1, Double(n - i) / Double(off)))
                l[L + i] += wet.l[i] * end; r[L + i] += wet.r[i] * end
            }
        }
        for i in 0..<(L + D) { l[i] += A.l[i]; r[i] += A.r[i] }
        for i in 0..<(total - L) { l[L + i] += B.l[i]; r[L + i] += B.r[i] }
        if k.filter == .noiseOut { noise(&l, &r, from: L, D) }
        settle(&l, &r, rawA, rawB, L)
        limit(&l, &r)
        return MixPCM(l: l, r: r, from: t.outAt - lead)
    }

    // MARK: Speed without pitch
    /// The song along `at` (seconds in the song for each sample), its pitch unchanged. It plays on exactly as recorded, and only
    /// when it's a few thousandths of a second off the beat does it hop, once, to a spot that sounds the same: few hops, each at a
    /// good moment. (Correcting a little all the time roughened the sound: it was heard as crackling.)
    private static func follow(_ s: MixPCM, count: Int, exact: Int, _ at: (Int) -> Double) -> MixPCM {
        var out = MixPCM(l: [Float](repeating: 0, count: count), r: [Float](repeating: 0, count: count), from: 0)
        let n = s.l.count; guard n > 0, count > 0 else { return out }
        let half = 1024, look = 1536, slack = 130, most = 330, reach = 640
        let win = (0..<half * 2).map { Float(0.5 - 0.5 * cos(.pi * (Double($0) + 0.5) / Double(half))) }
        func src(_ i: Int) -> Int { Int(((at(i) - s.from) * rate).rounded()) }
        s.l.withUnsafeBufferPointer { sl in s.r.withUnsafeBufferPointer { sr in out.l.withUnsafeMutableBufferPointer { ol in out.r.withUnsafeMutableBufferPointer { or in
            func v(_ i: Int) -> Float { i >= 0 && i < n ? sl[i] + sr[i] : 0 }
            var o = -half, last = src(-half) - half            // `last`: where the piece before began
            while o < count {
                let want = src(o + half) - half, natural = last + half, late = abs(want - natural)
                var p = natural
                if o + half >= exact { p = want }                       // from here on it is the song itself, to the sample
                else if late > 4000 { p = want }                        // a loop going round
                else if late > slack {
                    // How alike the sound is from here on, 0…1. Coarse first, then to the sample.
                    var own: Float = 1e-9; var i = 0; while i < look { let u = v(natural + i); own += u * u; i += 3 }
                    func alike(_ c: Int) -> Float { var x: Float = 0, e: Float = 1e-9; var i = 0; while i < look { let u = v(natural + i), w = v(c + i); x += u * w; e += w * w; i += 3 }; return x / (own * e).squareRoot() }
                    var best: Float = -2, c = want - reach
                    while c <= want + reach { if abs(c - want) < late { let q = alike(c) - 0.12 * Float(abs(c - want)) / Float(reach); if q > best { best = q; p = c } }; c += 5 }
                    if best > -2 { let mid = p; best = -2; for c in (mid - 5)...(mid + 5) { let q = alike(c); if q > best { best = q; p = c } } }
                    // Not a good moment, and not far off yet: carry on and try again a moment later.
                    if best < 0.9, late < most, best < 0.55 + 0.35 * Float(most - late) / Float(most - slack) { p = natural }
                }
                for i in 0..<half * 2 { let d = o + i, q = p + i; if d >= 0, d < count, q >= 0, q < n { ol[d] += sl[q] * win[i]; or[d] += sr[q] * win[i] } }
                last = p; o += half
            }
        } } } }
        return out
    }

    // MARK: Shaping
    private static func gain(_ x: inout MixPCM, from: Int, _ D: Int, _ g: (Double) -> Double) {
        let step = 64; var was = Float(g(0)), i = 0
        while from + i < x.l.count {
            let next = Float(g(min(1, Double(i + step) / Double(D))))
            for j in 0..<step where from + i + j < x.l.count { let v = was + (next - was) * Float(j) / Float(step); x.l[from + i + j] *= v; x.r[from + i + j] *= v }
            was = next; i += step
        }
    }
    private static func edges(_ x: inout MixPCM, start: Bool, end: Bool) {
        let n = min(Int(rate * 0.006), x.l.count / 2)
        for i in 0..<n { let v = Float(i) / Float(n); if start { x.l[i] *= v; x.r[i] *= v }; if end { let j = x.l.count - 1 - i; x.l[j] *= v; x.r[j] *= v } }
    }
    /// Three bands that add up to exactly the song again when all are up: run forwards and backwards, so nothing shifts in time.
    private static func shape(_ x: inout MixPCM, from: Int, _ D: Int, bands: (Double) -> MixCurve.Bands, on: Bool) {
        guard on else { return }
        func split(_ s: inout [Float]) {
            let low = both(s, 220), below = both(s, 2600), step = 64
            var was = bands(0), i = 0
            while from + i < s.count {
                let next = bands(min(1, Double(i + step) / Double(D)))
                for j in 0..<step where from + i + j < s.count {
                    let q = from + i + j, f = Float(j) / Float(step)
                    let gl = Float(was.low) + Float(next.low - was.low) * f, gm = Float(was.mid) + Float(next.mid - was.mid) * f, gh = Float(was.high) + Float(next.high - was.high) * f
                    s[q] += (gl - 1) * low[q] + (gm - 1) * (below[q] - low[q]) + (gh - 1) * (s[q] - below[q])
                }
                was = next; i += step
            }
        }
        split(&x.l); split(&x.r)
    }
    private static func both(_ s: [Float], _ hz: Double) -> [Float] {
        let w = tan(.pi * hz / rate), q = 2.0.squareRoot(), n = 1 / (1 + q * w + w * w)
        let b = Float(w * w * n), a1 = Float(2 * (w * w - 1) * n), a2 = Float((1 - q * w + w * w) * n)
        var y = s
        func run(_ order: StrideTo<Int>) { var z1: Float = 0, z2: Float = 0; for i in order { let x = y[i], o = b * x + z1; z1 = 2 * b * x - a1 * o + z2; z2 = b * x - a2 * o; y[i] = o } }
        run(stride(from: 0, to: y.count, by: 1)); run(stride(from: y.count - 1, to: -1, by: -1))
        return y
    }
    /// A filter that opens or closes as it goes (24 dB an octave).
    private static func sweep(_ x: inout MixPCM, from: Int, _ D: Int, low: Bool, _ shut: (Double) -> Double) {
        func run(_ s: inout [Float]) {
            var a1: Float = 0, a2: Float = 0, b1: Float = 0, b2: Float = 0, g: Float = 0, wet: Float = 0
            let k: Float = 1.25
            for i in from..<min(s.count, from + D) {
                if (i - from) % 32 == 0 {
                    let c = shut(Double(i - from) / Double(D)), hz = low ? 18000 * pow(180.0 / 18000, c) : 20 * pow(4200.0 / 20, c)
                    g = Float(tan(.pi * hz / rate)); wet = Float(min(1, c / 0.04))
                }
                func svf(_ v: Float, _ z1: inout Float, _ z2: inout Float) -> Float {
                    let h = (v - (g + k) * z1 - z2) / (1 + g * (g + k)), bp = g * h + z1, lp = g * bp + z2
                    z1 = g * h + bp; z2 = g * bp + lp; return low ? lp : h
                }
                let y = svf(svf(s[i], &a1, &a2), &b1, &b2); s[i] += (y - s[i]) * wet
            }
        }
        run(&x.l); run(&x.r)
    }
    private static func echo(_ s: MixPCM, step: Double, back: Float) -> MixPCM {
        let d = max(1, Int(step * rate)); var y = s
        func run(_ x: [Float], _ o: inout [Float]) {
            var dark: Float = 0
            for i in 0..<x.count { var v: Float = 0; if i >= d { dark += (o[i - d] - dark) * 0.55; v = x[i - d] + dark * back }; o[i] = v }
        }
        run(s.l, &y.l); run(s.r, &y.r)
        for i in 0..<y.l.count { y.l[i] *= 0.55; y.r[i] *= 0.55 }
        return y
    }
    private static func reverb(_ s: MixPCM) -> MixPCM {
        func run(_ x: [Float], _ spread: Int) -> [Float] {
            var out = [Float](repeating: 0, count: x.count)
            for c in [1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617] {
                var buf = [Float](repeating: 0, count: c + spread), p = 0; var dark: Float = 0
                for i in 0..<x.count { let v = buf[p]; dark = v * 0.75 + dark * 0.25; buf[p] = x[i] * 0.03 + dark * 0.88; out[i] += v; p += 1; if p == buf.count { p = 0 } }
            }
            for c in [556, 441, 341, 225] {
                var buf = [Float](repeating: 0, count: c + spread), p = 0
                for i in 0..<x.count { let v = buf[p], y = out[i]; out[i] = v - y; buf[p] = y + v * 0.5; p += 1; if p == buf.count { p = 0 } }
            }
            return out.map { $0 * 1.6 }
        }
        return MixPCM(l: run(s.l, 0), r: run(s.r, 23), from: 0)
    }
    private static func noise(_ l: inout [Float], _ r: inout [Float], from: Int, _ D: Int) {
        var seed: UInt32 = 7
        func next() -> Float { seed = seed &* 1664525 &+ 1013904223; return Float(Int32(bitPattern: seed)) / Float(Int32.max) }
        var a: Float = 0, b: Float = 0, c: Float = 0, d: Float = 0
        for i in 0..<D where from + i < l.count {
            let x = Double(i) / Double(D), f = Float(0.02 + 0.5 * x), v = Float(0.13 * MixCurve.noise(x)) * Float(min(1, Double(D - i) / 400))
            let p = next(), q = next(); a += (p - a) * f; b += (a - b) * f; c += (q - c) * f; d += (c - d) * f
            l[from + i] += (a - b) * 2 * v; r[from + i] += (c - d) * 2 * v
        }
    }
    // MARK: Loudness
    private static let every = 1024
    /// Average loudness around each moment (0.4 s), every 1024 samples.
    private static func level(_ x: [MixPCM]) -> [Float] {
        let n = x[0].l.count / every + 1; var e = [Float](repeating: 0, count: n + 1)
        for k in 0..<n { var v: Float = 0; var i = k * every; while i < min(x[0].l.count, (k + 1) * every) { v += x[0].l[i] * x[0].l[i] + x[0].r[i] * x[0].r[i]; i += 2 }; e[k + 1] = e[k] + v }
        return (0..<n).map { k in let a = max(0, k - 9), b = min(n, k + 9); return ((e[b] - e[a]) / Float((b - a) * every)).squareRoot() }
    }
    /// Two songs together are no louder than the louder of them would be alone. Slow and smooth, so it isn't noticed.
    private static func settle(_ l: inout [Float], _ r: inout [Float], _ a: [Float], _ b: [Float], _ L: Int) {
        let m = level([MixPCM(l: l, r: r, from: 0)]), off = L / every
        let g = m.indices.map { k -> Float in let q = max(k < a.count ? a[k] : 0, k >= off && k - off < b.count ? b[k - off] : 0); return m[k] > 1e-4 && q > 1e-4 ? min(1, q / m[k]) : 1 }
        let s = g.indices.map { k -> Float in let x = g[max(0, k - 4)...min(g.count - 1, k + 4)]; return x.reduce(0, +) / Float(x.count) }
        for i in l.indices { let k = i / every, f = Float(i % every) / Float(every), v = s[k] + (s[min(s.count - 1, k + 1)] - s[k]) * f; l[i] *= v; r[i] *= v }
    }
    /// What peaks are left are held just under the top: down in 6 ms before they come, back up over a fifth of a second.
    private static func limit(_ l: inout [Float], _ r: inout [Float]) {
        let step = 32, n = l.count / step + 1, ahead = 8, top: Float = 0.97
        var g = [Float](repeating: 1, count: n)
        for k in 0..<n { var m: Float = 0; for i in k * step..<min(l.count, (k + 1) * step) { m = max(m, abs(l[i]), abs(r[i])) }; if m > top { g[k] = top / m } }
        guard g.contains(where: { $0 < 1 }) else { return }
        var s = g, now: Float = 1; let back = Float(1 - exp(-Double(step) / (rate * 0.2)))
        for k in 0..<n { let m = g[k...min(n - 1, k + ahead)].min()!; now = m < now ? m : now + (m - now) * back; s[k] = now }
        var sum = [Float](repeating: 0, count: n + 1); for k in 0..<n { sum[k + 1] = sum[k] + s[k] }
        let soft = (0..<n).map { k -> Float in let a = max(0, k - ahead + 1); return (sum[k + 1] - sum[a]) / Float(k + 1 - a) }
        for i in l.indices { let k = i / step, f = Float(i % step) / Float(step), v = k == 0 ? soft[0] : soft[k - 1] + (soft[k] - soft[k - 1]) * f; l[i] = max(-1, min(1, l[i] * v)); r[i] = max(-1, min(1, r[i] * v)) }
    }
}
