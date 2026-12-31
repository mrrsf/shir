import AVFoundation
import Combine
import MediaPlayer
import SwiftUI
import WatchKit

/// Playing on the Watch itself: songs saved on the Watch, or streamed straight from YouTube over Wi-Fi or mobile data
/// (Direct.swift; Shir's server is only the backup), with no iPhone needed. Sound goes to Bluetooth headphones or speakers, or to the Watch's own speaker if watchOS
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
    @Published var shuffle = false { didSet { if shuffle != oldValue { if !mixed { if shuffle { mixUp() } else { sortOut() } }; Devices.shared.changed() } } }
    private var ordered: [Song]?, mixed = false      // the queue as it was before shuffle; the songs come already shuffled
    @Published var again = 0 { didSet { if again != oldValue { Devices.shared.changed() } } }                          // 0 off, 1 all, 2 this song
    @Published var autoplay = true                    // keep going with similar kosher songs when the list ends
    @Published var problem: String?
    @Published var sleepAt: Date?
    @Published var sleepAtEnd = false
    var current: Song? { queue.indices.contains(index) ? queue[index] : nil }
    private let player = AVPlayer()
    private var tick: Any?
    private var radioFor: String?
    private var startAt = 0.0
    private var tries = 0                             // ways tried for this song: 0 YouTube, 1 YouTube with a new link, 2 our server
    private var watching: AnyCancellable?
    private var why = ""                              // what went wrong with YouTube, for the server's log
    @Published private(set) var source = ""           // where this song comes from, shown under More
    private static func text(_ e: Error?) -> String { guard let e else { return "?" }; if let r = e as? Direct.Refused { return r.why }; let n = e as NSError; return "\(n.domain) \(n.code)" }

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
                if self.playing, !self.loading, self.time > 0, self.tries == 1, item.isPlaybackLikelyToKeepUp { self.tries = 0 }     // playing well again: every way is open for a later break
                if let s = self.sleepAt, Date() >= s { self.sleepAt = nil; self.pause() }
            }
        }
        let nc = NotificationCenter.default
        nc.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.ended() } }
        nc.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: nil, queue: .main) { [weak self] n in
            let item = n.object as? AVPlayerItem
            MainActor.assumeIsolated { self?.failed(item) }
        }
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let began = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue
            MainActor.assumeIsolated { if began { self?.pause() } }
        }
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            let gone = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
            MainActor.assumeIsolated { if gone { self?.pause() }; self?.level() }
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
        // Uploads are in the account's own storage; everything else comes from YouTube.
        var bad = ""
        for way in (s.id.hasPrefix("shirup-") ? 2 : 0) ..< 3 {
            do {
                var r: URLRequest, length = 0
                if WatchUploads.isUpload(s.id) { let f = try await WatchUploads.shared.file(s.id); r = URLRequest(url: f.url); for (k, v) in f.headers { r.setValue(v, forHTTPHeaderField: k) } }
                else if way < 2 { (r, length) = try await Direct.shared.request(s.id, fresh: way == 1) } else { r = URLRequest(url: try await Cloud.shared.audioURL(s.id, why: bad.isEmpty ? "" : "download" + bad)) }
                r.timeoutInterval = 60
                let (tmp, resp) = try await URLSession.shared.download(for: r)
                let size = (try? FileManager.default.attributesOfItem(atPath: tmp.path)[.size] as? Int) ?? 0
                guard 200 ..< 300 ~= (resp as? HTTPURLResponse)?.statusCode ?? 500, size > 0, length == 0 || size == length else { bad += "; \((resp as? HTTPURLResponse)?.statusCode ?? 0) \(size)/\(length)"; continue }
                try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: Self.file(s.id))
                try FileManager.default.moveItem(at: tmp, to: Self.file(s.id))
                add(s); await Level.shared.learn(s.id); return
            } catch { bad += "; " + Self.text(error); continue }
        }
        problem = "Download failed"
    }

    #if DEBUG
    /// Simulator test: another device on the account plays, this Watch takes over, and is told what to do. `-connecttest`.
    func connectTest() {
        func say(_ s: String) { print("CONNECT " + s); fflush(stdout) }
        func at() -> Double { Date().timeIntervalSince1970 * 1000 }
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        let q = #"[{"id":"J6zqmep8lNM","title":"One","artists":[{"name":"A","id":""}],"thumb":"","duration":150},{"id":"Z0Ru5YjWjgo","title":"Two","artists":[{"name":"B","id":""}],"thumb":"","duration":150}]"#
        func state(_ i: Int, _ t: Double, _ on: Bool) -> String { "{\"queue\":\(q),\"index\":\(i),\"time\":\(t),\"at\":\(at()),\"isPlaying\":\(on),\"duration\":150}" }
        func command(_ c: String, _ more: String = "") { Devices.shared.apply("put", "{\"path\":\"/commands/\(Devices.shared.me)\",\"data\":{\"cmd\":\"\(c)\",\"at\":\(at()),\"from\":\"pad\"\(more)}}") }
        Cloud.shared.demoAccount(); autoplay = false
        Task {
            await wait(1)
            Devices.shared.apply("put", "{\"path\":\"/\",\"data\":{\"devices\":{\"pad\":{\"name\":\"Test iPad\",\"model\":\"iPad\",\"lastSeen\":\(at()),\"state\":\(state(0, 40, true))}}}}")
            let p = Phone.shared
            say("shows \(p.name) \(p.state.song?.title ?? "-") playing=\(p.state.playing) ok=\(p.name == "Test iPad" && p.state.playing && p.state.song?.title == "One" && !here)")
            await wait(4)
            if let d = Devices.shared.playing { Devices.shared.playHere(from: d) }
            await wait(6)
            say("moved here time=\(time) here=\(here) playing=\(playing) other=\(Devices.shared.playing?.name ?? "none") ok=\(here && playing && time > 44 && Devices.shared.playing == nil)")
            command("pause"); await wait(1); say("told pause ok=\(!playing)")
            command("resume"); await wait(2); say("told resume ok=\(playing)")
            command("next"); await wait(4); say("told next \(current?.title ?? "-") ok=\(current?.title == "Two" && playing)")
            command("seek", ",\"time\":90"); await wait(3); say("told seek time=\(time) ok=\(time > 89)")
            Devices.shared.apply("put", "{\"path\":\"/devices/pad/state\",\"data\":\(state(1, 5, true))}"); await wait(0.5)
            say("other starts later: we leave it ok=\(Devices.shared.playing?.name == "Test iPad")")
            command("pause"); await wait(1); say("shows \(p.name) ok=\(!here && p.name == "Test iPad" && p.state.playing)")
            command("take", ",\"state\":\(state(0, 70, true))"); await wait(5); say("given a song time=\(time) ok=\(here && playing && time > 70 && Devices.shared.playing == nil)")
            say("end")
        }
    }
    /// Simulator test: search, a singer's page, an album and words, straight from YouTube. `-musictest`.
    func musicTest() {
        func say(_ s: String) { print("MUSIC " + s); fflush(stdout) }
        Task {
            do {
                let r = try await Music.search("Ishay Ribo", songs: true); say("search ok=\(r.songs.count > 5 && !r.songs[0].artists.isEmpty) \(r.songs.count)")
                let ok = Cloud.shared; say("kosher ok=\(r.songs.contains(where: ok.ok))")
                let p = try await Music.artist("UCVYVQD6Qpuvo-Zg_jmjTrkw"); say("artist ok=\(!p.songs.isEmpty && p.albums.count > 10) \(p.name) \(p.albums.count)")
                if let a = p.albums.first(where: { $0.title != "" }) { let q = try await Music.album(a.id); say("album ok=\(!q.songs.isEmpty) \(q.title)") }
                say("upnext ok=\(try await Music.upNext("Z0Ru5YjWjgo").count > 5)")
            } catch { say("refused: \(error)") }
            let w = await Music.words(title: "Evergreen", artists: ["Zusha"], seconds: 190); say("words ok=\(w?.synced != nil)")
            say("DONE")
        }
    }
    /// Simulator test: streams real songs, breaks one off halfway, and downloads one. `-playtest` on the command line.
    func playTest() {
        func say(_ s: String) { print("PLAYTEST " + s); fflush(stdout) }
        let l = [("J6zqmep8lNM", 259), ("Z0Ru5YjWjgo", 185)].map { Song(id: $0.0, title: $0.0, artist: "", art: "", dur: $0.1) }
        autoplay = false; play(l, at: 0)
        Task {
            do { _ = try await Direct.shared.link(l[0].id); say("link ok") } catch { say("link refused: \(error)") }
            for i in 0 ..< 45 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                say("\(i) \(current?.id ?? "-") time=\(time) from=\(source) playing=\(playing) loading=\(loading) tries=\(tries) problem=\(problem ?? "-")")
                if i == 12 { say("break"); failed(player.currentItem) }
                if i == 25 { say("next"); next() }
                if i == 32 { say("download"); download([l[1]]) }
            }
            say("saved=\(has(l[1].id)) bytes=\(savedBytes)"); say("end")
        }
    }
    #endif

    // MARK: Playing
    // The queue itself is put in another order and played from top to bottom (Shuffle.swift, the same as on the iPhone).
    private static func shuffled(_ l: [Song], after: [Song] = []) -> [Song] { Shuffle.order(l.map(\.card), after: after.suffix(3).map(\.card), heard: Cloud.shared.recent.map(\.id)).map { l[$0] } }
    func playShuffled(_ l: [Song]) {
        guard !l.isEmpty else { return }
        mixed = true; shuffle = true; play(Self.shuffled(l), at: 0); mixed = false; ordered = l
    }
    private func mixUp() {
        guard let c = current, queue.count > 1 else { return }
        ordered = queue; var rest = queue; rest.remove(at: index)
        queue = [c] + Self.shuffled(rest, after: [c]); index = 0
    }
    private func sortOut() {
        guard let o = ordered, let c = current else { ordered = nil; return }
        ordered = nil
        let here = Set(queue.map(\.id)), was = Set(o.map(\.id)), added = queue.dropFirst(index + 1).filter { !was.contains($0.id) }
        var q = o.filter { here.contains($0.id) }
        guard let i = q.firstIndex(where: { $0.id == c.id }) else { return }
        q.insert(contentsOf: added, at: i + 1); queue = q; index = i
    }
    func play(_ list: [Song], at i: Int, from t: Double = 0) {
        guard list.indices.contains(i) else { return }
        ordered = nil
        if Phone.shared.state.playing { Phone.shared.send("pause") }
        startAt = t
        queue = list; index = i; here = true; radioFor = nil; start()
    }
    func playNext(_ s: Song) { if queue.isEmpty { play([s], at: 0) } else { queue.insert(s, at: index + 1) } }
    func addToQueue(_ s: Song) { if queue.isEmpty { play([s], at: 0) } else { queue.append(s) } }
    /// What comes next was changed on the iPhone: the song playing goes on.
    func follow(_ l: [Song]) { guard let c = current, let i = l.firstIndex(where: { $0.id == c.id }) else { return }; queue = Array(queue.prefix(index)) + l[i...]; Devices.shared.changed() }
    func unqueue(_ i: Int) { if i > index, queue.indices.contains(i) { queue.remove(at: i) } }
    func jump(_ i: Int) { guard queue.indices.contains(i) else { return }; index = i; start() }
    private func start() {
        guard let s = current else { return }
        let from = startAt; startAt = 0
        problem = nil; time = from; duration = Double(s.dur); loading = true; info()
        tries = s.id.hasPrefix("shirup-") ? 2 : 0; why = ""; source = has(s.id) ? "This Watch" : ""
        if has(s.id) { put(AVPlayerItem(url: Self.file(s.id))); if from > 1 { player.seek(to: CMTime(seconds: from, preferredTimescale: 600)) }; resume() }
        else if !Cloud.shared.signedIn { problem = "Open Shir on your iPhone once to sign in"; loading = false; return }
        else { player.replaceCurrentItem(with: nil); stream(s, from: from) }
        Task { await Cloud.shared.played(s) }
        fillRadio()
    }
    /// Streams the song, trying the next way if one doesn't answer.
    private func stream(_ s: Song, from t: Double) {
        Task {
            var url: URL?, headers: [String: String] = [:]
            while url == nil, tries < 3 {
                do { if WatchUploads.isUpload(s.id) { (url, headers) = try await WatchUploads.shared.file(s.id) } else { url = tries < 2 ? try await Direct.shared.link(s.id, fresh: tries == 1) : try await Cloud.shared.audioURL(s.id, why: why) } }
                catch { why += "; link: " + Self.text(error) }
                guard current?.id == s.id, here else { return }
                if url == nil { tries += 1 }
            }
            guard let url else { problem = "No connection"; loading = false; playing = false; info(); return }
            source = tries < 2 ? "YouTube" : s.id.hasPrefix("shirup-") ? "Your uploads" : "Your Pi"
            put(AVPlayerItem(asset: AVURLAsset(url: url, options: headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": headers])))
            if t > 1 { await player.seek(to: CMTime(seconds: t, preferredTimescale: 600)) }
            guard current?.id == s.id, here else { return }
            resume()
            // The next song's level and link, so skipping to it is quick and it starts at the right loudness.
            if queue.indices.contains(index + 1) { let n = queue[index + 1].id; Task { await Level.shared.learn(n) } }
            if queue.indices.contains(index + 1) { let n = queue[index + 1].id; if !has(n), !n.hasPrefix("shirup-") {
                _ = try? await Direct.shared.link(n)
            } }
        }
    }
    private func put(_ item: AVPlayerItem) {
        watching = item.publisher(for: \.status).filter { $0 == .failed }.receive(on: DispatchQueue.main).sink { [weak self, weak item] _ in MainActor.assumeIsolated { self?.failed(item) } }
        player.replaceCurrentItem(with: item)
        level()
    }
    /// Sets how loud this song plays, for where the sound comes out now.
    func level() { if let s = current, let i = player.currentItem { Level.shared.apply(s.id, to: i) } }
    /// A stream broke off (for example going from Wi-Fi to mobile data): carries on from the same moment another way.
    private func failed(_ item: AVPlayerItem?) {
        guard here, let s = current, let item, item === player.currentItem else { return }
        watching = nil; why += "; player: " + Self.text(item.error)
        let at = time, paused = !playing && !loading
        player.replaceCurrentItem(with: nil)
        if paused { return }                          // resume() gets it again
        tries += 1
        guard !has(s.id), tries < 3 else { problem = "Couldn't play this song"; loading = false; playing = false; info(); return }
        loading = true; stream(s, from: at)
    }
    /// Headphones or a Bluetooth speaker if there are any (watchOS asks which); otherwise tries the Watch's speaker.
    func resume() {
        guard let s = current else { return }
        here = true
        // After a break the song is gone from the player: get it again, from where it was.
        if player.currentItem == nil { problem = nil; tries = s.id.hasPrefix("shirup-") ? 2 : 0; loading = true; if has(s.id) { put(AVPlayerItem(url: Self.file(s.id))) } else { stream(s, from: time); return } }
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
    private func go() { level(); player.play(); playing = true; info() }
    func pause() { player.pause(); playing = false; info() }
    func toggle() { playing ? pause() : resume() }
    func seek(_ t: Double) { player.seek(to: CMTime(seconds: t, preferredTimescale: 600)); time = t; info() }
    func stop() { player.pause(); player.replaceCurrentItem(with: nil); queue = []; index = 0; playing = false; here = false; time = 0; MPNowPlayingInfoCenter.default().nowPlayingInfo = nil; Devices.shared.changed(); Phone.shared.merge() }
    func next() {
        guard !queue.isEmpty else { return }
        if index + 1 < queue.count { index += 1 }
        else if again == 1 { if shuffle, queue.count > 2 { let was = queue; queue = Self.shuffled(was, after: Array(was.suffix(3))) }; index = 0 } else { pause(); return }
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
    /// Shows the other device again, keeping this queue out of the way.
    func leave() { pause(); here = false; Devices.shared.changed(); Phone.shared.merge() }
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
        Devices.shared.changed()
    }
}
