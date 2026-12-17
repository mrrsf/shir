import AVFoundation
import MediaPlayer
import SwiftUI

/// Songs kept on the Watch, and playing them here (headphones connected to the Watch, no iPhone needed).
@MainActor final class Watch: ObservableObject {
    static let shared = Watch()
    @Published private(set) var saved: [Song] = []
    @Published private(set) var here = false          // the Watch itself is what's playing (or was last)
    @Published private(set) var queue: [Song] = []
    @Published private(set) var index = 0
    @Published private(set) var playing = false
    @Published private(set) var time = 0.0
    @Published private(set) var duration = 0.0
    @Published var shuffle = false
    @Published var again = 0
    @Published var problem: String?
    var current: Song? { queue.indices.contains(index) ? queue[index] : nil }
    private let player = AVPlayer()
    private var tick: Any?

    nonisolated static var folder: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Songs", isDirectory: true) }
    nonisolated static func file(_ id: String) -> URL { folder.appendingPathComponent(id + ".m4a") }
    private static var list: URL { folder.appendingPathComponent("songs.json") }

    init() {
        if let d = try? Data(contentsOf: Self.list), let l = try? JSONDecoder().decode([Song].self, from: d) { saved = l.filter { FileManager.default.fileExists(atPath: Self.file($0.id).path) } }
        tick = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, let item = self.player.currentItem else { return }
                self.time = t.seconds.isFinite ? t.seconds : 0
                let d = item.duration.seconds; if d.isFinite, d > 0 { self.duration = d }
            }
        }
        let nc = NotificationCenter.default
        nc.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.ended() } }
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let began = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue
            MainActor.assumeIsolated { if began { self?.pause() } }
        }
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            let gone = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
            MainActor.assumeIsolated { if gone { self?.pause() } }
        }
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in self?.resume(); return .success }
        c.pauseCommand.addTarget { [weak self] _ in self?.pause(); return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in self?.toggle(); return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in self?.next(); return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in self?.previous(); return .success }
    }

    // MARK: Saved songs
    func add(_ s: Song) { saved.removeAll { $0.id == s.id }; saved.insert(s, at: 0); store() }
    func remove(_ s: Song) {
        if here, current?.id == s.id { stop() }
        saved.removeAll { $0.id == s.id }; try? FileManager.default.removeItem(at: Self.file(s.id)); store()
    }
    private func store() {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(saved) { try? d.write(to: Self.list, options: .atomic) }
        Phone.shared.tellSaved(saved.map(\.id))
    }

    // MARK: Playing
    func play(_ list: [Song], at i: Int) {
        guard list.indices.contains(i) else { return }
        if Phone.shared.state.playing { Phone.shared.send("pause") }
        queue = list; index = i; here = true; start()
    }
    private func start() {
        guard let s = current else { return }
        problem = nil; time = 0; duration = Double(s.dur)
        player.replaceCurrentItem(with: AVPlayerItem(url: Self.file(s.id)))
        resume()
    }
    /// The Watch only plays long audio through headphones or a speaker; this asks which one if none is connected.
    func resume() {
        guard current != nil else { return }
        here = true
        let a = AVAudioSession.sharedInstance()
        do { try a.setCategory(.playback, mode: .default, policy: .longFormAudio) } catch { problem = "Couldn't start the sound"; return }
        a.activate(options: []) { ok, _ in
            Task { @MainActor in
                guard ok else { self.problem = "Connect headphones to your Watch"; self.playing = false; return }
                self.player.play(); self.playing = true; self.info()
            }
        }
    }
    func pause() { player.pause(); playing = false; info() }
    func toggle() { playing ? pause() : resume() }
    func stop() { player.pause(); player.replaceCurrentItem(with: nil); queue = []; index = 0; playing = false; here = false; time = 0; MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
    func next() {
        guard !queue.isEmpty else { return }
        if shuffle, queue.count > 1 { var n = index; while n == index { n = Int.random(in: 0..<queue.count) }; index = n }
        else if index + 1 < queue.count { index += 1 } else if again == 1 { index = 0 } else { pause(); return }
        start()
    }
    func previous() { if time > 4 || index == 0 { player.seek(to: .zero); time = 0 } else { index -= 1; start() } }
    private func ended() { guard here else { return }; if again == 2 { player.seek(to: .zero); player.play() } else { next() } }
    /// Music started on the iPhone: the player page shows that again.
    func phoneStarted() { if here && !playing { here = false } }
    private func info() {
        guard let s = current else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [MPMediaItemPropertyTitle: s.title, MPMediaItemPropertyArtist: s.artist, MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: time, MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0]
    }
}
