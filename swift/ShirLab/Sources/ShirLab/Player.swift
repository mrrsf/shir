import Foundation
import AVFoundation
import MediaPlayer
import UIKit

@MainActor
final class Player: ObservableObject {
    static let shared = Player()
    @Published var queue: [Track] = [] { didSet { NowID.shared.set(current?.id) } }
    @Published var index = 0 { didSet { NowID.shared.set(current?.id) } }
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
    private var artCache: [String: UIImage] = [:]
    private var radioFor: String?
    private var resumeAt: (id: String, t: Double)?
    private var saveTick = 0
    private struct Saved: Codable { var queue: [Track]; var index: Int; var time: Double; var duration: Double }
    func saveSession() {
        guard !queue.isEmpty else { return }
        let lo = max(0, index - 100), hi = min(queue.count, index + 200)
        let s = Saved(queue: Array(queue[lo..<hi]), index: index - lo, time: time, duration: duration)
        if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: "lastSession") }
    }
    private func restoreSession() {
        guard let d = UserDefaults.standard.data(forKey: "lastSession"), let s = try? JSONDecoder().decode(Saved.self, from: d),
              s.queue.indices.contains(s.index) else { return }
        queue = s.queue; index = s.index; time = s.time; duration = s.duration
        resumeAt = (s.queue[s.index].id, s.time)
        updateNowPlaying()
    }

    init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        player.automaticallyWaitsToMinimizeStalling = false
        timeObs = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.time = t.seconds.isFinite ? t.seconds : 0
                if let s = self.sleepAt, Date() >= s { self.sleepAt = nil; self.pause() }
                // The audio can be longer than the song (a video's outro or silence): stop at the song's real length.
                if let cur = self.current, let real = self.realLength(cur), self.time >= real + 0.5,
                   let d = self.player.currentItem?.duration.seconds, d.isFinite, d > real + 3 {
                    self.trackEnded(); return
                }
                self.saveTick += 1; if self.saveTick % 10 == 0 { self.saveSession() }
                if let c = self.current { if let real = self.realLength(c) { if abs(real - self.duration) > 0.5 { self.duration = real; self.updateNowPlaying() } } else if let d = self.player.currentItem?.duration.seconds, d.isFinite, d > 0, self.duration <= 0 { self.duration = d } }   // the real length always wins; the player's own estimate is only a stand-in until it arrives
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
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveSession() }
        }
        restoreSession()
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
    /// Drag to reorder (indices as in `queue`); the playing song keeps playing.
    func moveInQueue(from: IndexSet, to: Int) {
        let cur = current?.id
        queue.move(fromOffsets: from, toOffset: to)
        if let cur, let i = queue.firstIndex(where: { $0.id == cur }) { index = i }
        prefetchAhead()
    }
    /// Removes everything except the song that's playing.
    func clearQueue() {
        guard let c = current else { return }
        queue = [c]; index = 0; radioFor = c.id
    }
    /// Song radio: replaces what's coming up with kosher songs like the one playing.
    func startSongRadio() {
        guard let t = current else { return }
        Task {
            guard let more = try? await Backend.shared.upNext(t.id) else { return }
            let add = more.filter { $0.id != t.id && Kosher.shared.ok($0) }.prefix(40)
            guard current?.id == t.id else { return }
            queue = [t] + add; index = 0; radioFor = t.id; radio = true
            prefetchAhead()
        }
    }

    // MARK: Sleep timer
    @Published var sleepAt: Date?          // pause at this time
    @Published var sleepAtSongEnd = false  // or when this song finishes
    func setSleep(minutes: Int?) { sleepAtSongEnd = false; sleepAt = minutes.map { Date().addingTimeInterval(Double($0) * 60) } }
    func setSleepAtSongEnd() { sleepAt = nil; sleepAtSongEnd = true }
    var sleepLabel: String? {
        if sleepAtSongEnd { return "End of song" }
        guard let s = sleepAt else { return nil }
        let m = Int(ceil(s.timeIntervalSinceNow / 60)); return m > 0 ? "\(m) min" : nil
    }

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
    /// A playback command sent by the admin from the Shir admin page.
    func remote(action: String, trackId: String, query: String, title: String, artist: String, posSec: Double?) {
        switch action {
        case "pause": pause()
        case "resume": resume()
        case "toggle": toggle()
        case "next": next()
        case "prev", "previous": previous()
        case "seek": if let s = posSec { seek(s) }
        case "play", "playTrack":
            let q = (query.isEmpty ? trackId : query).trimmingCharacters(in: .whitespacesAndNewlines)
            if q.isEmpty { resume() } else { Task { await remotePlay(q) } }
        default: break
        }
    }
    /// Admin "play this" (a song name or a link): finds the song and plays it ONLY if it passes the kosher check,
    /// whatever this phone's filter switch is set to. The outcome is reported back to the admin page.
    private func remotePlay(_ text: String) async {
        let w = Kosher.shared.whitelist
        func passes(_ t: Track) -> Bool {
            let names = t.artists.map(\.name).filter { !$0.isEmpty }
            return !names.isEmpty && !w.isBlockedSong(t.id) && w.artistsAllowed(names)
        }
        let (id, isLink) = Self.videoId(in: text)
        if let id {
            if let list = try? await Backend.shared.upNext(id), let t = list.first(where: { $0.id == id }) {
                guard passes(t) else { ShirActivity.shared.result("Blocked: \(t.title) — \(t.artistLine) didn't pass the kosher check"); return }
                play(t); ShirActivity.shared.result("Playing: \(t.title) — \(t.artistLine)"); return
            }
            if isLink { ShirActivity.shared.result("Not played: couldn't look up that link"); return }
        }
        guard let r = try? await Backend.shared.search(text, "song") else { ShirActivity.shared.result("Not played: search failed"); return }
        guard let t = r.songs.first(where: passes) else { ShirActivity.shared.result("Blocked: nothing for \"\(text)\" passed the kosher check"); return }
        play(t); ShirActivity.shared.result("Playing: \(t.title) — \(t.artistLine)")
    }
    /// A YouTube video ID from a link, or the text itself if it looks like a bare ID.
    static func videoId(in s: String) -> (String?, Bool) {
        if let r = s.range(of: #"(?:v=|youtu\.be/|shorts/|embed/)[A-Za-z0-9_-]{11}"#, options: .regularExpression) { return (String(s[r].suffix(11)), true) }
        return (s.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil ? s : nil, false)
    }
    func pause() { player.pause(); isPlaying = false; updateNowPlaying(); saveSession(); ShirActivity.shared.onPlayback() }
    func resume() {
        guard player.currentItem != nil else { if current != nil { start() }; return }
        try? AVAudioSession.sharedInstance().setActive(true)
        player.play(); isPlaying = true; updateNowPlaying(); ShirActivity.shared.onPlayback()
    }
    func seek(_ s: Double) { player.seek(to: CMTime(seconds: s, preferredTimescale: 600)); time = s; updateNowPlaying(); ShirActivity.shared.onPlayback() }

    private func trackEnded() {
        if sleepAtSongEnd { sleepAtSongEnd = false; pause(); return }
        if repeatOne { seek(0); player.play(); return }
        if index + 1 < queue.count || shuffle { next() } else { isPlaying = false; updateNowPlaying(); ShirActivity.shared.onPlayback() }
    }

    // MARK: Loading
    private func start() {
        guard let t = current else { return }
        loadTask?.cancel()
        player.pause(); player.replaceCurrentItem(with: nil)
        time = 0; duration = durations[t.id] ?? Double(t.duration); error = nil; isPlaying = false; loading = true
        Library.shared.addRecent(t)
        ShirActivity.shared.onTrackChanged(t)
        updateNowPlaying()
        let t0 = Date()
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let item = try await self.makeItem(t)
                Backend.shared.addLog(String(format: "timing \(t.id): stream ready %.2fs", Date().timeIntervalSince(t0)))
                guard !Task.isCancelled, self.current?.id == t.id else { return }
                self.player.replaceCurrentItem(with: item)
                if let r = self.resumeAt, r.id == t.id, r.t > 1 { self.player.seek(to: CMTime(seconds: r.t, preferredTimescale: 600), completionHandler: { _ in }); self.time = r.t }
                self.resumeAt = nil
                try? AVAudioSession.sharedInstance().setActive(true)
                self.player.play(); self.isPlaying = true; self.loading = false
                self.updateNowPlaying()
                self.watchStream(t, item)
                self.logFirstAudio(t, item, t0)
                // Don't let the next songs' downloads compete with this one: wait until it's in (max 4 s).
                Task { @MainActor in
                    for _ in 0..<40 { if Library.shared.hasAudio(t.id) || self.current?.id != t.id { break }; try? await Task.sleep(nanoseconds: 100_000_000) }
                    if self.current?.id == t.id { self.prefetchAhead() }
                }
                self.fillRadioIfNeeded()
            } catch {
                guard self.current?.id == t.id else { return }
                self.loading = false; self.error = "Couldn't play this song"
                Backend.shared.addLog("play failed \(t.id): \(error.localizedDescription)")
            }
        }
    }

    private var streamLoader: StreamLoader?

    private func logFirstAudio(_ t: Track, _ item: AVPlayerItem, _ t0: Date) {
        Task {
            for _ in 0..<100 {
                try? await Task.sleep(nanoseconds: 100_000_000)
                if player.currentItem !== item { return }
                if player.currentTime().seconds > 0.05 {
                    Backend.shared.addLog(String(format: "timing \(t.id): sound after %.2fs", Date().timeIntervalSince(t0))); return
                }
            }
        }
    }

    /// Safety net: if streaming fails, play the finished download from where it stopped.
    private func watchStream(_ t: Track, _ item: AVPlayerItem) {
        Task {
            for _ in 0..<120 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard current?.id == t.id, player.currentItem === item else { return }
                if item.status == .failed {
                    Backend.shared.addLog("stream failed, using file: \(item.error?.localizedDescription ?? "")")
                    loading = true
                    guard let url = try? await Library.shared.job(for: t.id).finished(), current?.id == t.id else { loading = false; return }
                    let at = time
                    player.replaceCurrentItem(with: AVPlayerItem(url: url))
                    if at > 1 { player.seek(to: CMTime(seconds: at, preferredTimescale: 600), completionHandler: { _ in }) }
                    player.play(); isPlaying = true; loading = false
                    return
                }
                if item.status == .readyToPlay, Library.shared.hasAudio(t.id) { return }
            }
        }
    }
    private var durations: [String: Double] = [:]
    /// The song's true length: from the stream itself, else the listing.
    /// Asks YouTube for the exact length when we don't have it (e.g. music videos from an artist page).
    private func fetchTrueLength(_ t0: Track, audioId: String) {
        Task {
            guard let d = try? await Backend.shared.call("trueLength", [audioId], as: Double.self), d > 20 else { return }
            durations[t0.id] = d; durations[audioId] = d
            if current?.id == t0.id { duration = d; updateNowPlaying() }
        }
    }
    func realLength(_ t: Track) -> Double? {
        if let d = durations[t.id], d > 20 { return d }
        return t.duration > 20 ? Double(t.duration) : nil
    }
    private var previewLoader: StreamLoader?
    /// When the full song has downloaded, switch from the preview to it at the same spot.
    private func swapWhenReady(_ t: Track, main: DownloadJob, preview: AVPlayerItem) {
        Task {
            guard let url = try? await main.finished() else { return }
            guard current?.id == t.id, player.currentItem === preview else { return }
            let at = player.currentTime().seconds
            let wasPlaying = isPlaying
            let item = AVPlayerItem(url: url)
            player.replaceCurrentItem(with: item)
            await player.seek(to: CMTime(seconds: at + 0.05, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            if wasPlaying { player.play() }
            previewLoader = nil
            Backend.shared.addLog(String(format: "timing \(t.id): switched to full song at %.1fs", at))
        }
    }
    /// Cached file if we have it; otherwise stream the download as it arrives.
    private var songIds: [String: String] = [:]
    private func makeItem(_ t0: Track) async throws -> AVPlayerItem {
        let lib = Library.shared
        var t = t0
        // Music video → play the studio song version instead, if YouTube has one.
        t.id = await audioId(for: t0)
        // The studio version must pass the filter too (e.g. a song blocked by the admin).
        if t.id != t0.id && Kosher.shared.whitelist.isBlockedSong(t.id) { t.id = t0.id }
        if lib.hasAudio(t.id) {
            let url = lib.fileURL(t.id)
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            if durations[t0.id] == nil && t0.duration <= 20 { fetchTrueLength(t0, audioId: t.id) }
            return AVPlayerItem(url: url)
        }
        var job = lib.job(for: t.id)
        do { try await job.waitStarted() } catch { job = lib.job(for: t.id); try await job.waitStarted() }   // one retry
        if durations[t0.id] == nil && t0.duration <= 20 && job.durationMs <= 0 { fetchTrueLength(t0, audioId: t.id) }
        if job.durationMs > 0, current?.id == t0.id { duration = job.durationMs / 1000; if t0.duration > 20, duration > Double(t0.duration) + 8 { duration = Double(t0.duration) }; durations[t.id] = duration; durations[t0.id] = duration }
        if job.done { return AVPlayerItem(url: lib.fileURL(t.id)) }
        let loader = StreamLoader(job: job)
        streamLoader = loader
        return AVPlayerItem(asset: loader.asset())
    }

    /// Fetches the next two songs in the background so skipping is instant.
    private func prefetchAhead() {
        for t in queue.dropFirst(index + 1).prefix(2) {
            Task {
                // Music videos play as their studio song version: fetch that one, not the video's audio.
                let id = await audioId(for: t)
                if !Library.shared.hasAudio(id) { _ = Library.shared.job(for: id) }
            }
        }
    }
    /// The ID whose audio actually plays for this track (studio version for a music video, when YouTube has one).
    private func audioId(for t: Track) async -> String {
        guard t.videoType == "video", !Library.shared.hasAudio(t.id) else { return t.id }
        if let c = songIds[t.id] { return c.isEmpty ? t.id : c }
        let sid = try? await Backend.shared.call("songVersion", [t.id, t.title, t.artists.first?.name ?? "", t.artists.first?.id ?? ""], as: String?.self)
        songIds[t.id] = sid ?? ""
        if let sid { Backend.shared.addLog("song version \(t.id) → \(sid)") }
        return sid ?? t.id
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
        } else if let u = artURL(t.art) {
            Task {
                if let img = await ImageStore.shared.load(u) {
                    self.artCache[t.id] = img
                    if self.current?.id == t.id { self.updateNowPlaying() }
                }
            }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}


/// Only the id of the song that's playing. Views that just need "which song" watch this instead of the
/// whole Player (whose time ticks twice a second), so lists don't redraw while music plays.
@MainActor final class NowID: ObservableObject {
    static let shared = NowID()
    @Published private(set) var id: String?
    func set(_ v: String?) { if v != id { id = v } }
}
