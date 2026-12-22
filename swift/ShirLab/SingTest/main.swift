// Karaoke check on a real song whose voice is known on its own: how much of the singer is left at each setting.
// sing-test mix.wav voice.wav startSecond Voice.mlmodelc
import Accelerate
import AVFoundation
let args = CommandLine.arguments, start = Double(args[3])!
let vf = try! AVAudioFile(forReading: URL(fileURLWithPath: args[2])), vb = AVAudioPCMBuffer(pcmFormat: vf.processingFormat, frameCapacity: AVAudioFrameCount(vf.length))!
try! vf.read(into: vb)
let L = Int(vb.frameLength), v = Array(UnsafeBufferPointer(start: vb.floatChannelData![0], count: L))
func dot(_ a: [Float], _ b: [Float]) -> Float { vDSP.dot(a, b) }
let t0 = Date()
let r = try await VoiceRemover(file: URL(fileURLWithPath: args[1]), playingAt: start - 3)
print(String(format: "RESULT read %.0f s of song in %.2f s, %d pieces of %.1f s", Double(r.frames) / r.rate, Date().timeIntervalSince(t0), r.pieces, Double(VoiceRemover.piece) / r.rate))
VoiceRemover.start(r, model: URL(fileURLWithPath: args[4]))
let at = Int(start * r.rate)
while !(r.has(at - 44100, 1024) && r.has(at + L + 44100, 1024)), r.failed == nil { try await Task.sleep(nanoseconds: 100_000_000) }
print("RESULT failed:", r.failed ?? "no", String(format: "first piece after %.1f s, then %.2f s each", r.firstAfter ?? -1, r.perPiece))
var fmt = AudioStreamBasicDescription(mSampleRate: r.rate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved, mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
for late in [0, 1105] {        // also with the player counting time differently from the file
    for level: Float in [0, 0.5, 1] {
        let tap = SingTap(r); tap.prepare(fmt); SingTap.level.pointee = level
        var out: [Float] = [], i = at - 44100
        while i < at + L {
            let list = AudioBufferList.allocate(maximumBuffers: 2)
            let b = (0..<2).map { c in let p = UnsafeMutablePointer<Float>.allocate(capacity: 1024); for k in 0..<1024 { p[k] = Float(r.song[(i + k) * 2 + c]) / 32768 }; return p }
            for c in 0..<2 { list[c] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 4096, mData: b[c]) }
            tap.process(list, 1024, at: Int((Double(i - late) / r.rate * 1000).rounded() / 1000 * r.rate))     // rounded to the millisecond
            out += UnsafeBufferPointer(start: b[0], count: 1024); b.forEach { $0.deallocate() }; list.unsafeMutablePointer.deallocate(); i += 1024
            if tap.captured, !tap.measuring { tap.measuring = true; print("RESULT", tap.measure() ?? "nothing to compare") }
        }
        if level == 0 { var worst = 0; for k in 30000..<(44100 + L) { worst = max(worst, abs(Int((out[k] * 32768).rounded()) - Int(r.music[(at - 44100 + k) * 2]))) }; print("RESULT furthest from the clean version: \(worst) of 32768 (a click if large)") }
        let o = Array(out[44100..<(44100 + L)]), m = (0..<L).map { Float(r.song[(at + $0) * 2]) / 32768 - v[$0] }
        let vv = dot(v, v), mm = dot(m, m), vm = dot(v, m), ov = dot(o, v), om = dot(o, m), det = vv * mm - vm * vm
        let a = (ov * mm - om * vm) / det, bb = (om * vv - ov * vm) / det
        var e: Float = 0; for k in 0..<L { let x = o[k] - bb * m[k]; e += x * x }
        print(String(format: "RESULT level %.1f: singer left %.3f, music kept %.2f, all that isn't music %.1f dB (the singer as recorded %.1f dB)", level, a, bb, 10 * log10(e / mm), 10 * log10(vv / mm)))
    }
}
// Sudden jumps where pieces meet would click: the biggest step there against the biggest elsewhere.
var seam: Float = 0, usual: Float = 0
for f in max(1, at - 44100)..<(at + L) where r.has(f - 1, 2) { let d = abs(Float(r.music[f * 2]) - Float(r.music[f * 2 - 2])); if f % VoiceRemover.piece < 2 { seam = max(seam, d) } else { usual = max(usual, d) } }
print("RESULT biggest step at a seam \(seam), elsewhere \(usual)")
