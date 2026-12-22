import Accelerate
import AVFoundation
import MediaToolbox

/// Mixes the playing song with its version without the singer (VoiceRemover), as much of each as Sing asks for.
/// `process` runs on the audio thread: no locks, no allocation.
final class SingTap: @unchecked Sendable {
    /// The singer's loudness (0 = gone, 1 = as recorded), read by the audio thread.
    nonisolated(unsafe) static let level: UnsafeMutablePointer<Float> = { let p = UnsafeMutablePointer<Float>.allocate(capacity: 1); p.pointee = 1; return p }()
    static let probe = 16384, reach = 4096

    /// Set before the first sound comes through, never changed after.
    let remover: VoiceRemover
    private(set) var format = ""
    /// The singer is being turned down now.
    private(set) var working = false
    /// Some of the player's sound has been kept to compare with the file; `measure` is due.
    private(set) var captured = false
    /// Being compared now. Moving in the song calls for a new comparison.
    var measuring = false
    private var again = false, lined = false
    private var usable = false
    private var channels = 0
    private var cut: Float = 0
    /// How many samples the player's sound is off from the file's, found by comparing the two.
    private var shift = 0, newShift = 0
    private var clock = TapClock()
    private let cap = UnsafeMutablePointer<Float>.allocate(capacity: probe)
    private var capCount = 0, capFrom = 0

    init(_ r: VoiceRemover) { remover = r }
    deinit { cap.deallocate() }

    @MainActor func mix(_ track: AVAssetTrack) -> AVAudioMix? {
        var cb = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(self).toOpaque(),
            init: { _, info, out in out.pointee = info },
            finalize: { tap in Unmanaged<SingTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release() },
            prepare: { tap, _, format in Unmanaged<SingTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().prepare(format.pointee) },
            unprepare: { _ in },
            process: { tap, frames, _, list, framesOut, flagsOut in
                var range = CMTimeRange()
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, list, flagsOut, &range, framesOut) == noErr else { return }
                let me = Unmanaged<SingTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                guard range.start.isNumeric else { return }
                me.process(UnsafeMutableAudioBufferListPointer(list), Int(framesOut.pointee), at: Int((range.start.seconds * me.remover.rate).rounded()))
            })
        var tap: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &cb, kMTAudioProcessingTapCreationFlag_PostEffects, &tap) == noErr, let tap else {
            Unmanaged.passUnretained(self).release(); return nil
        }
        let p = AVMutableAudioMixInputParameters(track: track)
        p.audioTapProcessor = tap
        let m = AVMutableAudioMix(); m.inputParameters = [p]
        return m
    }

    func prepare(_ f: AudioStreamBasicDescription) {
        channels = Int(f.mChannelsPerFrame)
        let float = f.mFormatFlags & kAudioFormatFlagIsFloat != 0 && f.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0 && f.mBitsPerChannel == 32
        usable = float && (1...2).contains(channels) && abs(f.mSampleRate - remover.rate) < 1
        format = String(format: "%.0f Hz, %d channels%@", f.mSampleRate, channels, usable ? "" : ", NOT usable (the file is \(remover.rate) Hz)")
        cut = 0; clock = TapClock()
    }

    func process(_ out: UnsafeMutableAudioBufferListPointer, _ n: Int, at time: Int) {
        guard usable, n > 0, out.count >= channels, let l = out[0].mData?.assumingMemoryBound(to: Float.self) else { return }
        let (now, moved) = clock.place(time, n)
        if moved { if captured { again = true } else { capCount = 0; lined = false } }
        let from = now + shift, to = now + newShift
        remover.playhead = to
        if !captured, !lined, capCount < Self.probe {
            if capCount == 0 { capFrom = now }
            let m = min(n, Self.probe - capCount)
            memcpy(cap + capCount, l, m * 4); capCount += m
            if capCount == Self.probe { captured = true }
        }
        let there = remover.has(from, n) && remover.has(to, n)
        defer { shift = to - now }
        working = there
        // 0.05 s to go from one mix to the other, so nothing clicks.
        let goal = there ? 1 - min(1, max(0, Self.level.pointee)) : 0, most = Float(n) / Float(remover.rate * 0.05)
        let was = cut
        cut = there ? was + min(most, max(-most, goal - was)) : 0
        guard there, was > 0 || cut > 0 else { return }
        let step = (cut - was) / Float(n), m = remover.music + from * 2
        for c in 0..<channels {
            guard let o = out[c].mData?.assumingMemoryBound(to: Float.self) else { continue }
            var k = was
            for i in 0..<n {
                k += step
                var clean = channels == 1 ? (Float(m[i * 2]) + Float(m[i * 2 + 1])) / 65536 : Float(m[i * 2 + c]) / 32768
                if from != to {           // glide over to the corrected position, no jump
                    let j = (to - from + i) * 2, x = Float(i + 1) / Float(n)
                    clean += x * ((channels == 1 ? (Float(m[j]) + Float(m[j + 1])) / 65536 : Float(m[j + c]) / 32768) - clean)
                }
                o[i] += k * (clean - o[i])
            }
        }
    }

    /// The player and the file reader can count a song's start a little differently; without this the slider's middle
    /// would sound hollow. Returns what it found, for the log; nil when there was nothing to compare yet (it then listens again).
    func measure() -> String? {
        var done = false
        defer { if done && !again { lined = true }; again = false; capCount = 0; captured = false; measuring = false }
        let r = Self.reach, n = Self.probe, a = capFrom - r
        guard a >= 0, a + n + 2 * r < remover.frames else { return nil }
        var whole = [Float](repeating: 0, count: n + 2 * r)
        vDSP_vflt16(remover.song + a * 2, 2, &whole, 1, vDSP_Length(whole.count))
        var score = [Float](repeating: 0, count: 2 * r + 1)
        vDSP_conv(whole, 1, cap, 1, &score, 1, vDSP_Length(2 * r + 1), vDSP_Length(n))
        var best: Float = 0, at: vDSP_Length = 0
        vDSP_maxvi(score, 1, &best, &at, vDSP_Length(score.count))
        var e1: Float = 0, e2: Float = 0
        vDSP_svesq(cap, 1, &e1, vDSP_Length(n)); whole.withUnsafeBufferPointer { vDSP_svesq($0.baseAddress! + Int(at), 1, &e2, vDSP_Length(n)) }
        let match = e1 > 0 && e2 > 0 ? best / (e1 * e2).squareRoot() : 0
        guard match > 0.6 else { return nil }
        newShift = Int(at) - r; done = true
        return String(format: "sing: player is %d samples off the file (match %.2f)", Int(at) - r, match)
    }
}
