import AVFoundation

/// How one song will go into the next: where, how, and the finished sound of it once that's been worked out.
struct MixPlan: Equatable {
    static let lead = 0.8, tail = 3.2       // of each song by itself, at either end, for changing over unheard
    var times: MixTimes, look: MixLook, file: URL?
    var starts: Double { times.outAt - Self.lead }
}

/// Works out the sound of a change from the two songs' files, ahead of time (well under a second on an iPhone).
@MainActor final class MixRender {
    static let shared = MixRender()
    private var done: [(key: String, file: URL)] = [], busy = Set<String>(), failed = Set<String>()
    private var used: [URL] = []           // the one playing and the one before it: never deleted under the player
    func use(_ f: URL) { used = (used + [f]).suffix(2) }
    private init() {      // left over from the last time Shir ran
        let d = FileManager.default.temporaryDirectory
        for f in (try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? [] where f.lastPathComponent.hasPrefix("mix-") { try? FileManager.default.removeItem(at: f) }
    }
    private static func key(_ a: String, _ b: String, _ t: MixTimes, _ k: MixLook) -> String { "\(a)>\(b) \(t) \(k)" }
    /// The finished sound, or nil while it's being made.
    func file(_ a: String, _ b: String, _ t: MixTimes, _ k: MixLook) -> URL? {
        let id = Self.key(a, b, t, k)
        if let d = done.first(where: { $0.key == id }), FileManager.default.fileExists(atPath: d.file.path) { return d.file }
        guard !busy.contains(id), !failed.contains(id) else { return nil }
        busy.insert(id)
        let ua = Library.shared.fileURL(a), ub = Library.shared.fileURL(b)
        Task {
            let t0 = Date(), f = await Self.whole(ua, ub, t, k); busy.remove(id)
            guard let f else { failed.insert(id); Backend.shared.addLog("mix: couldn't work out \(a) → \(b)"); return }
            Backend.shared.addLog(String(format: "mix: %@, %d bars worked out in %.2f s", k.preset?.label ?? "Custom", k.bars, Date().timeIntervalSince(t0)))
            done.append((id, f))
            while done.count > 4, let i = done.firstIndex(where: { !used.contains($0.file) }) { try? FileManager.default.removeItem(at: done.remove(at: i).file) }
        }
        return nil
    }
    nonisolated static func make(_ a: URL, _ b: URL, _ t: MixTimes, _ k: MixLook, lead: Double, tail: Double) async -> URL? {
        await Task.detached(priority: .userInitiated) { () -> URL? in
            async let x = sound(a, from: t.outAt - lead - 0.1, to: t.outAt + t.beats * t.stepA + 0.2)
            async let y = sound(b, from: t.inAt - 0.1, to: t.inEnd + MixSound.ring(k.effect) + tail + 0.2)
            guard let x = await x, let y = await y, !Task.isCancelled else { return nil }
            return write(MixSound.make(x, y, t, k, lead: lead, tail: tail))
        }.value
    }
    /// The change and then the whole rest of the next song, in one file.
    nonisolated static func whole(_ a: URL, _ b: URL, _ t: MixTimes, _ k: MixLook) async -> URL? {
        await Task.detached(priority: .userInitiated) { () -> URL? in
            let lead = MixPlan.lead, tail = MixPlan.tail, rate = MixSound.rate
            async let x = sound(a, from: t.outAt - lead - 0.1, to: t.outAt + t.beats * t.stepA + 0.2)
            async let y = sound(b, from: t.inAt - 0.1, to: t.inEnd + MixSound.ring(k.effect) + tail + 0.2)
            guard let x = await x, let y = await y, !Task.isCancelled else { return nil }
            let p = MixSound.make(x, y, t, k, lead: lead, tail: tail), n = p.l.count, join = 4410
            let asset = AVURLAsset(url: b, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard n > join, let track = try? await asset.loadTracks(withMediaType: .audio).first, let whole = try? await asset.load(.duration).seconds else { return nil }
            let end = LongSong.length(file: b).flatMap { $0 > 1 ? $0 : nil } ?? whole
            // Where the rest begins, in the next song: the last tenth of a second of the change is that same sound.
            let first = Int((t.inEnd * rate - t.length * rate).rounded()) + n - join - Int(lead * rate), total = Int(end * rate) - first
            guard total > join, end < 1500, let r = try? AVAssetReader(asset: asset) else { return nil }
            let o = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false])
            o.alwaysCopiesSampleData = false; r.add(o)
            r.timeRange = CMTimeRange(start: CMTime(seconds: max(0, Double(first) / rate - 0.4), preferredTimescale: 44100), end: CMTime(seconds: end + 0.1, preferredTimescale: 44100))
            guard r.startReading(), let u = write(MixPCM(l: Array(p.l[..<(n - join)]), r: Array(p.r[..<(n - join)]), from: p.from)), let h = try? FileHandle(forWritingTo: u) else { return nil }
            func fail() -> URL? { r.cancelReading(); try? h.close(); try? FileManager.default.removeItem(at: u); return nil }
            guard (try? h.seekToEnd()) != nil else { return fail() }
            var some = [Float](), next: Int?, done = 0
            while done < total, let s = o.copyNextSampleBuffer() {
                guard let block = CMSampleBufferGetDataBuffer(s) else { continue }
                let c = CMBlockBufferGetDataLength(block) / 8; guard c > 0 else { continue }
                // Piece after piece without a seam, as in `sound`.
                let at = next ?? Int((CMSampleBufferGetPresentationTimeStamp(s).seconds * rate).rounded()) - first; next = at + c
                if at > done { return fail() }         // a piece is missing
                if some.count < c * 2 { some = [Float](repeating: 0, count: c * 2) }
                some.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: c * 8, destination: $0.baseAddress!) }
                let from = done - at, to = min(c, total - at); guard to > from else { continue }
                var out = [Int16](repeating: 0, count: (to - from) * 2)
                for i in from..<to {
                    var l = some[i * 2], r = some[i * 2 + 1]; let g = at + i
                    if g < join { let w = Float(g) / Float(join); l = l * w + p.l[n - join + g] * (1 - w); r = r * w + p.r[n - join + g] * (1 - w) }
                    out[(i - from) * 2] = Int16(max(-1, min(1, l)) * 32767); out[(i - from) * 2 + 1] = Int16(max(-1, min(1, r)) * 32767)
                }
                guard (try? h.write(contentsOf: out.withUnsafeBytes { Data($0) })) != nil else { return fail() }
                done = at + to
            }
            // iOS guesses some songs too long; much shorter than that means it broke off.
            guard r.status != .failed, done > join, Double(total - done) / rate < 3, !Task.isCancelled else { return fail() }
            if r.status == .reading { r.cancelReading() }
            // The sizes at the top of the file, now that they're known.
            let bytes = (n - join + done) * 4
            func put(_ v: Int, at: UInt64) -> Bool { (try? h.seek(toOffset: at)) != nil && (try? h.write(contentsOf: withUnsafeBytes(of: UInt32(v).littleEndian) { Data($0) })) != nil }
            guard put(36 + bytes, at: 4), put(bytes, at: 40) else { return fail() }
            try? h.close()
            return u
        }.value
    }
    nonisolated static func sound(_ u: URL, from: Double, to: Double) async -> MixPCM? {
        let asset = AVURLAsset(url: u, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first, let r = try? AVAssetReader(asset: asset) else { return nil }
        let rate = MixSound.rate, n = Int((to - from) * rate); guard n > 0 else { return nil }
        let o = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false])
        o.alwaysCopiesSampleData = false; r.add(o)
        // A little earlier than needed: the first moments after a jump into compressed sound aren't right yet.
        r.timeRange = CMTimeRange(start: CMTime(seconds: max(0, from - 0.4), preferredTimescale: 44100), end: CMTime(seconds: to + 0.1, preferredTimescale: 44100))
        guard r.startReading() else { return nil }
        var out = MixPCM(l: [Float](repeating: 0, count: n), r: [Float](repeating: 0, count: n), from: from), some = [Float](), next: Int?
        while let s = o.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(s) else { continue }
            let c = CMBlockBufferGetDataLength(block) / 8; guard c > 0 else { continue }
            // One piece follows the other without a seam. Placed by their own (rounded) times, a sample was missing or doubled at
            // every seam of songs recorded at another rate: it crackled.
            var at = Int(((CMSampleBufferGetPresentationTimeStamp(s).seconds - from) * rate).rounded()); if let n = next, abs(n - at) < 200 { at = n }; next = at + c
            if some.count < c * 2 { some = [Float](repeating: 0, count: c * 2) }
            some.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: c * 8, destination: $0.baseAddress!) }
            for i in max(0, -at)..<max(max(0, -at), min(c, n - at)) { out.l[at + i] = some[i * 2]; out.r[at + i] = some[i * 2 + 1] }
        }
        return r.status == .completed ? out : nil
    }
    nonisolated private static func write(_ p: MixPCM) -> URL? {
        let n = p.l.count, u = FileManager.default.temporaryDirectory.appendingPathComponent("mix-\(UUID().uuidString).wav"); var d = Data(capacity: 44 + n * 4)
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        let rate = Int(MixSound.rate)
        d.append(Data("RIFF".utf8)); u32(36 + n * 4); d.append(Data("WAVEfmt ".utf8)); u32(16); u16(1); u16(2); u32(rate); u32(rate * 4); u16(4); u16(16); d.append(Data("data".utf8)); u32(n * 4)
        var s = [Int16](repeating: 0, count: n * 2)
        for i in 0..<n { s[i * 2] = Int16(max(-1, min(1, p.l[i])) * 32767); s[i * 2 + 1] = Int16(max(-1, min(1, p.r[i])) * 32767) }
        s.withUnsafeBytes { d.append(contentsOf: $0) }
        return (try? d.write(to: u)) == nil ? nil : u
    }
}
