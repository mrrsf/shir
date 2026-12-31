import Combine
import Foundation
import WatchConnectivity

/// Talks to Shir on the Apple Watch: tells it what's playing and what's in the library, and does what it asks
/// (play, pause, skip, play a list, send songs to keep on the Watch). Does nothing on phones without a Watch.
@MainActor final class WatchLink: NSObject {
    static let shared = WatchLink()
    private var session: WCSession?
    private var subs = Set<AnyCancellable>()
    private var pending: Task<Void, Never>?
    private var sending: Task<Void, Never>?
    private var queue: [Track] = []              // songs still to send to the Watch
    private var onWatch = Set<String>()          // songs the Watch says it has

    func start() {
        guard WCSession.isSupported(), session == nil else { return }
        let s = WCSession.default
        session = s; s.delegate = self; s.activate()
        let p = Player.shared, l = Library.shared, a = Account.shared
        let changes: [AnyPublisher<Void, Never>] = [
            p.$isPlaying.map { _ in }.eraseToAnyPublisher(), p.$loading.map { _ in }.eraseToAnyPublisher(), p.$duration.map { _ in }.eraseToAnyPublisher(),
            p.$shuffle.map { _ in }.eraseToAnyPublisher(), p.$repeatOne.map { _ in }.eraseToAnyPublisher(), p.$repeatAll.map { _ in }.eraseToAnyPublisher(),
            NowID.shared.$id.map { _ in }.eraseToAnyPublisher(), l.$liked.map { _ in }.eraseToAnyPublisher(), l.$playlists.map { _ in }.eraseToAnyPublisher(),
            l.$downloads.map { _ in }.eraseToAnyPublisher(), l.$recent.map { _ in }.eraseToAnyPublisher(), Kosher.shared.$home.map { _ in }.eraseToAnyPublisher(),
            a.$uid.map { _ in }.eraseToAnyPublisher(), a.$emailVerified.map { _ in }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(changes).receive(on: DispatchQueue.main).sink { [weak self] in self?.changed() }.store(in: &subs)
    }

    private var usable: Bool { session.map { $0.activationState == .activated && $0.isPaired && $0.isWatchAppInstalled } ?? false }
    private var allowed: Bool { Account.shared.signedIn && Account.shared.emailVerified }

    /// Something the Watch shows may have changed (also called on seeks). Several changes at once are sent once.
    func changed() {
        guard usable, pending == nil else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self else { return }
            self.pending = nil
            guard self.usable, let s = self.session else { return }
            let st = self.state()
            try? s.updateApplicationContext(st)                  // arrives even when Shir isn't open on the Watch
            if s.isReachable { s.sendMessage(["state": st], replyHandler: nil, errorHandler: { _ in }) }      // and at once when it is
        }
    }

    private func state() -> [String: Any] {
        let p = Player.shared, l = Library.shared
        guard allowed else { return ["signedIn": false, "stamp": Date().timeIntervalSince1970] }
        var d: [String: Any] = ["signedIn": true, "stamp": Date().timeIntervalSince1970, "playing": p.isPlaying && p.away == nil, "loading": p.loading, "time": p.time,
                                "duration": p.duration, "shuffle": p.shuffle, "repeat": p.repeatOne ? 2 : p.repeatAll ? 1 : 0, "sending": queue.count]
        if p.away == nil, let t = p.current { d["song"] = pack(t); d["liked"] = l.isLiked(t) }
        // Lets the Watch use your account on its own (streaming, search, library) without the iPhone.
        if let rt = Keychain.get("shirRefreshToken"), let uid = Account.shared.uid { d["auth"] = ["refresh": rt, "uid": uid, "email": Account.shared.email ?? ""] }
        var lists: [[String: Any]] = []
        func add(_ key: String, _ title: String, _ songs: [Track]) {
            if !songs.isEmpty { lists.append(["key": key, "title": title, "count": songs.count, "art": songs.first.flatMap { artURL($0.art, 120)?.absoluteString } ?? ""]) }
        }
        add("recent", "Recently played", l.recent); add("liked", "Liked Songs", l.liked); add("downloads", "Downloaded", l.downloads)
        for pl in l.playlists.prefix(40) { add("p:" + pl.id, pl.name, pl.tracks) }
        for m in Mixes.shared.shown { add("x:" + m.id, m.title, m.songs) }
        for m in Kosher.shared.home?.mixes ?? [] { add("m:" + m.title, m.title, songs("m:" + m.title)) }
        d["lists"] = lists
        return d
    }
    private func pack(_ t: Track) -> [String: Any] {
        ["id": t.id, "title": t.title, "artist": t.artistLine, "art": artURL(t.art, 240)?.absoluteString ?? "", "dur": t.duration]
    }
    private func songs(_ key: String) -> [Track] {
        let l = Library.shared, k = Kosher.shared
        switch key {
        case "recent": return l.recent
        case "liked": return l.liked
        case "downloads": return l.downloads
        case "queue": let p = Player.shared; return Array(p.queue.dropFirst(p.index).prefix(60))
        default:
            if key.hasPrefix("p:") { return l.playlists.first { $0.id == key.dropFirst(2) }?.tracks ?? [] }
            if key.hasPrefix("x:") { return Mixes.shared.mix(String(key.dropFirst(2)))?.songs ?? [] }
            if key.hasPrefix("m:") { return (k.home?.mixes.first { $0.title == key.dropFirst(2) }?.songs ?? []).filter(k.okSong).map(Kosher.track) }
            return []
        }
    }

    /// The buttons for what plays on this phone (never passed on to the device that's really playing: that may be the Watch itself).
    private func control(_ m: [String: Any]) {
        let p = Player.shared
        switch m["cmd"] as? String ?? "" {
        case "play": p.outsideResume()
        case "pause": p.pause()
        case "toggle": p.outsideToggle()
        case "next": p.next()
        case "prev": p.previous()
        case "seek": if let t = m["time"] as? Double { p.seek(t) }
        case "shuffle": p.shuffle.toggle()
        case "repeat": p.cycleRepeat()
        default: break
        }
    }
    private func handle(_ m: [String: Any]) -> [String: Any] {
        guard allowed else { return state() }
        let p = Player.shared, key = m["list"] as? String ?? "", id = m["id"] as? String
        switch m["cmd"] as? String ?? "" {
        case "play", "pause", "toggle", "next", "prev", "seek", "shuffle", "repeat": if p.away != nil { break }; control(m)
        case "like": if let t = p.current { Library.shared.toggleLike(t) }
        case "songs": return ["songs": songs(key).prefix(100).map(pack)]
        case "playList":
            let l = songs(key)
            guard !l.isEmpty else { break }
            if m["shuffled"] as? Bool == true { p.playShuffled(l) }
            else if key == "queue", let i = p.queue.firstIndex(where: { $0.id == id }) { p.jump(to: i) }
            else { p.play(l, at: l.firstIndex { $0.id == id } ?? 0) }
        case "take":        // what the Watch is playing, moved here (works even when Shir wasn't open)
            if let a = m["songs"] as? String, let l = try? JSONDecoder().decode([Track].self, from: Data(a.utf8)), !l.isEmpty { p.play(l, at: m["index"] as? Int ?? 0, from: m["time"] as? Double ?? 0, playing: true) }
        case "save": save(songs(key)); return ["sending": queue.count]
        default: break
        }
        return ["state": state()]
    }

    /// The Watch searches or opens a page: this phone looks it up for it, with everything the iPhone app knows. Empty: it does it itself.
    private func find(_ m: [String: Any]) async -> [String: Any] {
        guard allowed, let q = m["q"] as? [String: String] else { return [:] }
        let b = Backend.shared, id = q["id"] ?? ""
        func json<T: Encodable>(_ v: T?) -> [String: Any] {
            guard let v, let d = try? JSONEncoder().encode(v), d.count < 60_000 else { return [:] }          // more doesn't fit in a message
            return ["json": d]
        }
        // Songs added from this phone's own files are only here.
        func fit(_ l: [Track]) -> [Track] { l.filter { !OwnSongs.isOwn($0.id) } }
        func fit(_ l: [AlbumItem]) -> [AlbumItem] { l.filter { !OwnSongs.isOwn(album: $0.id) } }
        switch m["fn"] as? String ?? "" {
        case "search":
            guard var r = try? await b.search(q["q"] ?? "", q["type"]) else { return [:] }
            r.songs = Array(fit(r.songs).prefix(30)); r.albums = Array(fit(r.albums).prefix(15)); r.artists = Array(r.artists.prefix(6)); return json(r)
        case "artist":
            guard let p = try? await b.artist(id) else { return [:] }
            return json(ArtistPage(name: p.name, thumb: p.thumb, songs: Array(fit(p.songs).prefix(40)), albums: Array(fit(p.albums).prefix(80)), artists: []))
        case "album":
            guard var p = try? await b.album(id) else { return [:] }
            p.songs = fit(p.songs); return json(p)
        case "upnext": return json((try? await b.upNext(id)).map { Array(fit($0).prefix(40)) })
        case "lyrics": return json(await LyricsStore.found(id: id, title: q["title"] ?? "", artists: (q["artist"] ?? "").components(separatedBy: ", "), seconds: Int(q["dur"] ?? "") ?? 0))
        default: return [:]
        }
    }

    // MARK: Songs to keep on the Watch

    private func save(_ list: [Track]) {
        let waiting = Set(queue.map(\.id)).union((session?.outstandingFileTransfers ?? []).compactMap { $0.file.metadata?["id"] as? String })
        queue += list.prefix(100).filter { !onWatch.contains($0.id) && !waiting.contains($0.id) }
        guard sending == nil else { return }
        sending = Task { [weak self] in
            while let self, let t = self.queue.first {
                await self.send(t)
                if !self.queue.isEmpty { self.queue.removeFirst() }
                self.changed()
            }
            self?.sending = nil
        }
    }
    private func send(_ picked: Track) async {
        var t = picked
        if t.videoType == "video" { guard let s = await Player.shared.song(for: t) else { return }; t = s }
        let lib = Library.shared
        if !lib.hasAudio(t.id) { guard (try? await lib.job(for: t.id).finished()) != nil else { return } }
        guard usable, let s = session, lib.hasAudio(t.id) else { return }
        // A copy, so clearing Shir's cache can't pull the file away while it's on its way.
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("watch-\(t.id).m4a")
        try? FileManager.default.removeItem(at: copy)
        guard (try? FileManager.default.copyItem(at: lib.fileURL(t.id), to: copy)) != nil else { return }
        s.transferFile(copy, metadata: pack(t))
    }
}

extension WatchLink: WCSessionDelegate {
    nonisolated func session(_ s: WCSession, activationDidCompleteWith st: WCSessionActivationState, error: Error?) {
        let have = s.receivedApplicationContext["saved"] as? [String]
        Task { @MainActor in if let have { self.onWatch = Set(have) }; self.changed() }
    }
    nonisolated func sessionDidBecomeInactive(_ s: WCSession) {}
    nonisolated func sessionDidDeactivate(_ s: WCSession) { s.activate() }       // switched to another Watch
    nonisolated func sessionWatchStateDidChange(_ s: WCSession) { Task { @MainActor in self.changed() } }
    nonisolated func sessionReachabilityDidChange(_ s: WCSession) { Task { @MainActor in self.changed() } }
    nonisolated func session(_ s: WCSession, didReceiveApplicationContext c: [String: Any]) {
        let have = c["saved"] as? [String]
        Task { @MainActor in if let have { self.onWatch = Set(have) } }
    }
    nonisolated func session(_ s: WCSession, didReceiveMessage m: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        if m["cmd"] as? String == "ask" { Task { @MainActor in replyHandler(await self.find(m)) }; return }
        Task { @MainActor in replyHandler(self.handle(m)) }
    }
    nonisolated func session(_ s: WCSession, didReceiveMessage m: [String: Any]) { Task { @MainActor in _ = self.handle(m) } }
    nonisolated func session(_ s: WCSession, didFinish f: WCSessionFileTransfer, error: Error?) {
        let url = f.file.fileURL, why = error?.localizedDescription
        try? FileManager.default.removeItem(at: url)
        Task { @MainActor in if let why { Backend.shared.addLog("watch: song not sent: \(why)") }; self.changed() }
    }
}
