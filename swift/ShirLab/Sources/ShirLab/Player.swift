import Foundation
import AVFoundation
import MediaPlayer
import UIKit
import Combine

@MainActor
final class Player: ObservableObject {
    static let shared = Player()
    @Published var queue: [Track] = [] { didSet { NowID.shared.set(current?.id, picked: current.flatMap { swapped[$0.id] }) } }
    @Published var index = 0 { didSet { NowID.shared.set(current?.id, picked: current.flatMap { swapped[$0.id] }) } }
    /// Song played in place of a music video → the video's id in the list, so that row shows as playing too.
    var swapped: [String: String] = [:]
    @Published var isPlaying = false
    @Published var loading = false
    let clock = PlayClock()           // the position ticks four times a second; only progress bars watch it
    var time: Double { get { clock.time } set { clock.time = newValue } }
    @Published var duration: Double = 0
    @Published var error: String?
    @Published var shuffle = false
    @Published var repeatOne = false
    @Published var repeatAll = false   // play the whole queue again from the top
    /// The repeat button: off → repeat all → repeat this song → off (like Spotify).
    func cycleRepeat() {
        if repeatOne { repeatOne = false; repeatAll = false }
        else if repeatAll { repeatAll = false; repeatOne = true }
        else { repeatAll = true }
    }
    @Published var radio = true       // keep going with kosher "up next" songs

    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }

    // Music videos play in this same player, so every control works the same; the player card shows the picture.
    @Published private(set) var videoOn = false
    @Published private(set) var videoAspect: CGFloat = 16 / 9
    private var watching: String?             // the video you chose to watch; videos never start by themselves
    /// Watch a music video (tapped on an artist page, in search or on Home).
    func watch(_ t: Track) {
        guard Kosher.shared.ok(t) else { return }
        // "Official Audio": there's nothing to watch, so it plays as the song it is.
        if t.isAudioUpload { play([t.asSong]); NotificationCenter.default.post(name: .init("shirOpenPlayer"), object: nil); return }
        if current?.id == t.id, videoOn { if !isPlaying { resume() } }
        else { watching = t.id; queue = [t]; index = 0; radioFor = nil; videoAspect = 16 / 9; start() }
        NotificationCenter.default.post(name: .init("shirOpenPlayer"), object: nil)
    }
    /// From the song to its music video, at the same spot. The queue stays as it is, and Switch to song comes back to this song.
    func switchToVideo() {
        guard !videoOn, let t = current, t.videoType != "video", Prefs.shared.musicVideos else { return }
        let at = time
        Task { [weak self] in
            guard let self, let v = await self.video(for: t), self.current?.id == t.id else { return }
            self.songs[v.id] = .some(t)
            self.watching = v.id; self.queue[self.index] = v; self.resumeAt = (v.id, at)
            self.start(again: true)
        }
    }
    @Published private(set) var videoFor: String?       // the song playing now has a music video
    private var videos: [String: Track?] = [:]
    /// A song's music video, under the song's own name and artists (it's the same track, already through the filter).
    func video(for t: Track) async -> Track? {
        // The song is the sound of a video itself: that's the video.
        if t.videoType == "sound" { var v = t; v.videoType = "video"; return Kosher.shared.ok(v) ? v : nil }
        if let known = videos[t.id] { return known }
        struct Found: Codable { var track: Track; var paired: Bool }
        let found: Found?
        do { found = try await Backend.shared.call("videoVersion", [t.id, t.title, t.artists.first?.name ?? "", t.artists.first?.id ?? "", Double(t.duration)], as: Found?.self) }
        catch { return nil }       // no answer this time: ask again next time
        // YouTube's own pairing is the same recording. One found by its title can be anybody's (a DJ's remix once played as
        // Zusha's song): whoever uploaded it has to be on the kosher list himself.
        var v = found?.track
        if let x = v, found?.paired == false, !Kosher.shared.ok(x) { v = nil }
        if var x = v { x.title = t.title; x.artists = t.artists; x.album = t.album; v = Kosher.shared.ok(x) ? x : nil }
        if videos.count > 300 { videos = [:] }
        videos[t.id] = .some(v)
        return v
    }
    /// From the video to the song itself, at the same spot.
    func switchToSong() {
        guard videoOn, let t = current else { return }
        watching = nil; resumeAt = (t.id, time); start()
    }
    @Published private(set) var player = AVQueuePlayer()   // replaced when iOS breaks it (installPlayer) and at a crossfade
    private var timeObs: Any?
    private var endObs: NSObjectProtocol?
    private var loadTask: Task<Void, Never>?
    private var artCache: [String: UIImage] = [:]
    private var radioFor: String?
    private var resumeAt: (id: String, t: Double)?
    private var saveTick = 0
    /// Opening Shir never starts a song by itself: for a few seconds after launch, "play" signals from outside the
    /// app (headphones, Lock Screen, car, Watch, other phones, admin) are ignored. Taps inside the app still play.
    private let launchedAt = Date()
    var carConnected = false
    var outsidePlayAllowed: Bool {
        // The car counts as the user: when CarPlay starts Shir, its play (or a tap on the car's screen) plays at once.
        if carConnected { return true }
        if Date().timeIntervalSince(launchedAt) < 6 { Backend.shared.addLog("ignored an outside play just after opening"); return false }
        return true
    }
    func outsideResume() { if outsidePlayAllowed { resume() } }
    func outsideToggle() { if isPlaying { pause() } else { outsideResume() } }
    private var loadingSince = Date.distantPast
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
        installPlayer()
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.checkStuck() } }
        watchAudioSystem()
        endObs = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] n in
            let ended = (n.object as? AVPlayerItem).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self else { return }
                if let p = self.prepared, self.fadingOut == nil, ended == ObjectIdentifier(p.after) { self.adoptPrepared(atEnd: true); return }
                if let now = self.player.currentItem, ended == ObjectIdentifier(now) { self.trackEnded() }
            }
        }
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in self?.outsideResume(); return .success }
        c.pauseCommand.addTarget { [weak self] _ in self?.pause(); return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in self?.outsideToggle(); return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in self?.next(); return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in self?.previous(); return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            if let e = e as? MPChangePlaybackPositionCommandEvent { self?.seek(e.positionTime) }
            return .success
        }
        // Shuffle, repeat and like for the Apple Watch's Now Playing screen, the Lock Screen and the car.
        CarApp.addModeCommands()
        c.likeCommand.localizedTitle = "Add to Liked Songs"
        c.likeCommand.localizedShortTitle = "Like"
        c.likeCommand.addTarget { [weak self] _ in
            guard let t = self?.current else { return .noSuchContent }
            Library.shared.toggleLike(t); return .success
        }
        c.dislikeCommand.isEnabled = false; c.bookmarkCommand.isEnabled = false
        Library.shared.$liked.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateNowPlaying() }.store(in: &nowSubs)
        Publishers.Merge3($shuffle, $repeatOne, $repeatAll).dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateNowPlaying() }.store(in: &nowSubs)
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveSession() }
        }
        restoreSession()
    }

    /// Creates the audio player. Also used to replace it: after iOS resets its audio system (or the player gets
    /// stuck) the old AVPlayer never plays again, whatever song it's given.
    private func installPlayer() {
        finishFade(); prepared = nil
        player.pause(); player.removeAllItems()
        let p = AVQueuePlayer()
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        p.automaticallyWaitsToMinimizeStalling = false
        p.actionAtItemEnd = .pause
        attach(p)
    }
    /// Makes `p` the player and moves the position updates to it.
    private func attach(_ p: AVQueuePlayer) {
        if let o = timeObs { player.removeTimeObserver(o); timeObs = nil }
        player = p
        timeObs = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, self.player.currentItem != nil else { return }
                self.time = t.seconds.isFinite ? t.seconds : 0
                if let s = self.sleepAt, Date() >= s { self.sleepAt = nil; self.pause() }
                // A video's audio can be longer than the song (an outro): stop at the song's real length. Never for a real song:
                // iOS overestimates the length of YouTube's audio files, and cutting there clipped the end and broke gapless.
                if let cur = self.current, cur.videoType != "song", let real = self.realLength(cur), self.time >= real + 0.5,
                   let d = self.player.currentItem?.duration.seconds, d.isFinite, d > real + 3 {
                    self.trackEnded(); return
                }
                self.saveTick += 1; if self.saveTick % 20 == 0 { self.saveSession() }
                if let c = self.current { if let real = self.realLength(c) { if abs(real - self.duration) > 0.5 { self.duration = real; self.updateNowPlaying() } } else if let d = self.player.currentItem?.duration.seconds, d.isFinite, d > 0, self.duration <= 0 { self.duration = d } }   // the real length always wins; the player's own estimate is only a stand-in until it arrives
                self.checkTransition()
                Sing.shared.keep(self.player.items())
                if let c = self.current { PlayLog.shared.tick(c, time: self.time, length: self.duration, video: self.videoOn) }
            }
        }
    }

    // MARK: From one song to the next
    // Gapless: near the end of a song the next one (already downloaded) is put in line in the same AVQueuePlayer,
    // which starts it the moment this one ends, so albums whose songs run into each other play straight through.
    // Crossfade (Settings): the next song starts on a second player and the two are faded across.
    private struct Prepared { let index: Int; let id: String; let item: AVPlayerItem; let after: AVPlayerItem }
    private var prepared: Prepared?
    private var shuffleNext: Int?
    private var fadingOut: AVQueuePlayer?
    private var fadeTask: Task<Void, Never>?

    /// The song that plays after this one by itself; nil at the end of the queue or with repeat one.
    private func upcoming() -> Int? {
        guard !queue.isEmpty, !repeatOne else { return nil }
        if shuffle, queue.count > 1 {
            if let n = shuffleNext, queue.indices.contains(n), n != index { return n }
            var n = index; while n == index { n = Int.random(in: 0..<queue.count) }
            shuffleNext = n; return n
        }
        if index + 1 < queue.count { return index + 1 }
        return repeatAll ? 0 : nil
    }
    // MARK: Mix
    /// The playlist being played; its songs are mixed into each other when it has Mix on.
    private(set) var mixFrom: String? = UserDefaults.standard.string(forKey: "mixFrom") { didSet { UserDefaults.standard.set(mixFrom, forKey: "mixFrom") } }
    var mixing: Playlist? { mixFrom.flatMap { id in Library.shared.playlists.first { $0.id == id && $0.mix == true } } }
    private var mixTask: Task<Void, Never>?
    private var mixWaiting: AVQueuePlayer?
<<<<<<< HEAD
=======
    private var mixTried = ""       // these two songs: one attempt, never again and again over the music
>>>>>>> main
    /// The next song waits on a second player, its first beat ready, and is started by the clock the sound runs on:
    /// the two songs' beats fall together to a few thousandths of a second.
    private func startMix(_ p: Prepared, _ plan: MixPlan) {
        guard mixTask == nil, let old = player.currentItem else { return }
<<<<<<< HEAD
        prepared = nil
        let next = AVQueuePlayer(playerItem: p.item)
        next.automaticallyWaitsToMinimizeStalling = false; next.actionAtItemEnd = .pause; next.volume = 0
        if plan.rate != 1 { p.item.audioTimePitchAlgorithm = .spectral }     // faster or slower, never higher or lower
        mixWaiting = next
        mixTask = Task { [weak self] in
            for _ in 0..<40 where p.item.status == .unknown { try? await Task.sleep(nanoseconds: 50_000_000) }
            guard let self, !Task.isCancelled, p.item.status == .readyToPlay else { self?.mixWaiting = nil; self?.mixTask = nil; return }
            _ = await next.seek(to: CMTime(seconds: plan.inAt, preferredTimescale: 44100), toleranceBefore: .zero, toleranceAfter: .zero)
            _ = await next.preroll(atRate: Float(plan.rate))
=======
        prepared = nil; mixTried = queue[index].id + p.id
        // It may already be lined up behind this song (the plan came later), and a song can only be in one player at a time.
        var fresh = p.item
        if player.items().contains(where: { $0 === fresh }) { player.remove(fresh); player.actionAtItemEnd = .pause; fresh = fileItem(Library.shared.fileURL(p.id), ids: [p.id]) }
        let item = fresh
        let next = AVQueuePlayer(playerItem: item)
        next.automaticallyWaitsToMinimizeStalling = false; next.actionAtItemEnd = .pause; next.volume = 0
        mixWaiting = next
        mixTask = Task { [weak self] in
            for _ in 0..<40 where item.status == .unknown { try? await Task.sleep(nanoseconds: 50_000_000) }
            guard let self, !Task.isCancelled, item.status == .readyToPlay else { Backend.shared.addLog("mix: next song not ready"); self?.mixWaiting = nil; self?.mixTask = nil; return }
            _ = await next.seek(to: CMTime(seconds: plan.inAt, preferredTimescale: 44100), toleranceBefore: .zero, toleranceAfter: .zero)
            _ = await next.preroll(atRate: 1)
>>>>>>> main
            guard !Task.isCancelled, self.isPlaying, self.player.currentItem === old, let base = old.timebase else { self.mixWaiting = nil; self.mixTask = nil; return }
            let clock = CMClockGetHostTimeClock(), now = CMClockGetTime(clock).seconds, at = CMTimebaseGetTime(base).seconds
            var wait = plan.outAt - at
            while wait < 0.08 { wait += max(0.05, plan.step) }          // too late for that beat: the next one
<<<<<<< HEAD
            next.setRate(Float(plan.rate), time: .invalid, atHostTime: CMTime(seconds: now + wait, preferredTimescale: 1_000_000))
=======
            next.setRate(1, time: .invalid, atHostTime: CMTime(seconds: now + wait, preferredTimescale: 1_000_000))
>>>>>>> main
            try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
            guard !Task.isCancelled, self.isPlaying, self.player.currentItem === old, self.queue.indices.contains(p.index), self.queue[p.index].id == p.id else { next.pause(); self.mixWaiting = nil; self.mixTask = nil; return }
            let before = self.player
            self.mixWaiting = nil; self.mixTask = nil
            self.attach(next); self.fadingOut = before
            self.moveTo(p.index); self.time = plan.inAt
            Backend.shared.addLog("mix: \(plan.words) → \(p.id)")
            let steps = max(2, Int(plan.secs * 25))
            self.fadeTask = Task { [weak self] in
                for i in 1...steps {
                    try? await Task.sleep(nanoseconds: 40_000_000)
                    guard let self, !Task.isCancelled else { return }
                    let v = plan.levels(Double(i) / Double(steps)); before.volume = v.old; self.player.volume = v.new
                }
                self?.finishFade()
            }
<<<<<<< HEAD
            // Back to its own speed afterwards, too slowly to notice.
            guard plan.rate != 1 else { return }
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64((plan.secs + 0.5) * 1e9))
                for i in 1...12 {
                    guard let self, self.player === next, self.isPlaying, next.rate > 0 else { return }
                    next.rate = Float(plan.rate + (1 - plan.rate) * Double(i) / 12)
                    try? await Task.sleep(nanoseconds: 900_000_000)
                }
            }
=======
>>>>>>> main
        }
    }
    /// The playlist's Video button: every song with a music video shows it.
    @Published var wantVideos = false
    /// Plays the end of one song into the start of the next, to hear the change.
    func hear(_ tracks: [Track], change i: Int, in list: String) {
        guard tracks.indices.contains(i + 1) else { return }
        play(tracks, at: i); mixFrom = list
        Task {
            for _ in 0..<80 { if Library.shared.hasAudio(tracks[i].id), !loading { break }; try? await Task.sleep(nanoseconds: 250_000_000) }
            BeatStore.shared.full(tracks[i].id)
            _ = Library.shared.hasAudio(tracks[i + 1].id) ? nil : Library.shared.job(for: tracks[i + 1].id)
            for _ in 0..<60 { if BeatStore.shared.info[tracks[i].id]?.whole == true { break }; try? await Task.sleep(nanoseconds: 250_000_000) }
            guard current?.id == tracks[i].id, let a = BeatStore.shared.info[tracks[i].id], a.whole else { return }
            for _ in 0..<60 { BeatStore.shared.full(tracks[i + 1].id); if BeatStore.shared.info[tracks[i + 1].id]?.whole == true { break }; try? await Task.sleep(nanoseconds: 250_000_000) }
            let j = Library.shared.playlists.first { $0.id == list }?.join(tracks[i].id, tracks[i + 1].id) ?? .auto
            let at = BeatStore.shared.info[tracks[i + 1].id].flatMap { MixPlan.make(a, $0, j)?.outAt } ?? a.last - 2
            guard current?.id == tracks[i].id else { return }
            seek(max(0, at - 9))
        }
    }

    private func checkTransition() {
        guard mixTask == nil else { return }
        guard isPlaying, !loading, !videoOn, let cur = player.currentItem, let t = current else { return }
        // Once the lined-up song has taken over, the player pauses at the end of a song again (our own end handling).
        if prepared == nil, player.actionAtItemEnd == .advance, player.items().count <= 1, time > 0.5 { player.actionAtItemEnd = .pause }
        if let p = prepared, sleepAtSongEnd || p.after !== cur || upcoming() != p.index || !queue.indices.contains(p.index) || queue[p.index].id != p.id {
            dropPrepared()
        }
        guard fadingOut == nil else { return }
        let itemEnd = cur.duration.seconds
        let end = realLength(t) ?? (itemEnd.isFinite ? itemEnd : 0)
        guard end > 20 else { return }
        let left = end - time
        // Crossfade between every two songs, albums too (as Spotify does); off = gapless.
<<<<<<< HEAD
        // A playlist with Mix on goes by its own plan; without one (a song not listened to yet) it fades.
=======
        // A playlist with Mix on goes by its own plan and never by the Crossfade setting; without a plan (a song not listened to
        // yet) one song simply follows the other.
>>>>>>> main
        let mixed = mixing
        var plan: MixPlan?, plain = false
        if let mixed, let n = upcoming(), queue.indices.contains(n) {
            BeatStore.shared.full(t.id); BeatStore.shared.full(queue[n].id)
            let j = mixed.join(t.id, queue[n].id)
            plain = j == .none
            if let a = BeatStore.shared.info[t.id], let b = BeatStore.shared.info[queue[n].id] { plan = MixPlan.make(a, b, j) }
<<<<<<< HEAD
            if let p = plan, p.outAt > end - 0.2 || p.outAt < time - 1 { plan = nil }
        }
        func fadeFor(_ n: Int) -> Double { plain ? 0 : plan != nil ? 1 : mixed != nil ? max(4, Prefs.shared.crossfade) : Prefs.shared.crossfade }
=======
            if mixTried == t.id + queue[n].id { plan = nil }
            if let p = plan, p.outAt > end - 0.2 || p.outAt < time - 1 { plan = nil }
        }
        func fadeFor(_ n: Int) -> Double { plain ? 0 : plan != nil ? 1 : mixed != nil ? 0 : Prefs.shared.crossfade }
>>>>>>> main
        let early = plan.map { end - $0.outAt + 10 } ?? 0
        if prepared == nil, left > 0.3, left < max(20, Prefs.shared.crossfade + 8, early), !sleepAtSongEnd, let n = upcoming(), queue.indices.contains(n) {
            let next = queue[n]
            guard next.videoType != "video", Library.shared.hasAudio(next.id) else {
                if fadeFor(n) > 0, left <= fadeFor(n) + 1, fadeNote != t.id {
                    fadeNote = t.id
                    Backend.shared.addLog("crossfade: next song \(next.id) not ready (\(next.videoType == "video" ? "a video" : "still downloading")), no fade this time")
                }
                return
            }
            let item = fileItem(Library.shared.fileURL(next.id), ids: [next.id])
            if fadeFor(n) <= 0 {
                player.insert(item, after: cur)
                player.actionAtItemEnd = .advance
            }
            prepared = Prepared(index: n, id: next.id, item: item, after: cur)
        }
<<<<<<< HEAD
        if let p = prepared, let plan { if time >= plan.outAt - 1.6 { startMix(p, plan) }; return }
=======
        if let p = prepared, let plan { if time >= plan.outAt - 6 { startMix(p, plan) }; return }
>>>>>>> main
        if let p = prepared, fadeFor(p.index) > 0, left <= fadeFor(p.index) { startCrossfade(p, over: max(1, left)) }
    }
    private var fadeNote: String?
    /// Safety net: a song standing still at its very end (iOS waiting for audio that will never come) moves on.
    private var stuckAt = -1.0, stuckTicks = 0, stillNote: String?
    private func checkStuck() {
        guard isPlaying, !loading, !videoOn, player.currentItem != nil, duration > 5 else { stuckTicks = 0; return }
        let now = player.currentTime().seconds
        if abs(now - stuckAt) < 0.01 { stuckTicks += 1 } else { stuckTicks = 0; stuckAt = now }
        if stuckTicks == 1, now < duration - 2.5, stillNote != current?.id {
            stillNote = current?.id
            Backend.shared.addLog(String(format: "sound stood still at %.1f (status %d, %@)", now, player.timeControlStatus.rawValue, player.reasonForWaitingToPlay?.rawValue ?? "-"))
        }
        guard stuckTicks >= 3, now >= duration - 2.5 else { return }
        stuckTicks = 0
        Backend.shared.addLog(String(format: "stood still at %.2f of %.2f: next song", now, duration))
        if prepared != nil, fadingOut == nil { adoptPrepared(atEnd: false) } else { trackEnded() }
    }
    private func dropPrepared() {
        guard let p = prepared else { return }
        prepared = nil
        if player.currentItem !== p.item, player.items().contains(where: { $0 === p.item }) { player.remove(p.item) }
        player.actionAtItemEnd = .pause
    }
    /// The song before the lined-up one ended (or was cut at its real length): carry on with the lined-up one.
    private func adoptPrepared(atEnd: Bool) {
        guard let p = prepared else { return }
        prepared = nil
        if atEnd {
            // The song ended by itself: AVQueuePlayer moves on to the lined-up one on its own, sample for sample.
            // Touching the player here (or switching it back to pausing at the end) made it stop and restart: a hiccup.
            Backend.shared.addLog(String(format: "gapless: ended at %.2f of %.2f", time, player.currentItem?.duration.seconds ?? -1))
        } else if player.currentItem !== p.item {
            // Cut at the song's real length (a long silence or video outro after it): move on now.
            if player.items().contains(where: { $0 === p.item }) { player.advanceToNextItem() } else { player.replaceCurrentItem(with: p.item) }
            player.play()
            Backend.shared.addLog(String(format: "gapless: cut at %.2f", time))
        }
        moveTo(p.index)
    }
    private func startCrossfade(_ p: Prepared, over secs: Double) {
        prepared = nil
        let old = player
        let next = AVQueuePlayer(playerItem: p.item)
        next.automaticallyWaitsToMinimizeStalling = false
        next.actionAtItemEnd = .pause
        next.volume = 0
        attach(next)
        fadingOut = old
        next.play()
        moveTo(p.index)
        let steps = max(1, Int(secs * 20))
        fadeTask = Task { [weak self] in
            for i in 1...steps {
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard let self, !Task.isCancelled else { return }
                let x = Double(i) / Double(steps)
                old.volume = Float(cos(x * .pi / 2)); self.player.volume = Float(sin(x * .pi / 2))   // equal loudness all the way across
            }
            self?.finishFade()
        }
        Backend.shared.addLog(String(format: "crossfade %.0fs → %@", secs, p.id))
    }
    private func finishFade() {
<<<<<<< HEAD
=======
        if mixTask != nil { mixTried = "" }      // stopped by you (pause, another song): it may mix after all when it goes on
>>>>>>> main
        mixTask?.cancel(); mixTask = nil; mixWaiting?.pause(); mixWaiting = nil
        fadeTask?.cancel(); fadeTask = nil
        if let o = fadingOut { o.pause(); o.removeAllItems(); fadingOut = nil }
        player.volume = 1
    }
    /// The player already plays song `n`: bring everything else (screens, lock screen, history) up to it.
    private func moveTo(_ n: Int) {
        mixTried = ""
        shuffleNext = nil
        loadTask?.cancel(); soundWatch?.cancel()
        index = n
        guard let t = current else { return }
        streamJob = nil; longId = nil; longSong = nil; streamLoader = nil; retriedId = nil
        time = 0; duration = durations[t.id] ?? Double(t.duration); error = nil; loading = false; isPlaying = true; loadingSince = Date()
        videoOn = false; watching = nil
        remember(t); ShirActivity.shared.onTrackChanged(t); PlayLog.shared.newPlay(t)
        updateNowPlaying()
        songStarted(t)
        prefetchAhead(); fillRadioIfNeeded()
        Backend.shared.addLog("next song without a gap: \(t.id)")
    }
    private func activateAudio() {
        do { try AVAudioSession.sharedInstance().setActive(true) }
        catch { Backend.shared.addLog("audio session refused: \(error.localizedDescription) (\((error as NSError).code))") }
    }
    private var interrupted = false
    private func watchAudioSystem() {
        let nc = NotificationCenter.default, session = AVAudioSession.sharedInstance()
        nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Backend.shared.addLog("iOS reset its audio system: new player")
                let go = self.isPlaying || self.loading, at = self.time
                self.loadTask?.cancel(); self.soundWatch?.cancel()
                self.installPlayer()
                self.isPlaying = false; self.loading = false
                guard let t = self.current else { return }
                self.resumeAt = (t.id, at)
                if go { self.start(again: true) } else { self.updateNowPlaying() }
            }
        }
        // Phone calls, alarms, other apps: show as paused, and carry on afterwards when iOS says to.
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [weak self] n in
            let type = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt ?? 0
            let opts = n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let why = n.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt ?? 0
            MainActor.assumeIsolated {
                guard let self else { return }
                if type == AVAudioSession.InterruptionType.began.rawValue {
                    // The car or headphones going away is not a pause to come back from: stay paused, like Spotify.
                    let gone = why == AVAudioSession.InterruptionReason.routeDisconnected.rawValue
                    if self.isPlaying { self.pause(); self.interrupted = !gone; Backend.shared.addLog("sound interrupted by iOS (\(gone ? "car or headphones disconnected" : "reason \(why)"))") }
                } else if self.interrupted {
                    self.interrupted = false
                    if AVAudioSession.InterruptionOptions(rawValue: opts).contains(.shouldResume) { Backend.shared.addLog("sound carries on after the interruption"); self.resume() }
                }
            }
        }
        // The car, headphones or speaker it was playing through went away: pause, and don't start again by itself.
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { [weak self] n in
            let why = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
            guard why == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.isPlaying || self.loading { Backend.shared.addLog("output went away: paused"); self.pause() }
                self.interrupted = false
            }
        }
    }

    // MARK: No-sound check
    private var soundWatch: Task<Void, Never>?
    private var retriedId: String?
    private var streamJob: DownloadJob?   // the download the current song is streaming from, nil for a saved file
    /// After pressing play: if the song doesn't actually move for 8 s (and its download isn't moving either),
    /// tries once more with a new player, then says so instead of sitting there silently.
    private func watchSound(_ t: Track, _ item: AVPlayerItem, from: Double, since t0: Date) {
        soundWatch?.cancel()
        let job = streamJob
        soundWatch = Task { [weak self] in
            var last = self?.player.currentTime().seconds ?? 0
            var moved = 0, quiet = 0, total = 0, bytes = job?.written ?? 0
            while true {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard let self, !Task.isCancelled, self.current?.id == t.id, self.player.currentItem === item, self.isPlaying else { return }
                let now = self.player.currentTime().seconds, step = now - last
                last = now
                if step > 0.01, step < 1 { moved += 1 }
                if moved >= 3 {
                    Backend.shared.addLog(String(format: "timing \(t.id): sound after %.2fs", Date().timeIntervalSince(t0)))
                    self.retriedId = nil; return
                }
                total += 1; quiet += 1
                if let job, job.written != bytes { bytes = job.written; quiet = 0 }
                guard quiet >= (self.videoOn ? 200 : 80) || total >= (self.longId == t.id ? 50 : 300) else { continue }      // a video needs longer to get going
                self.logPlayerState(t, item, job)
                if quiet >= 80, self.longId != t.id, let job, !job.done { job.fail("download stuck") }   // the retry starts a new one
                self.recover(t, at: from)
                return
            }
        }
    }
    private func recover(_ t: Track, at: Double) {
        installPlayer()
        resumeAt = (t.id, at)
        if longId == t.id {
            Backend.shared.addLog("quick start \(t.id): didn't start, using the normal way")
            noLong.insert(t.id); longId = nil; longSong = nil; streamJob?.gentle = false
            start(again: true); return
        }
        if retriedId != t.id {
            retriedId = t.id
            Backend.shared.addLog("no sound \(t.id): trying again with a new player")
            start(again: true)
        } else {
            retriedId = nil
            Backend.shared.addLog("no sound \(t.id): gave up after the second try")
            isPlaying = false; loading = false; time = at
            error = "No sound – tap play to try again"
            updateNowPlaying(); ShirActivity.shared.onPlayback()
        }
    }
    private func logPlayerState(_ t: Track, _ item: AVPlayerItem, _ job: DownloadJob?) {
        let s = AVAudioSession.sharedInstance()
        Backend.shared.addLog("no sound \(t.id): player \(player.status.rawValue) \(player.error?.localizedDescription ?? "-"), item \(item.status.rawValue) \(item.error?.localizedDescription ?? "-"), "
            + "state \(player.timeControlStatus.rawValue) \(player.reasonForWaitingToPlay?.rawValue ?? "-"), rate \(player.rate), "
            + (job.map { "download \($0.written)/\($0.length)" } ?? "saved file")
            + ", app \(UIApplication.shared.applicationState.rawValue), output \(s.currentRoute.outputs.map(\.portType.rawValue).joined(separator: "+")), other audio \(s.isOtherAudioPlaying)")
    }

    // MARK: Queue control
    /// The station or playlist being played, for Recently Played.
    private(set) var source: PlayedList?, sourceIds = Set<String>()
    private func remember(_ t: Track) {
        let l = source.flatMap { $0.kind == "station" || sourceIds.contains(t.id) ? $0 : nil }
        Library.shared.played(t, from: l)
        Library.shared.addRecent(t)
    }
    func play(_ tracks: [Track], at i: Int = 0, from list: PlayedList? = nil) {
        guard !tracks.isEmpty else { return }
        if Jam.shared.takes(tracks[max(0, min(i, tracks.count - 1))]) { return }      // a guest in a Jam: it goes to the Jam's queue
        source = list ?? PlayedList.of(tracks); sourceIds = source == nil ? [] : Set(tracks.map(\.id))
        queue = tracks; index = max(0, min(i, tracks.count - 1)); radioFor = nil
        mixFrom = source?.kind == "playlist" ? source?.ref : nil
        start()
    }
    func play(_ t: Track) { play([t]) }
    /// Start a queue at a given song and position (used when playback moves here from another device).
    func play(_ tracks: [Track], at i: Int, from t: Double, playing: Bool) {
        guard !tracks.isEmpty else { return }
        source = nil; mixFrom = nil
        queue = tracks; index = max(0, min(i, tracks.count - 1)); radioFor = nil
        if t > 1, let c = current { resumeAt = (c.id, t) }
        start()
        if !playing { Task { try? await Task.sleep(nanoseconds: 1_500_000_000); self.pause() } }
    }
    func playNext(_ t: Track) { if Jam.shared.takes(t, next: true) { return }; if queue.isEmpty { play(t) } else { queue.insert(t, at: index + 1) } }
    func addToQueue(_ t: Track) { if Jam.shared.takes(t) { return }; if queue.isEmpty { play(t) } else { queue.append(t) } }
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
    /// Plays a station: its first songs at once, then the similar artists' mixed in between as soon as they're found.
    func playStation(_ seeds: [Track], artist: String, more: @escaping @MainActor () async -> [Track]) {
        guard !seeds.isEmpty else { return }
        let start = seeds.shuffled(), ids = start.map(\.id)
        shuffle = false; radio = true
        play(start, from: PlayedList(kind: "station", ref: artist, title: "\(artist) & Similar Artists", songs: Array(seeds.prefix(30))))
        Task {
            let found = await more()
            // Still this station? (You may have picked something else meanwhile.)
            guard !found.isEmpty, let cur = current, ids.contains(cur.id), queue.count >= ids.count, Array(queue.prefix(ids.count)).map(\.id) == ids else { return }
            let done = Array(queue.prefix(index + 1)), have = Set(done.map(\.id))
            var own = Array(start.dropFirst(index + 1)), others = found.filter { !have.contains($0.id) && !ids.contains($0.id) }.shuffled(), rest: [Track] = []
            while !own.isEmpty || !others.isEmpty {
                for _ in 0..<2 where !others.isEmpty { rest.append(others.removeFirst()) }
                if !own.isEmpty { rest.append(own.removeFirst()) }
            }
            queue = done + rest
            prefetchAhead()
        }
    }
    func startSongRadio() {
        guard let t = current else { return }
        Task {
            guard let more = try? await Backend.shared.upNext(t.id) else { return }
            let add = more.filter { $0.videoType != "video" && $0.id != t.id && Kosher.shared.ok($0) }.prefix(40)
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

    func next(auto: Bool = false) {
        guard !queue.isEmpty else { return }
        if shuffle, queue.count > 1 {
            var n = shuffleNext ?? index
            if n == index || !queue.indices.contains(n) { n = index; while n == index { n = Int.random(in: 0..<queue.count) } }
            index = n
        } else if index + 1 < queue.count { index += 1 } else if repeatAll { index = 0 } else { return }
        start(auto: auto)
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
        case "resume": outsideResume()
        case "toggle": outsideToggle()
        case "next": next()
        case "prev", "previous": previous()
        case "seek": if let s = posSec { seek(s) }
        case "play", "playTrack":
            let q = (query.isEmpty ? trackId : query).trimmingCharacters(in: .whitespacesAndNewlines)
            guard outsidePlayAllowed else { return }
            if q.isEmpty { resume() } else { Task { await remotePlay(q) } }
        default: break
        }
    }
    /// Admin "play this" (a song name or a link): finds the song and plays it ONLY if it passes the kosher check,
    /// whatever this phone's filter switch is set to. The outcome is reported back to the admin page.
    private func remotePlay(_ text: String) async {
        let w = Kosher.shared.whitelist
        func passes(_ t: Track) -> Bool {
            let named = t.artists.filter { !$0.name.isEmpty }
            return !named.isEmpty && !w.isBlockedSong(t.id) && w.artistsAllowed(named.map(\.name), ids: named.map(\.id)) && Kosher.shared.singing(t.id, t.title, t.album?.name)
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
    func pause() { finishFade(); if loading { loadTask?.cancel(); loading = false }; interrupted = false; soundWatch?.cancel(); player.pause(); isPlaying = false; updateNowPlaying(); saveSession(); ShirActivity.shared.onPlayback() }
    /// Signing out: stops the music and empties the player, so nothing can carry on from the lock screen or the car.
    func stop() {
        loadTask?.cancel(); soundWatch?.cancel()
        interrupted = false; resumeAt = nil; radioFor = nil; sleepAt = nil; sleepAtSongEnd = false
        finishFade(); prepared = nil
        player.pause(); player.removeAllItems()
        queue = []; index = 0; isPlaying = false; loading = false; error = nil; time = 0; duration = 0
        videoOn = false; watching = nil
        UserDefaults.standard.removeObject(forKey: "lastSession")
        updateNowPlaying(); ShirActivity.shared.onPlayback()
    }
    func resume() {
        guard let t = current else { return }
        if loading, Date().timeIntervalSince(loadingSince) < 8 { return }   // already on its way: pressing play again would start it over
        guard let item = player.currentItem, item.status != .failed else {
            if time > 1, resumeAt == nil { resumeAt = (t.id, time) }
            start(); return
        }
        if duration > 5, time >= duration - 1 { seek(0) }   // finished: play it again
        activateAudio()
        player.play(); isPlaying = true; updateNowPlaying(); ShirActivity.shared.onPlayback()
        watchSound(t, item, from: time, since: Date())
    }
    /// `exact`: right there, not at the nearest easy spot before it (for a tapped lyrics line).
    func seek(_ s: Double, exact: Bool = false) {
        let to = CMTime(seconds: s, preferredTimescale: 600)
        if exact { player.seek(to: to, toleranceBefore: .zero, toleranceAfter: .zero) } else { player.seek(to: to) }
        if mixTask != nil { mixTask?.cancel(); mixTask = nil; mixWaiting?.pause(); mixWaiting = nil }      // the next song was about to come in: not any more
<<<<<<< HEAD
        time = s; updateNowPlaying(); ShirActivity.shared.onPlayback() }
=======
        mixTried = ""; time = s; updateNowPlaying(); ShirActivity.shared.onPlayback() }
>>>>>>> main

    private func trackEnded() {
        if sleepAtSongEnd { sleepAtSongEnd = false; pause(); return }
        if let p = prepared, fadingOut == nil, player.items().contains(where: { $0 === p.item }) { adoptPrepared(atEnd: false); return }
        if repeatOne { seek(0); player.play(); if let t = current { PlayLog.shared.newPlay(t) }; return }
        if index + 1 < queue.count || shuffle { next(auto: true) }
        else if repeatAll, !queue.isEmpty { index = 0; start(auto: true) }
        else { isPlaying = false; updateNowPlaying(); ShirActivity.shared.onPlayback() }
    }

    // MARK: Loading
    /// `again`: another try at the same song, so it isn't counted as a new play.
    /// `auto`: started by itself after another song.
    private func start(again: Bool = false, auto: Bool = false) {
        guard let t = current else { return }
        loadTask?.cancel(); soundWatch?.cancel(); interrupted = false
        if !again { retriedId = nil }
        finishFade(); prepared = nil; shuffleNext = nil
        player.pause(); player.removeAllItems(); player.actionAtItemEnd = .pause
        time = 0; duration = durations[t.id] ?? Double(t.duration); error = nil; isPlaying = false; loading = true; loadingSince = Date()
        player.automaticallyWaitsToMinimizeStalling = false
        videoOn = t.videoType == "video" && !auto && watching == t.id && Prefs.shared.musicVideos
        if t.videoType == "video" { if videoOn { startVideo(t, again: again) } else { startSong(for: t, auto: auto) }; return }
        if !again { remember(t); ShirActivity.shared.onTrackChanged(t); PlayLog.shared.newPlay(t) }
        updateNowPlaying()
        songStarted(t)
        let t0 = Date()
        // The car takes over a second to open its sound channel: ask for it now, while the song is still being fetched.
        Task.detached(priority: .userInitiated) { try? AVAudioSession.sharedInstance().setActive(true) }
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let item = try await self.makeItem(t)
                Backend.shared.addLog(String(format: "timing \(t.id): stream ready %.2fs", Date().timeIntervalSince(t0)))
                guard !Task.isCancelled, self.current?.id == t.id else { return }
                self.player.replaceCurrentItem(with: item)
                if let r = self.resumeAt, r.id == t.id, r.t > 1 { self.player.seek(to: CMTime(seconds: r.t, preferredTimescale: 600), completionHandler: { _ in }); self.time = r.t }
                self.resumeAt = nil
                self.activateAudio()
                self.player.play(); self.isPlaying = true; self.loading = false
                self.updateNowPlaying()
                self.watchStream(t, item)
                self.watchSound(t, item, from: self.time, since: t0)
                // Don't let the next songs' downloads compete with this one: wait until it's in (max 4 s).
                Task { @MainActor in
                    for _ in 0..<40 { if Library.shared.hasAudio(t.id) || self.current?.id != t.id { break }; try? await Task.sleep(nanoseconds: 100_000_000) }
                    if self.current?.id == t.id { self.prefetchAhead() }
                }
                self.fillRadioIfNeeded()
            } catch {
                guard !Task.isCancelled, self.current?.id == t.id else { return }
                self.loading = false; self.error = "Couldn't play this song"
                Backend.shared.addLog("play failed \(t.id): \(error.localizedDescription)")
            }
        }
    }

    /// Things looked up once a song is under way: its full album's cover, its music video.
    private func songStarted(_ t: Track) {
        if FullAlbums.known[t.id] == nil, !Uploads.isUpload(t.id), !FullAlbums.checked.contains(t.id), FullAlbums.maybeSingle(t) {
            FullAlbums.checked.insert(t.id)
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard let self, self.current?.id == t.id else { FullAlbums.checked.remove(t.id); return }
                let e = try? await Backend.shared.call("fullAlbum", [t.id, t.title, t.artists.first?.name ?? "", t.artists.first?.id ?? ""], as: FullAlbums.Entry?.self)
                guard let e else { return }
                FullAlbums.remember(t.id, e)
                for i in self.queue.indices where self.queue[i].id == t.id { self.queue[i].album = AlbumRef(id: e.id, name: e.name) }
                self.updateNowPlaying()
            }
        }
        if Prefs.shared.musicVideos {      // is there a music video to switch to? Asked once the song is under way.
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self, self.current?.id == t.id, await self.video(for: t) != nil, self.current?.id == t.id else { return }
                self.videoFor = t.id
                if self.wantVideos, !self.videoOn { self.switchToVideo() }      // the playlist's Video button is on
            }
        }
    }

    private struct VideoLink: Codable { var url: String; var duration: Double }
    private func startVideo(_ t: Track, again: Bool) {
        if !again { remember(t); ShirActivity.shared.onTrackChanged(t); PlayLog.shared.newPlay(t) }
        updateNowPlaying()
        let t0 = Date()
        loadTask = Task { [weak self] in
            let link = try? await Backend.shared.call("videoLink", [t.id], as: VideoLink?.self)
            guard let self, !Task.isCancelled, self.current?.id == t.id else { return }
            guard let link, let url = URL(string: link.url) else { self.noPicture(t, "no link"); return }
            if link.duration > 20 { self.durations[t.id] = link.duration; self.duration = link.duration }
            let item = AVPlayerItem(url: url)
            self.streamJob = nil
            self.player.automaticallyWaitsToMinimizeStalling = true
            self.player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible     // the sound carries on with the screen off
            self.player.replaceCurrentItem(with: item)
            if let r = self.resumeAt, r.id == t.id, r.t > 1 { self.player.seek(to: CMTime(seconds: r.t, preferredTimescale: 600), completionHandler: { _ in }); self.time = r.t }
            self.resumeAt = nil
            self.activateAudio()
            self.player.play(); self.isPlaying = true
            self.updateNowPlaying()
            self.watchSound(t, item, from: self.time, since: t0)
            self.fillRadioIfNeeded()       // songs like it come next
            // The spinner stays until there's a picture; the card takes the video's own shape.
            for _ in 0..<300 {
                if item.status == .failed { self.noPicture(t, item.error?.localizedDescription ?? "failed"); return }
                if item.status == .readyToPlay, item.presentationSize.height > 0 {
                    self.videoAspect = min(2.4, max(0.6, item.presentationSize.width / item.presentationSize.height)); break
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard !Task.isCancelled, self.current?.id == t.id, self.player.currentItem === item else { return }
            }
            self.loading = false
            self.prefetchAhead()
        }
    }
    /// The video can't be shown: play the song instead.
    private func noPicture(_ t: Track, _ why: String) {
        Backend.shared.addLog("video \(t.id): \(why) – playing the song instead")
        watching = nil; resumeAt = (t.id, time); start()
    }
    /// The song list never plays a music video: its studio song takes its place (own cover, title and length). A video
    /// with no studio song is skipped if it came up by itself; if you picked it, its sound plays.
    private func startSong(for v: Track, auto: Bool) {
        updateNowPlaying()
        loadTask = Task { [weak self] in
            let song = await self?.song(for: v)
            guard let self, !Task.isCancelled, self.current?.id == v.id else { return }
            if song == nil && auto {
                self.queue.remove(at: self.index)
                if self.queue.isEmpty { self.stop() } else if self.queue.indices.contains(self.index) { self.start(auto: true) }
                else { self.index = self.queue.count - 1; self.loading = false; self.updateNowPlaying() }
                return
            }
            var s = song ?? v
            if song == nil { s.videoType = "sound" }
            if let r = self.resumeAt, r.id == v.id { self.resumeAt = (s.id, r.t) }
            self.swapped[s.id] = v.id
            self.queue[self.index] = s
            self.start()
        }
    }
    private var songs: [String: Track?] = [:]
    /// The studio song of a music video; nil if there's none or the filter doesn't allow it.
    func song(for v: Track) async -> Track? {
        if let known = songs[v.id] { return known }
        let found: Track?
        do { found = try await Backend.shared.call("songVersion", [v.id, v.title, v.artists.first?.name ?? "", v.artists.first?.id ?? ""], as: Track?.self) } catch { return nil }
        let s = found.flatMap { Kosher.shared.ok($0) ? $0 : nil }
        if let s { Backend.shared.addLog("song version \(v.id) → \(s.id)") }
        songs[v.id] = .some(s)
        return s
    }

    private var streamLoader: StreamLoader?
    private var longSong: LongSong?
    private var longId: String?                  // the song playing that way now
    /// For Sing: the file of the song that's playing while it downloads, once it's all there (at full speed from now on).
    func fileOnceDownloaded() async throws -> URL {
        guard let t = current, longId == t.id else { throw CancellationError() }
        let j = streamJob ?? Library.shared.job(for: t.id)
        j.gentle = false
        return try await j.finished()
    }
    func item(from file: URL) -> AVPlayerItem { fileItem(file, ids: current.map { [$0.id] } ?? []) }
    /// Goes on with `item` (the song's own file) from the same spot. False if another song is playing by now.
    func carryOn(with item: AVPlayerItem, insteadOf old: AVPlayerItem) async -> Bool {
        guard player.currentItem === old, let t = current, longId == t.id else { return false }
        dropPrepared()
        longId = nil; longSong = nil; streamJob = nil
        player.automaticallyWaitsToMinimizeStalling = false
        let at = player.currentTime()
        player.replaceCurrentItem(with: item)
        await player.seek(to: at, toleranceBefore: .zero, toleranceAfter: .zero)
        if isPlaying { player.play() }
        return player.currentItem === item
    }
    private var noLong = Set<String>()           // songs it didn't work for: the normal way

    /// Safety net: if streaming fails, play the finished download from where it stopped.
    private func watchStream(_ t: Track, _ item: AVPlayerItem) {
        Task {
            for _ in 0..<120 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard current?.id == t.id, player.currentItem === item else { return }
                if item.status == .failed {
                    Backend.shared.addLog("stream failed, using file: \(item.error?.localizedDescription ?? "")")
                    if longId == t.id { recover(t, at: time); return }
                    loading = true
                    guard let url = try? await Library.shared.job(for: t.id).finished(), current?.id == t.id else {
                        if current?.id == t.id, player.currentItem === item { recover(t, at: time) }
                        return
                    }
                    guard player.currentItem === item else { return }   // already being retried
                    let at = time, file = fileItem(url, ids: [t.id])
                    streamJob = nil
                    player.replaceCurrentItem(with: file)
                    if at > 1 { player.seek(to: CMTime(seconds: at, preferredTimescale: 600), completionHandler: { _ in }) }
                    player.play(); isPlaying = true; loading = false
                    watchSound(t, file, from: at, since: Date())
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
    private func makeItem(_ t0: Track) async throws -> AVPlayerItem {
        let lib = Library.shared
        let t = t0
        streamJob = nil; longId = nil; longSong = nil
        if lib.hasAudio(t.id) {
            let url = lib.fileURL(t.id)
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            let item = fileItem(url, ids: [t.id, t0.id])
            if durations[t0.id] == nil && t0.duration <= 20 { fetchTrueLength(t0, audioId: t.id) }
            if current?.id == t0.id, let d = durations[t0.id] { duration = d }
            return item
        }
        var job = lib.job(for: t.id)
        do { try await job.waitStarted() } catch { job = lib.job(for: t.id); try await job.waitStarted() }   // one retry
        if durations[t0.id] == nil && t0.duration <= 20 && job.durationMs <= 0 { fetchTrueLength(t0, audioId: t.id) }
        if job.durationMs > 0, current?.id == t0.id { duration = job.durationMs / 1000; if t0.duration > 20, duration > Double(t0.duration) + 8 { duration = Double(t0.duration) }; durations[t.id] = duration; durations[t0.id] = duration }
        if job.done { return fileItem(lib.fileURL(t.id), ids: [t.id, t0.id]) }
        if job.length > LongSong.from, job.written < job.length / 2, !noLong.contains(t0.id), current?.id == t0.id,
           let link = job.link, let head = job.head, let long = LongSong.make(head, link, length: job.length) {
            longSong = long.loader; longId = t0.id; streamJob = job; job.gentle = true
            player.automaticallyWaitsToMinimizeStalling = true
            if let d = LongSong.length(head), d > 1 { durations[t.id] = d; durations[t0.id] = d; if current?.id == t0.id { duration = d } }
            Backend.shared.addLog("quick start \(t0.id): playing before it's downloaded")
            return long.item
        }
        let loader = StreamLoader(job: job)
        streamLoader = loader
        if current?.id == t0.id { streamJob = job }
        let item = AVPlayerItem(asset: loader.asset())
        if let head = job.head, let d = LongSong.length(head), d > 1 { item.forwardPlaybackEndTime = CMTime(seconds: d, preferredTimescale: 1000); durations[t.id] = d; durations[t0.id] = d }
        return item
    }
    /// A saved song, made to end exactly where its audio ends.
    private func fileItem(_ url: URL, ids: [String]) -> AVPlayerItem {
        let item = AVPlayerItem(url: url)
        if let d = LongSong.length(file: url), d > 1 {
            item.forwardPlaybackEndTime = CMTime(seconds: d, preferredTimescale: 1000)
            for id in ids { durations[id] = d }
        }
        return item
    }

    /// Fetches the next two songs in the background so skipping is instant.
    private func prefetchAhead() {
        for t in queue.dropFirst(index + 1).prefix(2) {
            Task {
                var id = t.id
                if t.videoType == "video" {
                    guard let s = await song(for: t) else { return }
                    if let i = queue.firstIndex(where: { $0.id == t.id }), i != index { swapped[s.id] = t.id; queue[i] = s }
                    id = s.id
                }
                if !Library.shared.hasAudio(id) { _ = Library.shared.job(for: id) }
            }
        }
    }

    /// When near the end of the queue, adds kosher "up next" songs (like YouTube Music radio).
    private func fillRadioIfNeeded() {
        guard radio, !repeatAll, let t = current, index >= queue.count - 2, radioFor != t.id else { return }   // repeat all loops the queue instead
        radioFor = t.id
        Task {
            let seed = t.videoType == "video" ? await song(for: t)?.id ?? t.id : t.id
            guard let more = try? await Backend.shared.upNext(seed), !queue.isEmpty else { return }
            let have = Set(queue.map(\.id))
            let add = more.filter { $0.videoType != "video" && !have.contains($0.id) && Kosher.shared.ok($0) }.prefix(20)
            queue.append(contentsOf: add)
            prefetchAhead()
        }
    }

    // MARK: Lock screen
    private var nowSubs = Set<AnyCancellable>()
    /// Square artwork: the Watch and the Lock Screen fill a square with it, so a 16:9 video picture would be stretched or cut badly.
    private static func square(_ img: UIImage) -> UIImage {
        let w = img.size.width, h = img.size.height
        guard w > 0, h > 0, abs(w - h) > 2 else { return img }
        let side = min(w, h), f = UIGraphicsImageRendererFormat(); f.scale = img.scale
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: f).image { _ in
            img.draw(at: CGPoint(x: (side - w) / 2, y: (side - h) / 2))
        }
    }
    private func updateNowPlaying() {
        guard let t = current else { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil; return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: t.title,
            MPMediaItemPropertyArtist: t.artistLine,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: time,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackQueueIndex: index,
            MPNowPlayingInfoPropertyPlaybackQueueCount: queue.count,
        ]
        let c = MPRemoteCommandCenter.shared()
        c.likeCommand.isActive = Library.shared.isLiked(t)
        c.changeShuffleModeCommand.currentShuffleType = shuffle ? .items : .off
        c.changeRepeatModeCommand.currentRepeatType = repeatOne ? .one : repeatAll ? .all : .off
        if let a = t.album?.name, !a.isEmpty { info[MPMediaItemPropertyAlbumTitle] = a }
        if let img = artCache[t.id] {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        } else if let u = artURL(t.art) {
            Task {
                if let img = await ImageStore.shared.load(u) {
                    self.artCache[t.id] = Self.square(img)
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
    /// The id of the row you picked, when a different version of it plays (the studio song of a music video).
    @Published private(set) var picked: String?
    func set(_ v: String?, picked p: String? = nil) { if v != id { id = v }; if p != picked { picked = p } }
    /// Whether a list row is the song playing now (green, like Spotify).
    func playing(_ rowId: String) -> Bool { rowId == id || (picked != nil && rowId == picked) }
}
