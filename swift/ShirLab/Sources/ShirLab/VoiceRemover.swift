import Accelerate
import AVFoundation
import CoreML

/// Makes a version of one song without the singer, on the phone, a few seconds at a time from where you're listening.
///
/// The voice is found by a music model (UVR-MDX-NET-Voc_FT by the Ultimate Vocal Remover project, converted with
/// tools/voice_model.py): it gets the sound as a spectrum and answers with the voice's spectrum, which is then taken away.
/// On a test song it leaves about 2% of the singer; iOS's own voice separator, made for speech, left 35%.
final class VoiceRemover: @unchecked Sendable {
    // The model's fixed sizes: 256 slices of 7680 samples, 1024 apart, 3072 frequencies.
    static let size = 7680, hop = 1024, slices = 256, bins = 3072
    static let window = hop * (slices - 1), trim = size / 2
    /// Each piece is worked out with this much of the song around it, and overlaps the next one a little.
    static let margin = 16640, fade = 4096, piece = window - 2 * trim - 2 * margin - fade
    /// Taking slightly more than the model says gets rid of what it underestimates.
    static let strength: Float = 1.14

    let rate: Double, frames: Int
    /// The song and the song without the voice (stereo, 16-bit), in temporary files so they don't count as app memory.
    let song: UnsafeMutablePointer<Int16>, music: UnsafeMutablePointer<Int16>
    /// Which pieces are done; read by the audio thread.
    let ready: UnsafeMutablePointer<UInt8>
    let pieces: Int
    /// Where the song is playing, so the pieces needed soonest come first.
    var playhead = 0
    private(set) var failed: String?
    private(set) var firstAfter: Double?
    private(set) var perPiece = 0.0
    private let bytes: Int
    private var tails: [Int: [Float]] = [:]

    enum Problem: Error { case message(String) }

    init(file: URL, playingAt seconds: Double) async throws {
        let asset = AVURLAsset(url: file)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw Problem.message("no sound in the file") }
        let length = try await asset.load(.duration).seconds
        guard let format = try await track.load(.formatDescriptions).first, let d = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              length.isFinite, length > 1, length < 3600 else { throw Problem.message("unknown sound format") }
        let r = d.mSampleRate > 8000 ? min(d.mSampleRate, 48000) : 44100
        rate = r; frames = Int(length * r) + Int(r)
        bytes = frames * 4
        pieces = (frames + Self.piece - 1) / Self.piece
        guard let a = Self.map(bytes), let b = Self.map(bytes) else { throw Problem.message("no room for the song") }
        song = a; music = b
        ready = .allocate(capacity: pieces); ready.initialize(repeating: 0, count: pieces)
        playhead = Int(max(0, seconds) * r)
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: r, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        out.alwaysCopiesSampleData = false
        reader.add(out)
        guard reader.startReading() else { throw Problem.message("couldn't read the song: \(reader.error?.localizedDescription ?? "")") }
        while let s = out.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(s) else { continue }
            let at = Int((CMSampleBufferGetPresentationTimeStamp(s).seconds * r).rounded()), n = CMBlockBufferGetDataLength(block) / 4
            let skip = max(0, -at), from = max(0, at), count = min(n - skip, frames - from)
            if count > 0 { CMBlockBufferCopyDataBytes(block, atOffset: skip * 4, dataLength: count * 4, destination: song + from * 2) }
        }
        guard reader.status == .completed else { throw Problem.message("couldn't read the song: \(reader.error?.localizedDescription ?? "")") }
    }
    deinit { munmap(song, bytes); munmap(music, bytes); ready.deallocate() }

    private static func map(_ bytes: Int) -> UnsafeMutablePointer<Int16>? {
        let path = NSTemporaryDirectory() + "sing-" + UUID().uuidString
        let fd = open(path, O_RDWR | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { return nil }
        unlink(path)                   // gone by itself as soon as it's no longer used
        defer { close(fd) }
        guard ftruncate(fd, off_t(bytes)) == 0, let p = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0), p != MAP_FAILED else { return nil }
        return p.assumingMemoryBound(to: Int16.self)
    }

    /// Works through the song until it's done or nobody needs it any more.
    static func start(_ r: VoiceRemover, model: URL) {
        let asked = Date()
        Task.detached(priority: .userInitiated) { [weak r] in
            do {
                let net = try await VoiceNet.shared(model)
                while let r, let k = r.nextPiece() {
                    let t = Date()
                    try r.make(k, net)
                    r.perPiece = Date().timeIntervalSince(t)
                    if r.firstAfter == nil { r.firstAfter = Date().timeIntervalSince(asked) }
                    await Task.yield()
                }
            } catch { r?.failed = "\(error)" }
        }
    }
    private func nextPiece() -> Int? {
        let now = min(pieces - 1, max(0, playhead / Self.piece))
        return (now..<pieces).first { ready[$0] == 0 } ?? (0..<now).first { ready[$0] == 0 }
    }

    private func make(_ k: Int, _ net: VoiceNet) throws {
        let from = k * Self.piece, w = Self.window, lead = Self.trim + Self.margin
        var l = [Float](repeating: 0, count: w), r = l
        let a = max(0, from - lead), b = min(frames, from - lead + w)
        if b > a {
            let at = a - (from - lead)
            var scale: Float = 1 / 32768
            l.withUnsafeMutableBufferPointer { p in vDSP_vflt16(song + a * 2, 2, p.baseAddress! + at, 1, vDSP_Length(b - a)); vDSP_vsmul(p.baseAddress!, 1, &scale, p.baseAddress!, 1, vDSP_Length(w)) }
            r.withUnsafeMutableBufferPointer { p in vDSP_vflt16(song + a * 2 + 1, 2, p.baseAddress! + at, 1, vDSP_Length(b - a)); vDSP_vsmul(p.baseAddress!, 1, &scale, p.baseAddress!, 1, vDSP_Length(w)) }
        }
        let began = Date()
        var clean = try net.withoutVoice(l, r, strength: Self.strength, leftover: VoiceNet.leftover)
        // Once more on the result: over quiet music (a piano, say) a trace of the singer can still be heard, and the model
        // finds it. Not on a phone so slow that the song would catch up.
        if Date().timeIntervalSince(began) < 1.5 { clean = try net.withoutVoice(clean.0, clean.1, strength: 1, leftover: 0) }
        // The piece itself, then a little of the next one to blend into it.
        let n = min(Self.piece + Self.fade, frames - from)
        var out = [Float](repeating: 0, count: (Self.piece + Self.fade) * 2)
        for i in 0..<n {
            out[i * 2] = clean.0[lead + i]; out[i * 2 + 1] = clean.1[lead + i]
        }
        if let before = tails.removeValue(forKey: k - 1) {
            for i in 0..<Self.fade { let x = Float(i) / Float(Self.fade); for c in 0..<2 { out[i * 2 + c] = before[i * 2 + c] * (1 - x) + out[i * 2 + c] * x } }
        }
        func put(_ v: Float, _ i: Int) { music[i] = Int16(max(-32768, min(32767, (v * 32768).rounded()))) }
        for i in 0..<min(Self.piece, n) * 2 { put(out[i], from * 2 + i) }
        let next = from + Self.piece, more = min(Self.fade, frames - next)
        if more > 0 {
            if ready[k + 1] == 0 { tails[k] = Array(out[(Self.piece * 2)...]) }
            else { for i in 0..<more { let x = Float(i) / Float(Self.fade); for c in 0..<2 { let j = (next + i) * 2 + c; put(out[(Self.piece + i) * 2 + c] * (1 - x) + Float(music[j]) / 32768 * x, j) } } }
        }
        ready[k] = 1
    }

    /// Whether the song without the voice is there for these frames.
    @inline(__always) func has(_ from: Int, _ n: Int) -> Bool {
        guard from >= 0, from + n < frames else { return false }
        return ready[from / Self.piece] == 1 && ready[(from + n) / Self.piece] == 1
    }
}

/// The model, with the spectrum before and after it. Loaded once.
final class VoiceNet: @unchecked Sendable {
    private let model: MLModel
    private let input: MLMultiArray
    private let forward: OpaquePointer, back: OpaquePointer
    private var hann = [Float](repeating: 0, count: VoiceRemover.size)
    private let lock = NSLock()
    private static let loader = Loader()
    private actor Loader {
        var net: VoiceNet?
        func get(_ url: URL) async throws -> VoiceNet { if let net { return net }; let n = try VoiceNet(url); net = n; return n }
    }
    static func shared(_ url: URL) async throws -> VoiceNet { try await loader.get(url) }

    init(_ url: URL) throws {
        let c = MLModelConfiguration()
        c.computeUnits = .cpuAndNeuralEngine       // iOS doesn't allow the graphics chip while the screen is off
        model = try MLModel(contentsOf: url, configuration: c)
        input = try MLMultiArray(shape: [1, 4, NSNumber(value: VoiceRemover.bins), NSNumber(value: VoiceRemover.slices)], dataType: .float32)
        guard let f = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(VoiceRemover.size), .FORWARD), let b = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(VoiceRemover.size), .INVERSE)
        else { throw VoiceRemover.Problem.message("no transform of this size") }
        forward = f; back = b
        for i in 0..<VoiceRemover.size { hann[i] = Float(0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(VoiceRemover.size))) }
    }
    deinit { vDSP_DFT_DestroySetup(forward); vDSP_DFT_DestroySetup(back) }

    /// What's left of the voice after taking it away sits where it was much louder than the music, so those spots are turned
    /// down: by how much of the voice's power may be left there, also just after it (its echo), and above what the model hears.
    static let leftover: Float = 0.4, echo: Float = 0.3

    /// One window of the song (left, right) without its voice.
    func withoutVoice(_ l: [Float], _ r: [Float], strength: Float, leftover: Float) throws -> ([Float], [Float]) {
        lock.lock(); defer { lock.unlock() }
        let N = VoiceRemover.size, H = N / 2, hop = VoiceRemover.hop, T = VoiceRemover.slices, F = VoiceRemover.bins, w = VoiceRemover.window
        let x = input.dataPointer.assumingMemoryBound(to: Float.self)
        var frame = [Float](repeating: 0, count: N), re = [Float](repeating: 0, count: H), im = re, or = re, oi = re
        // The song's whole spectrum (the model only gets the part below 17.6 kHz).
        var zr = [Float](repeating: 0, count: 2 * T * H), zi = zr
        for (c, s) in [l, r].enumerated() {
            // Mirrored at both ends, as the model was trained.
            var p = [Float](repeating: 0, count: w + N)
            for i in 0..<H { p[H - 1 - i] = s[i + 1]; p[H + w + i] = s[w - 2 - i] }
            p.replaceSubrange(H..<(H + w), with: s)
            for t in 0..<T {
                p.withUnsafeBufferPointer { vDSP_vmul($0.baseAddress! + t * hop, 1, hann, 1, &frame, 1, vDSP_Length(N)) }
                for i in 0..<H { re[i] = frame[2 * i]; im[i] = frame[2 * i + 1] }
                vDSP_DFT_Execute(forward, re, im, &or, &oi)          // twice the true values
                let z = (c * T + t) * H
                for f in 0..<H { zr[z + f] = or[f] * 0.5; zi[z + f] = oi[f] * 0.5 }
                let a = x + 2 * c * F * T + t, b = a + F * T
                for f in 0..<F { let z: Float = f < 3 ? 0 : 0.5; a[f * T] = or[f] * z; b[f * T] = oi[f] * z }
            }
        }
        let out = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["input": MLFeatureValue(multiArray: input)]))
        guard let y = out.featureValue(for: "output")?.multiArrayValue, y.count == input.count else { throw VoiceRemover.Problem.message("no answer from the model") }
        var res: [[Float]] = []
        let full = MLShapedArray<Float>(converting: y)       // whatever its number type and layout
        full.withUnsafeShapedBufferPointer { buf, _, k in
            // Voice off, then the spots where it was (both sides judged together).
            var voicePower = [Float](repeating: 0, count: F)
            for t in 0..<T {
                var top: Float = 0
                for f in 0..<F {
                    var pv: Float = 0, pm: Float = 0
                    for c in 0..<2 {
                        let a = 2 * c * k[1] + t * k[3] + f * k[2], z = (c * T + t) * H + f
                        let vr = buf[a], vi = f == 0 ? 0 : buf[a + k[1]]
                        pv += vr * vr + vi * vi
                        zr[z] -= strength * vr
                        if f > 0 { zi[z] -= strength * vi }        // at 0 this place holds the very highest frequency
                        pm += zr[z] * zr[z] + (f == 0 ? 0 : zi[z] * zi[z])
                    }
                    voicePower[f] = max(pv, Self.echo * voicePower[f])
                    let g = pm / (pm + leftover * voicePower[f] + 1e-12)
                    if f >= F - 300 { top += g / 300 }
                    for c in 0..<2 { let z = (c * T + t) * H + f; zr[z] *= g; if f > 0 { zi[z] *= g } }
                }
                for c in 0..<2 { let z = (c * T + t) * H; for f in F..<H { zr[z + f] *= top; zi[z + f] *= top } }
            }
            for c in 0..<2 {
                var sum = [Float](repeating: 0, count: w + N), norm = sum
                for t in 0..<T {
                    let z = (c * T + t) * H
                    for f in 0..<H { re[f] = zr[z + f]; im[f] = zi[z + f] }
                    vDSP_DFT_Execute(back, re, im, &or, &oi)
                    let g = 1 / Float(N)
                    for i in 0..<H {
                        let j = t * hop + 2 * i
                        sum[j] += or[i] * g * hann[2 * i]; sum[j + 1] += oi[i] * g * hann[2 * i + 1]
                        norm[j] += hann[2 * i] * hann[2 * i]; norm[j + 1] += hann[2 * i + 1] * hann[2 * i + 1]
                    }
                }
                res.append((0..<w).map { sum[H + $0] / max(norm[H + $0], 1e-8) })
            }
        }
        return (res[0], res[1])
    }
}
