import AVFoundation
import MediaPlayer
import SwiftUI
import WatchKit

/// Playing on the Watch itself: songs saved on the Watch, or streamed from Shir's server over Wi-Fi or mobile data,
/// with no iPhone needed. Sound goes to Bluetooth headphones or speakers, or to the Watch's own speaker if watchOS
/// allows it.
@MainActor final class Watch: ObservableObject {
    static let shared = Watch()
    @Published private(set) var saved: [Song] = []
    @Published private(set) var downloading: [String: Double] = [:]   // song id → progress 0…1
    @Published private(set) var here = false          // the Watch itself is what's playing (or was last)
    @Published private(set) var queue: [Song] = []
    @Published private(set) var index = 0
    @Published private(set) var playing = false
    @Published private(set) var loading = false
    @Published private(set) var time = 0.0
    @Published private(set) var duration = 0.0
    @Published var shuffle = false
    @Published var again = 0                          // 0 off, 1 all, 2 this song
    @Published var autoplay = true                    // keep going with similar kosher songs when the list ends
    @Published var problem: String?
    @Published var sleepAt: Date?
    @Published var sleepAtEnd = false
    var current: Song? { queue.indices.contains(index) ? queue[index] : nil }
    private let player = AVPlayer()
    private var tick: Any?
    private var radioFor: String?

    nonisolated static var folder: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Songs", isDirectory: true) }
    nonisolated static func file(_ id: String) -> URL { folder.appendingPathComponent(id + ".m4a") }
    private static var list: URL { folder.appendingPathComponent("songs.json") }
    func has(_ id: String) -> Bool { FileManager.default.fileExists(atPath: Self.file(id).path) }
    var savedBytes: Int64 {
        saved.reduce(0) { $0 + ((try? FileManager.default.attributesOfItem(atPath: Self.file($1.id).path)[.size] as? Int64) ?? 0) }
    }

    init() {
        if let d = try? Data(contentsOf: Self.list), let l = try? JSONDecoder().decode([Song].self, from: d) { saved = l.filter { FileManager.default.fileExists(atPath: Self.file($0.id).path) } }
        player.automaticallyWaitsToMinimizeStalling = true
        tick = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, let item = self.player.currentItem else { return }
                self.time = t.seconds.isFinite ? t.seconds : 0
                let d = item.duration.seconds; if d.isFinite, d > 0 { self.duration = d }
                if self.loading, self.player.timeControlStatus == .playing { self.loading = false; self.info() }
                if let s = self.sleepAt, Date() >= s { self.sleepAt = nil; self.pause() }
            }
        }
        let nc = NotificationCenter.default
        nc.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.ended() } }
        nc.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.problem = "Couldn't play this song"; self?.loading = false }
        }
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

    // MARK: Saved songs (sent from the iPhone, or downloaded here straight from Shir's server)
    func add(_ s: Song) { saved.removeAll { $0.id == s.id }; saved.insert(s, at: 0); store() }
    func remove(_ s: Song) {
        if here, current?.id == s.id, !Cloud.shared.signedIn { stop() }
        saved.removeAll { $0.id == s.id }; try? FileManager.default.removeItem(at: Self.file(s.id)); store()
    }
    func removeAll() { saved.forEach { try? FileManager.default.removeItem(at: Self.file($0.id)) }; saved = []; store() }
    private func store() {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(saved) { try? d.write(to: Self.list, options: .atomic) }
        Phone.shared.tellSaved(saved.map(\.id))
    }

    /// Downloads songs to the Watch (two at a time), so they play anywhere without Wi-Fi, data or the iPhone.
    func download(_ songs: [Song]) {
        let todo = songs.filter { !has($0.id) && downloading[$0.id] == nil }
        todo.forEach { downloading[$0.id] = 0 }
        guard !todo.isEmpty else { return }
        Task {
            await withTaskGroup(of: Void.self) { g in
                var it = todo.makeIterator()
                for _ in 0..<2 { if let s = it.next() { g.addTask { await self.fetch(s) } } }
                while await g.next() != nil { if let s = it.next() { g.addTask { await self.fetch(s) } } }
            }
        }
    }
    func isDownloading(_ id: String) -> Bool { downloading[id] != nil }
    private func fetch(_ s: Song) async {
        defer { downloading[s.id] = nil }
        guard let url = try? await Cloud.shared.audioURL(s.id) else { return }
        do {
            let (tmp, resp) = try await URLSession.shared.download(from: url)
            guard (resp as? HTTPURLResponse)?.statusCode ?? 500 < 300 else { return }
            try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: Self.file(s.id))
            try FileManager.default.moveItem(at: tmp, to: Self.file(s.id))
            add(s)
        } catch { problem = "Download failed" }
    }

    // MARK: Playing
    func play(_ list: [Song], at i: Int) {
        guard list.indices.contains(i) else { return }
        if Phone.shared.state.playing { Phone.shared.send("pause") }
        queue = list; index = i; here = true; radioFor = nil; start()
    }
    func playNext(_ s: Song) { if queue.isEmpty { play([s], at: 0) } else { queue.insert(s, at: index + 1) } }
    func addToQueue(_ s: Song) { if queue.isEmpty { play([s], at: 0) } else { queue.append(s) } }
    func jump(_ i: Int) { guard queue.indices.contains(i) else { return }; index = i; start() }
    private func start() {
        guard let s = current else { return }
        problem = nil; time = 0; duration = Double(s.dur); loading = true; info()
        if has(s.id) {
            player.replaceCurrentItem(with: AVPlayerItem(url: Self.file(s.id))); resume()
        } else {
            Task {
                guard let url = try? await Cloud.shared.audioURL(s.id) else {
                    problem = Cloud.shared.signedIn ? "No connection" : "Open Shir on your iPhone once to sign in"; loading = false; return
                }
                guard current?.id == s.id else { return }
                player.replaceCurrentItem(with: AVPlayerItem(asset: AVURLAsset(url: url)))
                resume()
            }
        }
        Task { await Cloud.shared.played(s) }
        fillRadio()
    }
    /// Headphones or a Bluetooth speaker if there are any (watchOS asks which); otherwise tries the Watch's speaker.
    func resume() {
        guard current != nil else { return }
        here = true
        let a = AVAudioSession.sharedInstance()
        do { try a.setCategory(.playback, mode: .default, policy: .longFormAudio) } catch { problem = "Couldn't start the sound"; return }
        a.activate(options: []) { ok, _ in
            Task { @MainActor in
                if ok { self.go(); return }
                // No headphones chosen: the Watch's own speaker (works where watchOS allows it).
                do {
                    try a.setCategory(.playback, mode: .default, policy: .default)
                    try a.setActive(true)
                    self.go()
                } catch { self.problem = "Connect headphones to your Watch"; self.playing = false; self.loading = false }
            }
        }
    }
    private func go() { player.play(); playing = true; info() }
    func pause() { player.pause(); playing = false; info() }
    func toggle() { playing ? pause() : resume() }
    func seek(_ t: Double) { player.seek(to: CMTime(seconds: t, preferredTimescale: 600)); time = t; info() }
    func stop() { player.pause(); player.replaceCurrentItem(with: nil); queue = []; index = 0; playing = false; here = false; time = 0; MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
    func next() {
        guard !queue.isEmpty else { return }
        if shuffle, queue.count > 1 { var n = index; while n == index { n = Int.random(in: 0..<queue.count) }; index = n }
        else if index + 1 < queue.count { index += 1 } else if again == 1 { index = 0 } else { pause(); return }
        start()
    }
    func previous() { if time > 4 || index == 0 { seek(0) } else { index -= 1; start() } }
    private func ended() {
        guard here else { return }
        if sleepAtEnd { sleepAtEnd = false; pause(); return }
        if again == 2 { seek(0); player.play() } else { next() }
    }
    /// Near the end of the list, adds similar kosher songs (when streaming is possible).
    private func fillRadio() {
        guard autoplay, again == 0, let s = current, index >= queue.count - 2, radioFor != s.id, Cloud.shared.signedIn else { return }
        radioFor = s.id
        Task {
            let more = await Cloud.shared.radio(s.id)
            let have = Set(queue.map(\.id))
            queue += more.filter { !have.contains($0.id) }.prefix(20)
        }
    }
    func setSleep(minutes: Int?) { sleepAtEnd = false; sleepAt = minutes.map { Date().addingTimeInterval(Double($0) * 60) } }
    /// Music started on the iPhone: the player page shows that again.
    func phoneStarted() { if here && !playing { here = false } }
    private var artwork: (String, MPMediaItemArtwork)?
    private func info() {
        guard let s = current else { return }
        var d: [String: Any] = [MPMediaItemPropertyTitle: s.title, MPMediaItemPropertyArtist: s.artist, MPMediaItemPropertyPlaybackDuration: duration,
                                MPNowPlayingInfoPropertyElapsedPlaybackTime: time, MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0]
        if let a = artwork, a.0 == s.id { d[MPMediaItemPropertyArtwork] = a.1 }
        else if let u = URL(string: s.art) {
            Task {
                guard let (data, _) = try? await URLSession.shared.data(from: u), let img = UIImage(data: data), current?.id == s.id else { return }
                artwork = (s.id, MPMediaItemArtwork(boundsSize: img.size) { _ in img }); info()
            }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = d
    }
}
