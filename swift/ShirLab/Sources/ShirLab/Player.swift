import Foundation
import AVFoundation
import MediaPlayer
import UIKit
import Combine

@MainActor
final class Player: ObservableObject {
    static let shared = Player()
    @Published var queue: [Track] = [] { didSet { if !reordering { fresh() } } }
    private func fresh() { NowID.shared.set(current?.id, picked: current.flatMap { swapped[$0.id] }) }
    private var reordering = false       // the queue and the index change together; the song playing stays the same
    @Published var index = 0 { didSet { if !reordering { fresh() } } }
    /// Song played in place of a music video → the video's id in the list, so that row shows as playing too.
    var swapped: [String: String] = [:]
    @Published var isPlaying = false
    @Published var loading = false
    let clock = PlayClock()           // the position ticks four times a second; only progress bars watch it
    var time: Double { get { clock.time } set { clock.time = newValue } }
    @Published var duration: Double = 0
    @Published var error: String?
    @Published var shuffle = false { didSet { if Jam.shared.code != nil, !taking { if shuffle { Jam.shared.settleShuffle() }; return }; if away != nil, !taking, shuffle != oldValue { Connect.shared.tell("shuffle", time: shuffle ? 1 : 0) }; if away == nil, !taking, !mixed, shuffle != oldValue { if shuffle { mixUp() } else { sortOut() } } } }
    @Published var repeatOne = false
    @Published var repeatAll = false   // play the whole queue again from the top

    // MARK: Another device is playing (your Watch, another phone)
    /// Then this player shows exactly what plays there, and every button works on it: one player, wherever the sound comes out.
    struct Away: Equatable { var id: String, name: String, icon: String }
    @Published private(set) var away: Away?
    private var taking = false                     // the change comes from the other device, it needn't be told
    private var awayClock: Task<Void, Never>?
    /// The sound comes out of this phone.
    var here: Bool { away == nil && (isPlaying || loading) }
    /// Shows what `d` plays; nil: nobody else plays any more. The song then stays, paused, and play carries on from there on this phone.
    func mirror(_ d: Connect.Device?) {
        if Jam.shared.guest { return }          // the player is the Jam's
        guard let d, let s = d.state, let t = s.current, !here else {
            guard away != nil, d == nil || here else { return }
            leaveAway(); isPlaying = false
            if let t = current, time > 1 { resumeAt = (t.id, time) }
            updateNowPlaying(); saveSession(); ShirWidgetStore.save()
            return
        }
        show(s, t, on: Away(id: d.id, name: d.name, icon: deviceIcon(d)))
    }
    static let jam = "jam"
    /// The Jam's song, as this player's own; the sound comes out of the host's phone. nil: nothing plays there yet.
    func mirrorJam(_ s: Connect.PlayState?, name: String) {
        let on = Away(id: Self.jam, name: name, icon: "person.2.wave.2.fill"), wasInterrupted = interrupted
        if let s, let t = s.current { show(s, t, on: on) }
        else { if away == nil { silence() }; away = on; queue = []; index = 0; isPlaying = false; time = 0; duration = 0; ShirWidgetStore.save() }
        interrupted = wasInterrupted; updateNowPlaying()
    }
    /// Your own song and queue, put aside while you're a guest in a Jam.
    private var own: (queue: [Track], index: Int, time: Double, duration: Double, radio: Bool, again: (Bool, Bool), from: String?)?
    func keepOwn() {
        if isPlaying || loading { pause() }
        saveSession(); own = (queue, index, time, duration, radio, (repeatOne, repeatAll), mixFrom)
    }
    func backToOwn() {
        silence(); leaveAway(); isPlaying = false
        let o = own; own = nil
        taking = true; defer { taking = false }
        queue = o?.queue ?? []; index = o?.index ?? 0; time = o?.time ?? 0; duration = o?.duration ?? 0; radio = o?.radio ?? true
        repeatOne = o?.again.0 ?? false; repeatAll = o?.again.1 ?? false; mixFrom = o?.from
        if let t = current, time > 1 { resumeAt = (t.id, time) }
        updateNowPlaying(); ShirWidgetStore.save(); Connect.shared.playbackChanged()
    }
    private func silence() {
        loadTask?.cancel(); soundWatch?.cancel(); finishFade(); prepared = nil; interrupted = false
        player.pause(); player.removeAllItems(); resumeAt = nil; source = nil; mixFrom = nil; radioFor = nil; videoOn = false; watching = nil; error = nil; loading = false
    }
    /// Playing along with a Jam: its queue around the song that's playing, without touching the sound.
    func line(up q: [Track], _ i: Int) {
        guard let c = current, q.indices.contains(i) else { return }
        var q = q; q[i] = c
        if q.map(\.id) != queue.map(\.id) { queue = q; if index != i { index = i }; prefetchAhead() } else if index != i { index = i }
    }
    /// The id a song has in the list it came from (a video's song has another one).
    func listed(_ t: Track?) -> String? { t.map { swapped[$0.id] ?? $0.id } }
    /// The exact position, straight from the player (`time` is up to a quarter of a second old).
    var heard: Double {
        guard away == nil, !loading, !clipOver, let item = player.currentItem else { return time }
        let s = player.currentTime().seconds; guard s.isFinite else { return time }
        return max(0, slid.flatMap { $0.item === item ? $0.show(s - $0.by) : nil } ?? s)
    }
    func insertInQueue(_ t: Track, at i: Int) { queue.insert(t, at: max(0, min(i, queue.count))); queueChanged(); prefetchAhead() }
    /// Everything after the song playing, in another order.
    func setUpcoming(_ l: [Track]) { queue = Array(queue.prefix(index + 1)) + l; queueChanged(); prefetchAhead() }

    private func show(_ s: Connect.PlayState, _ t: Track, on new: Away) {
        taking = true; defer { taking = false }
        if away == nil { silence() }
        if away != new { away = new }
        if queue.map(\.id) != s.queue.map(\.id) { queue = s.queue }
        if index != s.index { index = s.index }
        let long = durations[t.id] ?? (s.duration > 0 ? s.duration : Double(t.duration)); if abs(duration - long) > 0.5 { duration = long }
        if isPlaying != s.isPlaying { isPlaying = s.isPlaying }
        if let v = s.shuffle, v != shuffle { shuffle = v }
        if let r = s.again { if repeatOne != (r == 2) { repeatOne = r == 2 }; if repeatAll != (r == 1) { repeatAll = r == 1 } }
        if abs(time - s.liveTime) > 1.2 || !s.isPlaying { time = s.liveTime }
        if new.id != Self.jam { Sing.shared.mirror(s, there: true) }
        ShirWidgetStore.save()
        if awayClock == nil {
            awayClock = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    guard let self, self.away != nil, !Task.isCancelled else { return }
                    if self.isPlaying { if self.away?.id == Self.jam { self.time = Jam.shared.liveTime } else if let s = Connect.shared.remote?.state { self.time = s.liveTime } }
                }
            }
        }
    }
    private func leaveAway() { awayClock?.cancel(); awayClock = nil; if away != nil { away = nil; Sing.shared.mirror(nil, there: false) } }
    /// The queue was changed here while it plays there.
    private func queueChanged() { Jam.shared.changed(); if away != nil { Connect.shared.tellQueue(queue, index, time: time, playing: isPlaying, duration: duration) } }
    /// The repeat button: off → repeat all → repeat this song → off (like Spotify).
    func cycleRepeat() {
        if Jam.shared.steers { Jam.shared.tell("repeat", time: repeatOne ? 0 : repeatAll ? 2 : 1); return }
        if repeatOne { repeatOne = false; repeatAll = false }
        else if repeatAll { repeatAll = false; repeatOne = true }
        else { repeatAll = true }
        Jam.shared.changed()
        if away != nil { Connect.shared.tell("repeat", time: repeatOne ? 2 : repeatAll ? 1 : 0) }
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
        if Jam.shared.steers { Jam.shared.note = "Videos can't be played in a Jam"; return }
        // "Official Audio": there's nothing to watch, so it plays as the song it is.
        if t.isAudioUpload { play([t.asSong]); NotificationCenter.default.post(name: .init("shirOpenPlayer"), object: nil); return }
        if current?.id == t.id, videoOn { if !isPlaying { resume() } }
        else { watching = t.id; queue = [t]; index = 0; radioFor = nil; videoAspect = 16 / 9; start() }
        NotificationCenter.default.post(name: .init("shirOpenPlayer"), object: nil)
    }
    /// From the song to its music video, at the same spot. The queue stays as it is, and Switch to song comes back to this song.
    func switchToVideo() {
        guard !videoOn, away == nil, !Jam.shared.guest, let t = current, t.videoType != "video", Prefs.shared.musicVideos else { return }
        let at = time
        Task { [weak self] in
            guard let self, let v = await self.video(for: t), self.current?.id == t.id else { return }
            self.keepMatch(v.id, t)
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
        if Updater.shared.required != nil { return false }
        if Date().timeIntervalSince(launchedAt) < 6 { Backend.shared.addLog("ignored an outside play just after opening"); return false }
        return true
    }
    func outsideResume() { if outsidePlayAllowed { resume() } }
    /// Play or pause from the Lock Screen or headphones.
    func pressed(_ on: Bool) { if Jam.shared.steers { Jam.shared.press(on) } else if on { outsideResume() } else { pause() } }
    func outsideToggle() { if Jam.shared.steers { Jam.shared.press(!isPlaying); return };  if isPlaying { pause() } else { outsideResume() } }
    private var loadingSince = Date.distantPast
    private struct Saved: Codable { var queue: [Track]; var index: Int; var time: Double; var duration: Double }
    func saveSession() {
        guard !queue.isEmpty, !Jam.shared.guest else { return }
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
        c.playCommand.addTarget { [weak self] _ in self?.pressed(true); return .success }
        c.pauseCommand.addTarget { [weak self] _ in self?.pressed(false); return .success }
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
        finishFade(); prepared = nil; spare = nil; slid = nil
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
                if self.clipOver { return }      // silent by now; startMix keeps the time
                self.time = !t.seconds.isFinite ? 0 : self.slid.flatMap { $0.item === self.player.currentItem ? $0.show(t.seconds - $0.by) : nil } ?? t.seconds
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
    // MARK: Shuffle
    // Shuffle puts the queue itself in another order (Shuffle.swift) and it's played from top to bottom: every song once, what
    // Up Next shows is what comes, and going back goes back. Picking a song at random each time, as before, repeated songs.
    private var ordered: [Track]?            // the queue as it was, for turning shuffle off
    private var mixed = false                // the songs come already shuffled
    static func shuffled(_ l: [Track], after: [Track] = []) -> [Track] { Shuffle.order(l.map(\.card), after: after.suffix(3).map(\.card), heard: Library.shared.recent.map(\.id)).map { l[$0] } }
    /// The Shuffle button of a list.
    func playShuffled(_ l: [Track], from list: PlayedList? = nil) {
        guard !l.isEmpty else { return }
        mixed = true; defer { mixed = false }
        if Jam.shared.code == nil { shuffle = true }
        play(Self.shuffled(l), from: list)
        if away == nil, Jam.shared.code == nil { ordered = l }
    }
    private func reorder(_ q: [Track], _ i: Int) { reordering = true; queue = q; index = i; reordering = false; fresh(); queueChanged(); prefetchAhead() }
    private func mixUp() {
        guard let c = current, queue.count > 1 else { return }
        ordered = queue
        var rest = queue; rest.remove(at: index)
        reorder([c] + Self.shuffled(rest, after: [c]), 0)
    }
    /// Shuffle off: the list's own order again, on from the song playing. Songs added since stay next, removed ones stay out.
    private func sortOut() {
        guard let o = ordered, let c = current else { ordered = nil; return }
        ordered = nil
        let here = Set(queue.map(\.id)), was = Set(o.map(\.id)), key = swapped[c.id] ?? c.id
        var q = o.filter { here.contains($0.id) || $0.id == key }
        let added = queue.dropFirst(index + 1).filter { !was.contains($0.id) }
        guard let i = q.firstIndex(where: { $0.id == c.id || $0.id == key }) else { return }
        q[i] = c; q.insert(contentsOf: added, at: i + 1)
        reorder(q, i)
    }
    /// Repeat all with shuffle: another order each time round, the last songs of this one not first.
    private func newRound() {
        guard shuffle, index == 0, queue.count > 2, let c = current else { return }
        reorder([c] + Self.shuffled(Array(queue.dropFirst()), after: queue.suffix(2) + [c]), 0)
    }
    private var fadingOut: AVQueuePlayer?
    private var fadeTask: Task<Void, Never>?

    /// The song that plays after this one by itself; nil at the end of the queue or with repeat one.
    private func upcoming() -> Int? {
        guard !queue.isEmpty, !repeatOne else { return nil }
        if index + 1 < queue.count { return index + 1 }
        return repeatAll ? 0 : nil
    }
    // MARK: Mix
    /// The playlist being played; its songs are mixed into each other when it has Mix on.
    private(set) var mixFrom: String? = UserDefaults.standard.string(forKey: "mixFrom") { didSet { UserDefaults.standard.set(mixFrom, forKey: "mixFrom") } }
    var mixing: Playlist? { mixFrom.flatMap { id in Library.shared.playlists.first { $0.id == id && $0.mix == true } } }
    private var mixTask: Task<Void, Never>?
    private var mixTried = ""       // these two songs: one attempt, never again and again over the music
    /// The change, already worked out (MixRender), begins with a moment of the first song exactly as it is, so going over to it can't
    /// be heard. The rest of the next song follows in the same file, on the same player: nothing is handed over once the change is
    /// done. Going back to the song's own file there made a car (which gets its sound from one player at a time) stop for a second.
    private var clip: AVQueuePlayer?
    private var clipOver = false                    // the change is what's heard, the first song still the one showing
    private var spare: AVQueuePlayer?               // silent since the last change. Kept for the next one: putting a player away can be heard in a car
    /// The song playing comes from a change's file: file time = song time + `by`; from `from` on it's the song as it is.
    private var slid: (item: AVPlayerItem, by: Double, from: Double, show: (Double) -> Double)?
    private var slide: Double { if let x = slid, x.item === player.currentItem { return x.by }; return 0 }
    /// The song's own file again, at the same spot (or `at`): for going back in it, and for Sing.
    func plainSong(at: Double? = nil) {
        guard let x = slid, x.item === player.currentItem, let t = current else { return }
        dropPrepared(); slid = nil
        let item = fileItem(Library.shared.fileURL(t.id), ids: [t.id])
        player.replaceCurrentItem(with: item)
        player.seek(to: CMTime(seconds: at ?? time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        if isPlaying { player.play() }
    }
    private func startMix(_ p: Prepared, _ plan: MixPlan) {
        guard mixTask == nil, let file = plan.file, let old = player.currentItem else { return }
        prepared = nil; mixTried = queue[index].id + p.id
        // It may already be lined up behind this song (the plan came later).
        if player.items().contains(where: { $0 === p.item }) { player.remove(p.item); player.actionAtItemEnd = .pause }
        let c = spare ?? AVQueuePlayer(), item = AVPlayerItem(url: file), t = plan.times, len = t.length, by = slide
        spare = nil; c.removeAllItems(); c.insert(item, after: nil)
        c.automaticallyWaitsToMinimizeStalling = false; c.actionAtItemEnd = .pause; c.volume = 0
        clip = c; clipOver = false; MixRender.shared.use(file)
        mixTask = Task { [weak self] in
            for _ in 0..<60 where item.status == .unknown { try? await Task.sleep(nanoseconds: 50_000_000) }
            guard let self, !Task.isCancelled else { return }
            @MainActor func give(_ why: String) { Backend.shared.addLog("mix: \(why)"); c.pause(); self.clip = nil; self.spare = c; self.mixTask = nil }
            guard item.status == .readyToPlay else { give("not ready"); return }
            _ = await c.preroll(atRate: 1)
            guard !Task.isCancelled else { return }
            guard self.isPlaying, self.player.currentItem === old, let base = old.timebase else { give("the song changed"); return }
            let clock = CMClockGetHostTimeClock(), wait = plan.starts + by - CMTimebaseGetTime(base).seconds
            guard wait > 0.05 else { give("too late"); return }
            let start = CMClockGetTime(clock).seconds + wait        // when the change's own sound begins
            c.setRate(1, time: .invalid, atHostTime: CMTime(seconds: start, preferredTimescale: 1_000_000))
            try? await Task.sleep(nanoseconds: UInt64((wait + 0.35) * 1e9))
            guard !Task.isCancelled else { return }
            guard self.isPlaying, self.player.currentItem === old, let cb = item.timebase, CMTimebaseGetRate(cb) > 0 else { give("didn't start"); return }
            let apart = CMTimebaseGetTime(base).seconds - by - plan.starts - CMTimebaseGetTime(cb).seconds
            let before = self.player
            c.volume = 1; before.volume = 0; self.clipOver = true; self.soundWatch?.cancel()
            Backend.shared.addLog(String(format: "mix: %@ → %@, %.1f s, joined %.1f ms apart", plan.look.preset?.label ?? "Custom", p.id, len, apart * 1000))
            try? await Task.sleep(nanoseconds: 60_000_000)
            guard !Task.isCancelled else { return }
            before.pause()
            // Halfway the next song becomes the one showing. Its player just plays on: nothing about the sound changes any more.
            while true {
                let into = c.currentTime().seconds - MixPlan.lead
                if into >= len / 2 { break }
                self.time = max(0, t.outAt + max(0, into) / len * t.beats * t.stepA + min(0, into))
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard !Task.isCancelled else { return }
            }
            guard self.queue.indices.contains(p.index), self.queue[p.index].id == p.id else { self.leaveClip(); self.player.play(); return }     // the queue was changed meanwhile
            let shift = MixPlan.lead + len - t.inEnd
            self.slid = (item, shift, t.inEnd, { s in s >= t.inEnd ? s : max(0, t.inAt + (1 - (t.inEnd - s) / len) * (t.inEnd - t.inAt)) })
            self.clip = nil; self.clipOver = false; self.mixTask = nil; self.spare = before
            self.attach(c); self.moveTo(p.index)
            if let x = self.slid { self.time = x.show(c.currentTime().seconds - shift); self.updateNowPlaying() }
            if Sing.shared.on { self.plainSong() }
            self.watchHandover(c, p.id, len / 2)
        }
    }
    /// For the log: whether the sound really kept going, from the middle of the change until well into the song.
    private func watchHandover(_ n: AVQueuePlayer, _ id: String, _ left: Double) {
        Task { [weak self] in
            let item = n.currentItem
            var last = n.currentTime().seconds, still = 0.0, at = CACurrentMediaTime(), said = false
            let from = at
            func out() -> String { AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue).joined(separator: "+") }
            while at - from < left + 12 {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard let self, self.player === n, n.currentItem === item, self.isPlaying, self.current?.id == id else { return }
                let now = n.currentTime().seconds, t = CACurrentMediaTime(), lost = (t - at) - (now - last)
                if lost > 0.08, !said { said = true; Backend.shared.addLog(String(format: "mix: %@ stood still %.1f s after the change (%@)", id, t - from - left, out())) }
                still += max(0, lost); last = now; at = t
            }
            Backend.shared.addLog(String(format: "mix: %@ played on after the change, %.2f s lost (%@)", id, still, out()))
        }
    }
    /// Pause, seek or another song in the first half of a change: the first song carries on by itself from that spot.
    private func leaveClip() {
        guard clip != nil || mixTask != nil else { return }
        mixTask?.cancel(); mixTask = nil
        if let c = clip { c.pause(); clip = nil; spare = c }
        if clipOver { player.pause(); player.seek(to: CMTime(seconds: time + slide, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }
        clipOver = false; player.volume = 1
    }
    /// The playlist's Video button: every song with a music video shows it.
    @Published var wantVideos = false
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
        // A playlist with Mix on goes by its own plan and never by the Crossfade setting; without a plan (a song not listened to
        // yet) one song simply follows the other.
        let mixed = mixing
        var plan: MixPlan?, plain = false
        if let mixed, let n = upcoming(), queue.indices.contains(n) {
            let nid = queue[n].id, own = mixed.join(swapped[t.id] ?? t.id, swapped[nid] ?? nid)      // in the playlist it may still be the video
            plain = own?.off == true
            // Sing works on the songs themselves, not on a change made beforehand: with it on, one song follows the other.
            if !plain, !Sing.shared.on, left < 100, mixTried != t.id + nid {
                BeatStore.shared.full(t.id); BeatStore.shared.full(nid)
                if let a = BeatStore.shared.info[t.id], let b = BeatStore.shared.info[nid], a.whole, b.whole, let wa = BeatStore.shared.wave(t.id), let wb = BeatStore.shared.wave(nid) {
                    let look = own ?? MixLook.auto(a, b, wa, wb)
                    if let at = MixTimes.place(a, b, wa, wb, look), at.outAt < end - 0.2, at.outAt - MixPlan.lead > time + 1 {
                        plan = MixPlan(times: at, look: look, file: MixRender.shared.file(t.id, nid, at, look))
                    }
                }
            }
        }
        func fadeFor(_ n: Int) -> Double { plain ? 0 : plan != nil ? 1 : mixed != nil ? 0 : Prefs.shared.crossfade }
        let early = plan.map { end - $0.starts + 10 } ?? 0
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
        if let p = prepared, let plan { if time >= plan.starts - 6, plan.file != nil { startMix(p, plan) }; return }
        // It was lined up for a change that isn't coming (not ready in time): one simply follows the other.
        if let p = prepared, mixed != nil, player.items().count == 1, let now = player.currentItem { player.insert(p.item, after: now); player.actionAtItemEnd = .advance }
        if let p = prepared, fadeFor(p.index) > 0, left <= fadeFor(p.index) { startCrossfade(p, over: max(1, left)) }
    }
    private var fadeNote: String?
    /// Safety net: a song standing still at its very end (iOS waiting for audio that will never come) moves on.
    private var stuckAt = -1.0, stuckTicks = 0, stillNote: String?
    private func checkStuck() {
        guard isPlaying, away == nil, !loading, !videoOn, clip == nil, player.currentItem != nil, duration > 5 else { stuckTicks = 0; return }
        let now = player.currentTime().seconds - slide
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
        if mixTask != nil { mixTried = "" }      // stopped by you (pause, another song): it may mix after all when it goes on
        leaveClip()
        fadeTask?.cancel(); fadeTask = nil
        if let o = fadingOut { o.pause(); o.removeAllItems(); fadingOut = nil }
        player.volume = 1
    }
    /// The player already plays song `n`: bring everything else (screens, lock screen, history) up to it.
    private func moveTo(_ n: Int) {
        mixTried = ""
        loadTask?.cancel(); soundWatch?.cancel()
        let round = n == 0 && index == queue.count - 1; index = n; if round { newRound() }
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
                guard self.away == nil else { self.installPlayer(); return }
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
                    if self.isPlaying, self.away == nil { self.pause(); self.interrupted = !gone; Backend.shared.addLog("sound interrupted by iOS (\(gone ? "car or headphones disconnected" : "reason \(why)"))") }
                } else if self.interrupted {
                    self.interrupted = false
                    if AVAudioSession.InterruptionOptions(rawValue: opts).contains(.shouldResume) { Backend.shared.addLog("sound carries on after the interruption"); Connect.shared.goingOn = true; self.resume(); Connect.shared.goingOn = false }
                }
            }
        }
        // The car, headphones or speaker it was playing through went away: pause, and don't start again by itself.
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { [weak self] n in
            let why = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
            guard why == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            MainActor.assumeIsolated {
                guard let self, self.away == nil else { return }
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
        if Jam.shared.steers { Jam.shared.play(tracks, at: i); return }      // a guest in a Jam: it plays there
        // With shuffle on, the song you tapped plays first and the rest follows shuffled.
        let whole = tracks; var tracks = tracks, i = max(0, min(i, tracks.count - 1))
        if shuffle, !mixed, tracks.count > 1 { let c = tracks.remove(at: i); tracks = [c] + Self.shuffled(tracks, after: [c]); i = 0 }
        // Another of your devices has the music: a song you pick here plays there, until you choose this phone (as in Spotify).
        if away != nil, !carConnected {
            queue = tracks; index = max(0, min(i, tracks.count - 1)); time = 0; isPlaying = true; duration = Double(tracks[index].duration)
            Connect.shared.tellQueue(queue, index, time: 0, playing: true, duration: duration, take: true); return
        }
        let picked = Jam.shared.picked()            // songs people added to a Jam stay next, whatever the host puts on
        source = list ?? PlayedList.of(whole); sourceIds = source == nil ? [] : Set(tracks.map(\.id))
        ordered = shuffle ? whole : nil
        queue = tracks; index = max(0, min(i, tracks.count - 1)); radioFor = nil
        if !picked.isEmpty { let c = current?.id; queue.insert(contentsOf: picked.filter { $0.id != c }, at: index + 1) }
        mixFrom = source?.kind == "playlist" ? source?.ref : nil
        start()
    }
    func play(_ t: Track) { play([t]) }
    /// Start a queue at a given song and position (used when playback moves here from another device).
    func play(_ tracks: [Track], at i: Int, from t: Double, playing: Bool) {
        guard !tracks.isEmpty else { return }
        source = nil; mixFrom = nil; ordered = nil
        queue = tracks; index = max(0, min(i, tracks.count - 1)); radioFor = nil
        if t > 1, let c = current { resumeAt = (c.id, t) }
        start()
        if !playing { Task { try? await Task.sleep(nanoseconds: 1_500_000_000); self.pause() } }
    }
    func playNext(_ t: Track) { if Jam.shared.code != nil, !queue.isEmpty || Jam.shared.guest { Jam.shared.add(t, next: true); return }; if queue.isEmpty { play(t) } else { queue.insert(t, at: index + 1); queueChanged() } }
    func addToQueue(_ t: Track) { if Jam.shared.code != nil, !queue.isEmpty || Jam.shared.guest { Jam.shared.add(t); return }; if queue.isEmpty { play(t) } else { queue.append(t); queueChanged() } }
    func jump(to i: Int) {
        guard queue.indices.contains(i) else { return }
        if Jam.shared.steers { Jam.shared.tell("jump", id: listed(queue[i])); return }
        if away != nil { let t = queue[i]; time = 0; index = i; isPlaying = true; Connect.shared.tellQueue(queue, i, time: 0, playing: true, duration: Double(t.duration), take: true); return }
        index = i; start()
    }
    /// Drag to reorder (indices as in `queue`); the playing song keeps playing.
    func moveInQueue(from: IndexSet, to: Int) {
        if Jam.shared.steers { if let f = from.first { Jam.shared.tell("move", id: listed(queue[f]), before: queue.indices.contains(to) ? listed(queue[to]) : nil) }; return }
        let cur = current?.id
        queue.move(fromOffsets: from, toOffset: to)
        if let cur, let i = queue.firstIndex(where: { $0.id == cur }) { index = i }
        queueChanged(); prefetchAhead()
    }
    /// Removes everything except the song that's playing.
    func clearQueue() {
        if Jam.shared.steers { Jam.shared.tell("clear"); return }
        guard let c = current else { return }
        queue = [c]; index = 0; radioFor = c.id; queueChanged()
    }
    /// Song radio: replaces what's coming up with kosher songs like the one playing.
    /// Plays a station: its first songs at once, then the similar artists' mixed in between as soon as they're found.
    func playStation(_ seeds: [Track], artist: String, more: @escaping @MainActor () async -> [Track]) {
        guard !seeds.isEmpty else { return }
        let start = Self.shuffled(seeds), ids = start.map(\.id)
        shuffle = false; radio = true
        play(start, from: PlayedList(kind: "station", ref: artist, title: "\(artist) & Similar Artists", songs: Array(seeds.prefix(30))))
        Task {
            let found = await more()
            // Still this station? (You may have picked something else meanwhile.)
            guard !found.isEmpty, let cur = current, ids.contains(cur.id), queue.count >= ids.count, Array(queue.prefix(ids.count)).map(\.id) == ids else { return }
            let done = Array(queue.prefix(index + 1)), have = Set(done.map(\.id))
            var own = Array(start.dropFirst(index + 1))
            var others = Self.shuffled(found.filter { !have.contains($0.id) && !ids.contains($0.id) }), rest: [Track] = []
            while !own.isEmpty || !others.isEmpty {
                for _ in 0..<2 where !others.isEmpty { rest.append(others.removeFirst()) }
                if !own.isEmpty { rest.append(own.removeFirst()) }
            }
            queue = done + rest; queueChanged()
            prefetchAhead()
        }
    }
    func startSongRadio() {
        guard let t = current else { return }
        if Jam.shared.steers { Jam.shared.note = "Only \(Jam.shared.hostFirst) can start a radio in this Jam"; return }
        Task {
            guard let more = try? await Backend.shared.upNext(t.id) else { return }
            let add = more.filter { $0.videoType != "video" && $0.id != t.id && Kosher.shared.ok($0) }.prefix(40)
            guard current?.id == t.id else { return }
            queue = [t] + add; index = 0; radioFor = t.id; radio = true; queueChanged()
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

    func removeFromQueue(at i: Int) { guard queue.indices.contains(i), i != index else { return }; if Jam.shared.steers { Jam.shared.tell("drop", id: listed(queue[i])); return }; queue.remove(at: i); if i < index { index -= 1 }; queueChanged() }

    func next(auto: Bool = false) {
        guard !queue.isEmpty else { return }
        if !auto, Jam.shared.steers { Jam.shared.tell("skip"); return }
        if away != nil { Connect.shared.tell("next"); return }
        if index + 1 < queue.count { index += 1 } else if repeatAll { index = 0; newRound() } else { return }
        start(auto: auto)
    }
    func previous() {
        if Jam.shared.steers { Jam.shared.tell("back"); return }
        if away != nil { Connect.shared.tell("previous"); return }
        if time > 4 { seek(0); return }
        if index > 0 { index -= 1; start() } else { seek(0) }
    }
    func toggle() { if Jam.shared.steers { Jam.shared.press(!isPlaying); return }; isPlaying ? pause() : resume() }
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
    func pause() { if Jam.shared.steers { if away != nil { Jam.shared.press(false); return }; Jam.shared.hush() }; if away != nil { Connect.shared.tell("pause"); return }; finishFade(); if loading { loadTask?.cancel(); loading = false }; interrupted = false; soundWatch?.cancel(); player.pause(); isPlaying = false; updateNowPlaying(); saveSession(); ShirActivity.shared.onPlayback() }
    /// Signing out: stops the music and empties the player, so nothing can carry on from the lock screen or the car.
    func stop() {
        if Jam.shared.code != nil { Task { await Jam.shared.leave() } }
        leaveAway()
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
        if Jam.shared.steers { Jam.shared.press(true); return }
        guard let t = current else { return }
        if away != nil { Connect.shared.tell("resume"); return }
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
        if Jam.shared.steers { Jam.shared.tell("seek", time: s); return }
        if away != nil { time = s; Connect.shared.tell("seek", time: s); return }
        let onAgain = clipOver && isPlaying
        if clip != nil { leaveClip(); if let o = fadingOut { o.pause(); o.removeAllItems(); fadingOut = nil } }     // in the middle of a change: the song showing goes on by itself
        if let x = slid, x.item === player.currentItem, s < x.from { plainSong(at: s) }      // back to before the change was done: from the song itself
        else { let to = CMTime(seconds: s + slide, preferredTimescale: 600)
        if exact { player.seek(to: to, toleranceBefore: .zero, toleranceAfter: .zero) } else { player.seek(to: to) } }
        if onAgain { player.play() }
        mixTried = ""; time = s; updateNowPlaying(); ShirActivity.shared.onPlayback() }

    private func trackEnded() {
        if sleepAtSongEnd { sleepAtSongEnd = false; pause(); return }
        if let p = prepared, fadingOut == nil, player.items().contains(where: { $0 === p.item }) { adoptPrepared(atEnd: false); return }
        if repeatOne { Jam.shared.locally { seek(0) }; player.play(); if let t = current { PlayLog.shared.newPlay(t) }; return }
        if index + 1 < queue.count { next(auto: true) }
        else if repeatAll, !queue.isEmpty { index = 0; newRound(); start(auto: true) }
        else { isPlaying = false; updateNowPlaying(); ShirActivity.shared.onPlayback() }
    }

    // MARK: Loading
    /// `again`: another try at the same song, so it isn't counted as a new play.
    /// `auto`: started by itself after another song.
    private func start(again: Bool = false, auto: Bool = false) {
        if let c = current, let x = Uploads.shared.still(c), x.id != c.id { queue[index] = x }      // your own copy is gone: the one for everyone
        guard let t = current else { return }
        let chosen = !again && !here         // nothing was playing on this phone (also when the last song failed)
        leaveAway()          // picked on this phone: it plays on this phone
        loadTask?.cancel(); soundWatch?.cancel(); interrupted = false
        if !again { retriedId = nil }
        finishFade(); prepared = nil
        player.pause(); player.removeAllItems(); player.actionAtItemEnd = .pause
        time = 0; duration = durations[t.id] ?? Double(t.duration); error = nil; isPlaying = false; loading = true; loadingSince = Date()
        Connect.shared.playbackChanged(chosen: chosen)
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
                Connect.shared.playbackChanged()
            }
        }
    }

    /// Things looked up once a song is under way: a cover if it came without one, its music video.
    private func songStarted(_ t: Track) {
        if let a = t.artists.first(where: { !$0.id.isEmpty }) { AlbumCovers.learn(a) }
        if !t.hasCover, FullAlbums.known[t.id] == nil, !Uploads.isUpload(t.id), !FullAlbums.checked.contains(t.id), FullAlbums.maybeSingle(t) {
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
            if song == nil && auto && !self.yourList {
                self.queue.remove(at: self.index)
                if self.queue.isEmpty { self.stop() } else if self.queue.indices.contains(self.index) { self.start(auto: true) }
                else { self.index = self.queue.count - 1; self.loading = false; self.updateNowPlaying() }
                return
            }
            var s = song ?? v
            if song == nil { s.videoType = "sound" }
            else if v.hasCover, let a = v.album, !FullAlbums.maybeSingle(v) { s.album = a; s.thumb = v.thumb }      // picked on its album: it stays that album's song
            if let r = self.resumeAt, r.id == v.id { self.resumeAt = (s.id, r.t) }
            self.swapped[s.id] = v.id
            self.queue[self.index] = s
            self.start()
        }
    }
    /// Album covers were learnt: the Lock Screen and the players show them too.
    func coversChanged() { objectWillChange.send(); if current != nil { updateNowPlaying() } }
    /// Which song goes with a music video, kept between runs: asking again each time meant waiting for the engine to start (8 s from
    /// the Lock Screen) before a song that was already on the phone. "There's none" is asked again after a week.
    private struct Match: Codable { var song: Track?; var at: Double }
    private static let matchFile = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("videoSongs.json")
    private lazy var matches: [String: Match] = (try? Data(contentsOf: Self.matchFile)).flatMap { try? JSONDecoder().decode([String: Match].self, from: $0) } ?? [:]
    private func match(_ id: String) -> Match? {
        guard let m = matches[id], m.song != nil || Date().timeIntervalSince1970 - m.at < 7 * 86400 else { return nil }
        return m
    }
    private func keepMatch(_ id: String, _ s: Track?) {
        matches[id] = Match(song: s, at: Date().timeIntervalSince1970)
        if matches.count > 800 { for (k, _) in matches.sorted(by: { $0.value.at < $1.value.at }).prefix(200) { matches[k] = nil } }
        if let d = try? JSONEncoder().encode(matches) { try? d.write(to: Self.matchFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
    }
    /// What will play for this one, if that's known without asking.
    func knownSound(of t: Track) -> String? { t.videoType != "video" ? t.id : match(t.id).map { m in m.song.flatMap { Kosher.shared.ok($0) ? $0.id : nil } ?? t.id } }
    /// The studio song of a music video; nil if there's none or the filter doesn't allow it.
    func song(for v: Track) async -> Track? {
        if let m = match(v.id) { return m.song.flatMap { Kosher.shared.ok($0) ? $0 : nil } }      // the rules can have changed since
        if let t = finding[v.id] { return await t.value }        // already being looked up
        let t = Task { await self.findSong(for: v) }
        finding[v.id] = t; defer { finding[v.id] = nil }
        return await t.value
    }
    private var finding: [String: Task<Track?, Never>] = [:]
    /// What plays for a video in a playlist: its studio song, or without one (a DJ's remix, say) the video's own sound.
    func sound(of t: Track) async -> Track {
        guard t.videoType == "video" else { return t }
        if let s = await song(for: t) { return s }
        var s = t; s.videoType = "sound"; return s
    }
    /// You put these songs together yourself, so none of them is left out.
    private var yourList: Bool { source?.kind == "playlist" || source?.kind == "liked" }
    /// YouTube lists some albums' songs by their music videos. Their studio songs are found when the album is opened,
    /// one after the other, so a tap plays at once.
    func readySongs(_ page: [Track]) {
        let l = page.filter { $0.videoType == "video" && match($0.id) == nil }.prefix(15)
        guard !l.isEmpty else { return }
        Task { var found: [Track] = []; for v in l { if let s = await self.song(for: v) { found.append(s) } }; if !found.isEmpty { Backend.shared.prepare(found) } }
    }
    private func findSong(for v: Track) async -> Track? {
        let found: Track?
        do { found = try await Backend.shared.call("songVersion", [v.id, v.title, v.artists.first?.name ?? "", v.artists.first?.id ?? ""], as: Track?.self) } catch { return nil }
        let s = found.flatMap { Kosher.shared.ok($0) ? $0 : nil }
        if let s { Backend.shared.addLog("song version \(v.id) → \(s.id)") }
        keepMatch(v.id, found)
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
            let at = player.currentTime().seconds - slide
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
        guard away == nil else { return }
        let ahead = Array(queue.dropFirst(index + 1).prefix(2))
        for t in ahead {
            Task {
                var id = t.id
                if t.videoType == "video" {
                    let found = await song(for: t); guard found != nil || yourList else { return }
                    let s = await sound(of: t)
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
            // Not what's in the queue already (also as another recording) nor what you just heard, and no singer on and on.
            let have = Set(queue.map(\.id)), names = Set(queue.map(\.card.name)), lately = Set(Library.shared.recent.prefix(30).map(\.id))
            let fit = more.filter { $0.videoType != "video" && !have.contains($0.id) && !names.contains($0.card.name) && Kosher.shared.ok($0) }, new = fit.filter { !lately.contains($0.id) }
            let l = Array((new.count >= 5 ? new : fit).prefix(20)), add = Shuffle.space(l.map(\.card), after: queue.suffix(3).map(\.card)).map { l[$0] }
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
        guard away == nil, let t = current else { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil; return }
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


extension Track {
    var card: Shuffle.Song { Shuffle.Song(id: id, title: title, artists: artists.map(\.name), album: album?.name ?? "") }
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
