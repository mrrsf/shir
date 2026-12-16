import Foundation
import AVFoundation
import MediaPlayer
import UIKit

@MainActor
final class Player: ObservableObject {
    static let shared = Player()
    @Published var queue: [Track] = []
    @Published var index = 0
    @Published var isPlaying = false
    @Published var loading = false
    @Published var time: Double = 0
    @Published var duration: Double = 0
    @Published var error: String?
    @Published var shuffle = false
    @Published var repeatOne = false
    @Published var radio = true       // keep going with kosher "up next" songs

    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }

    private let player = AVPlayer()
    private var timeObs: Any?
    private var endObs: NSObjectProtocol?
    private var loadTask: Task<Void, Never>?
    private var prefetching: Set<String> = []
    private var artCache: [String: UIImage] = [:]
    private var radioFor: String?

    init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        player.automaticallyWaitsToMinimizeStalling = false
        timeObs = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.time = t.seconds.isFinite ? t.seconds : 0
                if let d = self.player.currentItem?.duration.seconds, d.isFinite, d > 0 { self.duration = d }
            }
        }
        endObs = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.trackEnded() }
        }
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in self?.resume(); return .success }
        c.pauseCommand.addTarget { [weak self] _ in self?.pause(); return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in self?.toggle(); return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in self?.next(); return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in self?.previous(); return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            if let e = e as? MPChangePlaybackPositionCommandEvent { self?.seek(e.positionTime) }
            return .success
        }
    }

    // MARK: Queue control
    func play(_ tracks: [Track], at i: Int = 0) {
        guard !tracks.isEmpty else { return }
        queue = tracks; index = max(0, min(i, tracks.count - 1)); radioFor = nil
        start()
    }
    func play(_ t: Track) { play([t]) }
    func playNext(_ t: Track) { if queue.isEmpty { play(t) } else { queue.insert(t, at: index + 1) } }
    func addToQueue(_ t: Track) { if queue.isEmpty { play(t) } else { queue.append(t) } }
    func jump(to i: Int) { guard queue.indices.contains(i) else { return }; index = i; start() }
    func removeFromQueue(at i: Int) { guard queue.indices.contains(i), i != index else { return }; queue.remove(at: i); if i < index { index -= 1 } }

    func next() {
        guard !queue.isEmpty else { return }
        if shuffle, queue.count > 1 {
            var n = index; while n == index { n = Int.random(in: 0..<queue.count) }; index = n
        } else if index + 1 < queue.count { index += 1 } else { return }
        start()
    }
    func previous() {
        if time > 4 { seek(0); return }
        if index > 0 { index -= 1; start() } else { seek(0) }
    }
    func toggle() { isPlaying ? pause() : resume() }
    func pause() { player.pause(); isPlaying = false; updateNowPlaying() }
    func resume() {
        guard player.currentItem != nil else { if current != nil { start() }; return }
        try? AVAudioSession.sharedInstance().setActive(true)
        player.play(); isPlaying = true; updateNowPlaying()
    }
    func seek(_ s: Double) { player.seek(to: CMTime(seconds: s, preferredTimescale: 600)); time = s; updateNowPlaying() }

    private func trackEnded() {
        if repeatOne { seek(0); player.play(); return }
        if index + 1 < queue.count || shuffle { next() } else { isPlaying = false; updateNowPlaying() }
    }

    // MARK: Loading
    private func start() {
        guard let t = current else { return }
        loadTask?.cancel()
        player.pause(); player.replaceCurrentItem(with: nil)
        time = 0; duration = Double(t.duration); error = nil; isPlaying = false; loading = true
        Library.shared.addRecent(t)
        updateNowPlaying()
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let url = try await self.audioFile(t)
                guard !Task.isCancelled, self.current?.id == t.id else { return }
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
                self.player.replaceCurrentItem(with: AVPlayerItem(url: url))
                try? AVAudioSession.sharedInstance().setActive(true)
                self.player.play(); self.isPlaying = true; self.loading = false
                self.updateNowPlaying()
                self.prefetchAhead()
                self.fillRadioIfNeeded()
            } catch {
                guard self.current?.id == t.id else { return }
                self.loading = false; self.error = "Couldn't play this song"
                Backend.shared.addLog("play failed \(t.id): \(error.localizedDescription)")
            }
        }
    }

    private func audioFile(_ t: Track) async throws -> URL {
        let lib = Library.shared
        let dest = lib.fileURL(t.id)
        if lib.hasAudio(t.id) { return dest }
        var lastErr: Error?
        for _ in 0..<2 {
            do { return try await Backend.shared.download(t.id, to: dest) } catch { lastErr = error }
        }
        throw lastErr ?? NSError(domain: "Shir", code: 3)
    }

    /// Fetches the next two songs in the background so skipping is instant.
    private func prefetchAhead() {
        for t in queue.dropFirst(index + 1).prefix(2) where !Library.shared.hasAudio(t.id) && !prefetching.contains(t.id) {
            prefetching.insert(t.id)
            Task { _ = try? await Backend.shared.download(t.id, to: Library.shared.fileURL(t.id)); prefetching.remove(t.id) }
        }
    }

    /// When near the end of the queue, adds kosher "up next" songs (like YouTube Music radio).
    private func fillRadioIfNeeded() {
        guard radio, let t = current, index >= queue.count - 2, radioFor != t.id else { return }
        radioFor = t.id
        Task {
            guard let more = try? await Backend.shared.upNext(t.id) else { return }
            let have = Set(queue.map(\.id))
            let add = more.filter { !have.contains($0.id) && Kosher.shared.ok($0) }.prefix(20)
            queue.append(contentsOf: add)
            prefetchAhead()
        }
    }

    // MARK: Lock screen
    private func updateNowPlaying() {
        guard let t = current else { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil; return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: t.title,
            MPMediaItemPropertyArtist: t.artistLine,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: time,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if let a = t.album?.name, !a.isEmpty { info[MPMediaItemPropertyAlbumTitle] = a }
        if let img = artCache[t.id] {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        } else if let u = artURL(t.thumb) {
            Task {
                if let (d, _) = try? await URLSession.shared.data(from: u), let img = UIImage(data: d) {
                    self.artCache[t.id] = img
                    if self.current?.id == t.id { self.updateNowPlaying() }
                }
            }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
