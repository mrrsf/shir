import AVFoundation

/// Evens out songs that were recorded louder or quieter, and lifts them when they come out of the Watch's own small speaker.
/// Shir's server measures how loud each song is (LUFS), once, and the Watch remembers it.
@MainActor final class Level {
    static let shared = Level()
    static var boost: Bool {
        get { UserDefaults.standard.object(forKey: "w.boost") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "w.boost") }
    }
    private var known = UserDefaults.standard.dictionary(forKey: "w.loudness") as? [String: Double] ?? [:]
    static var onSpeaker: Bool { AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .builtInSpeaker } }

    /// How much to turn a song up or down, in dB. The speaker: up to 8 dB more. Headphones: never more than 3, for your ears.
    nonisolated static func change(_ lufs: Double?, speaker: Bool, boost: Bool) -> Double {
        if speaker, boost { return min(8, max(-2, -6 - (lufs ?? -10))) }
        guard let lufs else { return 0 }
        return min(3, max(-6, -11 - lufs))
    }
    func apply(_ id: String, to item: AVPlayerItem) {
        set(known[id], item)
        guard known[id] == nil, !id.hasPrefix("shirup-") else { return }
        Task { if let l = await ask(id) { set(l, item) } }
    }
    func learn(_ id: String) async { if known[id] == nil, !id.hasPrefix("shirup-") { _ = await ask(id) } }
    private func ask(_ id: String) async -> Double? {
        struct A: Decodable { var lufs: Double? }
        guard let tok = try? await Cloud.shared.token() else { return nil }
        var r = URLRequest(url: URL(string: "\(Cloud.server)/loudness/\(id)")!); r.timeoutInterval = 40; r.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
        guard let (d, _) = try? await URLSession.shared.data(for: r), let l = (try? JSONDecoder().decode(A.self, from: d))?.lufs else { return nil }
        if known.count > 3000 { known = [:] }
        known[id] = l; UserDefaults.standard.set(known, forKey: "w.loudness")
        return l
    }
    private func set(_ lufs: Double?, _ item: AVPlayerItem) {
        let gain = Float(pow(10, Self.change(lufs, speaker: Self.onSpeaker, boost: Self.boost) / 20))
        Task {
            guard let t = try? await item.asset.loadTracks(withMediaType: .audio).first else { return }
            let p = AVMutableAudioMixInputParameters(track: t); p.setVolume(gain, at: .zero)
            let m = AVMutableAudioMix(); m.inputParameters = [p]; item.audioMix = m
            #if DEBUG
            print("LEVEL lufs=\(lufs ?? 0) speaker=\(Self.onSpeaker) gain=\(gain)")
            #endif
        }
    }
}
