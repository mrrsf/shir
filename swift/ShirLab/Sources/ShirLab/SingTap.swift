import Accelerate
import AudioToolbox
import AVFoundation
import MediaToolbox

/// Works on one song's sound. `process` runs on the audio thread: no locks, no allocation.
final class SingTap: @unchecked Sendable {
    /// The singer's loudness, read by the audio thread.
    nonisolated(unsafe) static let level: UnsafeMutablePointer<Float> = { let p = UnsafeMutablePointer<Float>.allocate(capacity: 1); p.pointee = 1; return p }()
    /// The separator answers a little late; how late (in samples, per sample rate) and how loud, measured once.
    nonisolated(unsafe) private static var known: [Double: (delay: Int, gain: Float)] = [:]
    private static let ringSize = 1 << 16, capSize = 1 << 16, maxLag = 1 << 14

    private(set) var started = false
    private(set) var how = ""
    private(set) var captured = false
    var measuring = false
    private var unit: AudioUnit?
    private var usable = false
    private var rate = 44100.0
    private var channels = 0, maxFrames = 0
    private var ring: [UnsafeMutablePointer<Float>] = []
    private var dry: [UnsafeMutablePointer<Float>] = []
    private var voice: [UnsafeMutablePointer<Float>] = []
    private var low: Float = 0
    private var voiceList: UnsafeMutableAudioBufferListPointer?
    private let capIn = UnsafeMutablePointer<Float>.allocate(capacity: capSize)
    private let capVoice = UnsafeMutablePointer<Float>.allocate(capacity: capSize)
    private var capCount = 0
    private var pos = 0
    private var delay = 0
    var lateness: Int { delay }
    private var gain: Float = 1
    private var cut: Float = 0
    private var sampleTime: Float64 = 0

    deinit { capIn.deallocate(); capVoice.deallocate(); free() }
    private func free() {
        if let u = unit { AudioUnitUninitialize(u); AudioComponentInstanceDispose(u) }
        unit = nil; usable = false
        (ring + dry + voice).forEach { $0.deallocate() }
        ring = []; dry = []; voice = []
        if let l = voiceList { l.unsafeMutablePointer.deallocate() }
        voiceList = nil
    }

    @MainActor func mix(_ track: AVAssetTrack) -> AVAudioMix? {
        var cb = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(self).toOpaque(),
            init: { _, info, out in out.pointee = info },
            finalize: { tap in Unmanaged<SingTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release() },
            prepare: { tap, frames, format in Unmanaged<SingTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().prepare(Int(frames), format.pointee) },
            unprepare: { tap in Unmanaged<SingTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().free() },
            process: { tap, frames, _, list, framesOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, list, flagsOut, nil, framesOut) == noErr else { return }
                Unmanaged<SingTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                    .process(UnsafeMutableAudioBufferListPointer(list), Int(framesOut.pointee))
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

    func prepare(_ frames: Int, _ f: AudioStreamBasicDescription) {
        free()
        rate = f.mSampleRate; channels = Int(f.mChannelsPerFrame); maxFrames = max(frames, 4096)
        started = false; pos = 0; capCount = 0; captured = false; measuring = false; sampleTime = 0; cut = 0; low = 0
        let float = f.mFormatFlags & kAudioFormatFlagIsFloat != 0 && f.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0 && f.mBitsPerChannel == 32
        guard float, (1...2).contains(channels) else { how = "this sound format isn't supported"; started = true; return }
        func buffer(_ n: Int) -> UnsafeMutablePointer<Float> { let p = UnsafeMutablePointer<Float>.allocate(capacity: n); p.initialize(repeating: 0, count: n); return p }
        ring = (0..<channels).map { _ in buffer(Self.ringSize) }
        dry = (0..<channels).map { _ in buffer(maxFrames) }
        voice = (0..<channels).map { _ in buffer(maxFrames) }
        voiceList = AudioBufferList.allocate(maximumBuffers: channels)
        // The better model first (iOS 18), then the standard one.
        for model: Float in [0, 1] where unit == nil { if model == 1 || ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 18 { unit = makeUnit(f, model) } }
        if let u = unit {
            var late: Float64 = 0, size = UInt32(MemoryLayout<Float64>.size)
            AudioUnitGetProperty(u, kAudioUnitProperty_Latency, kAudioUnitScope_Global, 0, &late, &size)
            delay = min(Self.maxLag, max(0, Int((late * rate).rounded())))
            how += String(format: ", %.0f Hz, says it's %.0f ms late", rate, late * 1000)
            if let k = Self.known[rate] { delay = k.delay; gain = k.gain; captured = false; capCount = Self.capSize }
        } else { delay = 0; how = "no voice separator, taking out the middle of the sound instead" }
        usable = true; started = true
    }

    private func makeUnit(_ f: AudioStreamBasicDescription, _ model: Float) -> AudioUnit? {
        var d = AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_AUSoundIsolation,
                                          componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        var made: AudioUnit?
        guard let c = AudioComponentFindNext(nil, &d), AudioComponentInstanceNew(c, &made) == noErr, let u = made else { return nil }
        var fmt = f, frames = UInt32(maxFrames)
        let size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var cb = AURenderCallbackStruct(inputProc: { me, _, _, _, n, list in
            guard let list else { return noErr }
            let t = Unmanaged<SingTap>.fromOpaque(me).takeUnretainedValue()
            let out = UnsafeMutableAudioBufferListPointer(list)
            for i in 0..<min(out.count, t.channels) {
                if let p = out[i].mData { memcpy(p, t.dry[i], Int(n) * 4) } else { out[i].mData = UnsafeMutableRawPointer(t.dry[i]) }
            }
            return noErr
        }, inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
        let ok = AudioUnitSetProperty(u, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &fmt, size) == noErr
            && AudioUnitSetProperty(u, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &fmt, size) == noErr
            && AudioUnitSetProperty(u, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &frames, 4) == noErr
            && AudioUnitSetProperty(u, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &cb, UInt32(MemoryLayout<AURenderCallbackStruct>.size)) == noErr
        AudioUnitSetParameter(u, AudioUnitParameterID(kAUSoundIsolationParam_WetDryMixPercent), kAudioUnitScope_Global, 0, 100, 0)
        let picked = AudioUnitSetParameter(u, AudioUnitParameterID(kAUSoundIsolationParam_SoundToIsolate), kAudioUnitScope_Global, 0, model, 0) == noErr
        guard ok, picked || model == 1, AudioUnitInitialize(u) == noErr else { AudioComponentInstanceDispose(u); return nil }
        how = model == 0 ? "voice separator (high quality)" : "voice separator (standard)"
        return u
    }

    func process(_ out: UnsafeMutableAudioBufferListPointer, _ n: Int) {
        guard usable, n > 0, n <= maxFrames, out.count >= channels else { return }
        for c in 0..<channels { guard let d = out[c].mData else { return }; memcpy(dry[c], d, n * 4) }
        let want = 1 - min(1, max(0, Self.level.pointee)), from = cut
        cut = want
        let step = (want - from) / Float(n)
        guard let u = unit, let list = voiceList else { centre(out, n, from, step); return }
        for c in 0..<channels { list[c] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(n * 4), mData: UnsafeMutableRawPointer(voice[c])) }
        var ts = AudioTimeStamp(); ts.mSampleTime = sampleTime; ts.mFlags = .sampleTimeValid
        sampleTime += Float64(n)
        var flags = AudioUnitRenderActionFlags()
        let ok = AudioUnitRender(u, &flags, &ts, 0, UInt32(n), list.unsafeMutablePointer) == noErr
        let mask = Self.ringSize - 1
        for c in 0..<channels {
            guard let o = out[c].mData?.assumingMemoryBound(to: Float.self), let v = list[c].mData?.assumingMemoryBound(to: Float.self) else { continue }
            let r = ring[c], x = dry[c]
            var k = from
            for i in 0..<n {
                r[(pos + i) & mask] = x[i]
                k += step
                o[i] = r[(pos + i - delay) & mask] - (ok ? k * gain * v[i] : 0)
            }
        }
        if ok, capCount < Self.capSize, let v0 = list[0].mData?.assumingMemoryBound(to: Float.self) {
            // Starts once there's singing, then one and a half seconds in a row.
            var loud: Float = 0
            vDSP_rmsqv(v0, 1, &loud, vDSP_Length(n))
            if capCount > 0 || loud > 0.02 {
                let m = min(n, Self.capSize - capCount)
                memcpy(capIn + capCount, dry[0], m * 4); memcpy(capVoice + capCount, v0, m * 4)
                capCount += m
                if capCount == Self.capSize { captured = true }
            }
        }
        pos = (pos + n) & mask
    }
    /// Without the separator: singers sit in the middle of the stereo picture, so take the middle out and keep the bass.
    private func centre(_ out: UnsafeMutableAudioBufferListPointer, _ n: Int, _ from: Float, _ step: Float) {
        guard channels == 2, let l = out[0].mData?.assumingMemoryBound(to: Float.self), let r = out[1].mData?.assumingMemoryBound(to: Float.self) else { return }
        let a = Float(1 - exp(-2 * Double.pi * 160 / rate))
        var k = from
        for i in 0..<n {
            k += step
            let mid = (dry[0][i] + dry[1][i]) * 0.5
            low += a * (mid - low)
            l[i] = dry[0][i] - k * (mid - low); r[i] = dry[1][i] - k * (mid - low)
        }
    }

    /// Finds how many samples late the separated voice is by sliding it along the song until they line up. A voice that
    /// is taken away even slightly out of step would sound doubled instead of gone.
    func measure() -> String {
        let lag = Self.maxLag, m = Self.capSize - lag
        var score = [Float](repeating: 0, count: lag + 1)
        // score[i] = sum of song[i + p] * voice[lag + p]; the voice is `lag - i` samples late.
        vDSP_conv(capIn, 1, capVoice + lag, 1, &score, 1, vDSP_Length(lag + 1), vDSP_Length(m))
        var best: Float = 0, at: vDSP_Length = 0
        vDSP_maxvi(score, 1, &best, &at, vDSP_Length(lag + 1))
        var ev: Float = 0, ex: Float = 0
        vDSP_svesq(capVoice + lag, 1, &ev, vDSP_Length(m)); vDSP_svesq(capIn + Int(at), 1, &ex, vDSP_Length(m))
        let match = ev > 0 && ex > 0 ? best / (ev * ex).squareRoot() : 0
        let d = lag - Int(at), g = ev > 0 ? best / ev : 1
        guard match > 0.3 else { return String(format: "sing: couldn't line the voice up (match %.2f)", match) }
        let was = delay
        gain = min(1.4, max(0.7, g)); delay = d
        Self.known[rate] = (d, gain)
        return String(format: "sing: the voice is %d samples late (it said %d), loudness %.2f, match %.2f", d, was, g, match)
    }
}
