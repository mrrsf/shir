// Karaoke check: a spoken voice over made-up music, both known, so what's left of the voice can be measured.
import Accelerate
import AVFoundation
func load(_ p: String) -> [[Float]] {
    let f = try! AVAudioFile(forReading: URL(fileURLWithPath: p)), b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
    try! f.read(into: b)
    return (0..<Int(b.format.channelCount)).map { Array(UnsafeBufferPointer(start: b.floatChannelData![$0], count: Int(b.frameLength))) }
}
let voice = load(CommandLine.arguments[1])[0], rate = 44100.0, n = voice.count
var music = [[Float]](repeating: [Float](repeating: 0, count: n), count: 2)
let chords: [[Double]] = [[220, 261.6, 329.6], [174.6, 220, 261.6], [196, 246.9, 293.7], [164.8, 196, 246.9]]
for i in 0..<n {
    let t = Double(i) / rate, c = chords[Int(t / 2) % 4], beat = t.truncatingRemainder(dividingBy: 0.5)
    var l = 0.0, r = 0.0
    for (k, f) in c.enumerated() { let s = (sin(2 * .pi * f * t) + 0.4 * sin(4 * .pi * f * t) + 0.2 * sin(6 * .pi * f * t)) * exp(-1.2 * t.truncatingRemainder(dividingBy: 1)); l += s * (k == 0 ? 1 : 0.5); r += s * (k == 2 ? 1 : 0.5) }
    let drum = sin(2 * .pi * 60 * beat) * exp(-18 * beat) * 2.5, hat = Double.random(in: -1...1) * exp(-60 * (t + 0.25).truncatingRemainder(dividingBy: 0.5)) * 0.5
    music[0][i] = Float((l + drum + hat) * 0.07); music[1][i] = Float((r + drum + hat) * 0.07)
}
func dot(_ a: ArraySlice<Float>, _ b: ArraySlice<Float>) -> Float { vDSP.dot(Array(a), Array(b)) }
var fmt = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved, mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
for pass in 1...2 {
    let tap = SingTap(); tap.prepare(4096, fmt); print("pass \(pass):", tap.how)
    for level: Float in [0, 0.5, 1] {
        SingTap.level.pointee = level
        var out = [[Float]](repeating: [], count: 2); var i = 0; let t0 = Date()
        while i + 1024 <= n {
            let list = AudioBufferList.allocate(maximumBuffers: 2)
            let l = UnsafeMutablePointer<Float>.allocate(capacity: 1024), r = UnsafeMutablePointer<Float>.allocate(capacity: 1024)
            for k in 0..<1024 { l[k] = voice[i + k] + music[0][i + k]; r[k] = voice[i + k] + music[1][i + k] }
            list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 4096, mData: l); list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 4096, mData: r)
            tap.process(list, 1024)
            out[0] += UnsafeBufferPointer(start: l, count: 1024); out[1] += UnsafeBufferPointer(start: r, count: 1024)
            l.deallocate(); r.deallocate(); list.unsafeMutablePointer.deallocate(); i += 1024
            if tap.captured, !tap.measuring { tap.measuring = true; print("  ", tap.measure()) }
        }
        let d = tap.lateness, lo = n / 2, hi = out[0].count
        let o = out[0][lo..<hi], v = voice[(lo - d)..<(hi - d)], m = music[0][(lo - d)..<(hi - d)]
        let gv = dot(o, v) / dot(v, v), gm = dot(o, m) / dot(m, m)
        let rest = zip(zip(o, v), m).map { $0.0.0 - gv * $0.0.1 - gm * $0.1 }
        print(String(format: "   level %.1f: voice left %.2f (%.0f dB), music kept %.2f, other noise %.0f dB under the music, %.1fx faster than real time", level, gv, 20 * log10(max(1e-5, abs(gv))), gm, 10 * log10(vDSP.sumOfSquares(rest) / dot(m, m)), Double(n) / rate / Date().timeIntervalSince(t0)))
    }
}
