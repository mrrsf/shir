import AppIntents
import Intents
import UIKit

/// The row of covers iOS shows above the player when nothing is playing (Lock Screen, Control Center), and Siri's suggestions.
/// iOS picks what goes there from what apps tell it: what was just played ("donated") and what might be next ("suggested").
/// A tap on a cover comes back here, often with Shir not open, and it plays.
@MainActor final class Suggestions {
    static let shared = Suggestions()

    /// Something iOS can show, with enough to play it later.
    struct Pick: Codable, Sendable {
        var id: String, title: String, artist: String
        var song: Track?, album: AlbumItem?, list: PlayedList?
        init?(_ r: RecentPlay) {
            switch r {
            case let .song(t): id = "song|" + t.id; title = t.title; artist = t.artistLine; song = t
            case let .album(a): id = "album|" + a.id; title = a.title; artist = a.artists.map(\.name).joined(separator: ", "); album = a
            case let .list(l): id = "list|" + l.id; title = l.title; artist = "Shir"; list = l
            }
            if title.isEmpty { return nil }
        }
        var arts: [String] {
            if let song { return [song.art] }
            if let album { return [album.thumb] }
            var seen = Set<String>()
            let all = (list?.songs ?? []).map(\.art).filter { !$0.isEmpty && seen.insert(String($0.prefix { $0 != "=" })).inserted }
            return list?.kind == "playlist" || all.count < 4 ? Array(all.prefix(1)) : Array(all.prefix(4))
        }
        var type: INMediaItemType { song != nil ? .song : album != nil ? .album : list?.kind == "station" ? .musicStation : .playlist }
        @MainActor var allowed: Bool {
            let k = Kosher.shared
            if let song { return k.ok(song) }
            if let album { return k.ok(album) }
            return list?.songs.contains(where: k.ok) ?? false
        }
    }

    /// When iOS started this run of Shir.
    private static let launched: Date = {
        var i = kinfo_proc(), n = MemoryLayout<kinfo_proc>.stride, m = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&m, 4, &i, &n, nil, 0) == 0 else { return Date() }
        let t = i.kp_proc.p_starttime
        return Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_usec) / 1e6)
    }()
    private let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("suggested.json")
    private var known: [Pick] = []          // everything iOS may still be showing, newest last
    private var suggesting: Task<Void, Never>?
    private var told = "", lastPlayed = ("", Date.distantPast)
    private var visit = 0                   // goes up when the account changes, so work for the one before is dropped

    private init() { known = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Pick].self, from: $0) } ?? [] }

    func start() {
        Task { try? await Task.sleep(nanoseconds: 8_000_000_000); await again(); suggest() }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Suggestions.shared.suggest() }
        }
    }

    // MARK: Telling iOS

    /// A song has played long enough to count: iOS hears what it was played from (the mix, playlist or album), or the song itself.
    func played(_ t: Track) {
        guard Account.shared.signedIn, let p = Library.shared.jumpBackIn.first.flatMap(Pick.init) ?? Pick(.song(t)), p.allowed else { return }
        let v = visit
        Task {
            await donate(p, at: Date(), for: v)
            guard v == visit else { return }
            suggest()
        }
    }

    @discardableResult private func donate(_ p: Pick, at: Date, for v: Int) async -> Bool {
        let i = INInteraction(intent: await intent(p), response: INPlayMediaIntentResponse(code: .success, userActivity: nil))
        guard v == visit else { return false }
        i.identifier = p.id + "@" + String(Int(at.timeIntervalSince1970)); i.dateInterval = DateInterval(start: at, duration: 0)
        keep([p])
        do { try await i.donate(); return true } catch { Backend.shared.addLog("suggestions: iOS refused \(p.title): \(error.localizedDescription)"); return false }
    }
    /// Once: until 10.90 iOS refused what it was told, or got it in a way it doesn't use here. Those go, and the last things really played are told again, with when.
    private func again() async {
        let d = UserDefaults.standard, v = visit
        guard !d.bool(forKey: "suggestionsAgain2"), Account.shared.signedIn else { return }
        d.set(true, forKey: "suggestionsAgain2")
        try? await INInteraction.deleteAll()
        let plays = PlayHistory.shared.events.filter { !$0.skip }.suffix(1500)
        var n = 0
        for r in Library.shared.jumpBackIn.prefix(12).reversed() {
            let last = plays.last { e in
                switch r { case let .song(t): e.t.id == t.id; case let .album(a): e.t.album?.id == a.id || e.t.art == a.thumb; case let .list(l): l.songs.contains { $0.id == e.t.id } }
            }
            guard let last, let p = Pick(r), p.allowed else { continue }
            if await donate(p, at: Date(timeIntervalSince1970: last.at), for: v) { n += 1 }
            guard v == visit else { return }
        }
        Backend.shared.addLog("suggestions: told iOS about \(n) things played before")
    }

    /// What might be next: played lately, the mixes, and Liked Songs.
    func suggest() {
        guard Account.shared.signedIn else { return }
        let bg = UIApplication.shared.beginBackgroundTask(withName: "suggestions")
        suggesting?.cancel()
        let v = visit
        suggesting = Task {
            defer { UIApplication.shared.endBackgroundTask(bg) }
            let recent = Library.shared.jumpBackIn
            let mixes = Mixes.shared.shown.prefix(4).map { RecentPlay.list(PlayedList(kind: "mix", ref: $0.id, title: $0.title, hue: $0.hue, songs: Array($0.songs.prefix(30)))) }
            let liked = Library.shared.liked.count > 3 ? [RecentPlay.list(PlayedList(kind: "liked", ref: "", title: "Liked Songs", songs: Array(Library.shared.liked.prefix(30))))] : []
            var seen = Set<String>()
            let picks = (recent.prefix(6) + mixes + liked + recent.dropFirst(6)).compactMap(Pick.init).filter { $0.allowed && seen.insert($0.id).inserted }.prefix(12)
            let now = picks.map { $0.id + $0.title + $0.arts.joined() }.joined(separator: "\n")
            guard !picks.isEmpty, now != told else { return }
            var intents: [INPlayMediaIntent] = []
            for p in picks { intents.append(await intent(p)); if Task.isCancelled || v != visit { return } }
            keep(Array(picks))
            INUpcomingMediaManager.shared.setSuggestedMediaIntents(NSOrderedSet(array: intents))
            if #available(iOS 27.0, *) {
                var l: [any AppEntity] = []
                for p in picks { l.append(p.entity(await cover(p.arts))); if Task.isCancelled || v != visit { return } }
                do { try await AudioTiles.give(l); Backend.shared.addLog("suggestions: \(l.count) tiles given to iOS 27") }
                catch { Backend.shared.addLog("suggestions: iOS 27 didn't take the tiles: \(error.localizedDescription)") }
            }
            told = now
            // How much of his music is here: iOS weighs music apps against each other by it.
            let me = INMediaUserContext(), lib = Library.shared
            me.numberOfLibraryItems = lib.liked.count + lib.playlists.count + lib.albums.count + lib.downloads.count + lib.followed.count
            me.becomeCurrent()
            Backend.shared.addLog("suggestions: \(intents.count) given to iOS")
            // The song each of them starts with is looked up now, so a tap later doesn't have to wait for that.
            for t in picks.compactMap({ $0.song ?? $0.list?.songs.first }) where t.videoType == "video" { _ = await Player.shared.sound(of: t); if Task.isCancelled || v != visit { return } }
        }
    }

    /// Another account, or signed out: iOS forgets what this one played.
    func forget() {
        visit += 1; suggesting?.cancel(); known = []; told = ""
        try? FileManager.default.removeItem(at: file)
        INInteraction.deleteAll(completion: nil)
        INUpcomingMediaManager.shared.setSuggestedMediaIntents(NSOrderedSet())
        if #available(iOS 27.0, *) { Task { await AudioTiles.clear() } }
    }

    // iOS 27's tiles (AudioTiles.swift)
    func tiles(_ ids: [String]) async -> [(Pick, Data?)] {
        var out: [(Pick, Data?)] = []
        for i in ids { if let p = known.last(where: { $0.id == i }), p.allowed { out.append((p, await cover(p.arts))) } }
        return out
    }
    func current() -> [Pick] { Array(known.reversed().filter(\.allowed).prefix(12)) }
    func search(_ q: String) async -> [Pick] {
        guard Account.shared.signedIn, let r = try? await Backend.shared.search(q, nil) else { return [] }
        let k = Kosher.shared
        let l = r.songs.filter { $0.videoType != "video" && k.ok($0) }.prefix(6).compactMap { Pick(.song($0)) } + r.albums.filter(k.ok).prefix(3).compactMap { Pick(.album($0)) }
        keep(l); return l
    }
    func play(tile id: String, next: Bool, last: Bool, shuffled: Bool) async -> Bool {
        if next || last, let t = known.last(where: { $0.id == id })?.song, Kosher.shared.ok(t), Account.shared.signedIn {
            if next { Player.shared.playNext(t) } else { Player.shared.addToQueue(t) }
            return true
        }
        guard await start(id, nil) == .success else { return false }
        if shuffled, Player.shared.mixing == nil { Player.shared.shuffle = true }      // a playlist with Mix on is made to be heard in order
        return true
    }

    private func keep(_ l: [Pick]) {
        let ids = Set(l.map(\.id))
        known.removeAll { ids.contains($0.id) }; known += l
        if known.count > 120 { known.removeFirst(known.count - 120) }
        if let d = try? JSONEncoder().encode(known) { try? d.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
    }

    private func intent(_ p: Pick) async -> INPlayMediaIntent {
        let art = await cover(p.arts).map { INImage(imageData: $0) }
        let item = INMediaItem(identifier: p.id, title: p.title, type: p.type, artwork: art, artist: p.artist)
        // The container and nothing else, for a song too: with any other setting iOS doesn't offer it (see Intents.intentdefinition).
        let i = INPlayMediaIntent(mediaItems: nil, mediaContainer: item, playShuffled: nil, playbackRepeatMode: .unknown,
                                  resumePlayback: nil, playbackQueueLocation: .unknown, playbackSpeed: nil, mediaSearch: nil)
        i.suggestedInvocationPhrase = "Play \(p.title)"
        if let art { i.setImage(art, forParameterNamed: \.mediaContainer) }
        return i
    }

    /// One cover, or four in a square.
    private func cover(_ arts: [String]) async -> Data? {
        var pics: [UIImage] = []
        for a in arts { if let u = artURL(a, 300), let i = await ImageStore.shared.load(u) { pics.append(i) } }
        guard let first = pics.first else { return nil }
        if pics.count < 4 { pics = [first] }
        let side: CGFloat = 300, f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: f).jpegData(withCompressionQuality: 0.8) { c in
            let n = pics.count == 4 ? 2 : 1, w = side / CGFloat(n)
            for (k, p) in pics.enumerated() {
                let r = CGRect(x: CGFloat(k % n) * w, y: CGFloat(k / n) * w, width: w, height: w), z = max(w / max(1, p.size.width), w / max(1, p.size.height))
                c.cgContext.saveGState(); c.cgContext.clip(to: r)
                p.draw(in: CGRect(x: r.midX - p.size.width * z / 2, y: r.midY - p.size.height * z / 2, width: p.size.width * z, height: p.size.height * z))
                c.cgContext.restoreGState()
            }
        }
    }

    // MARK: Playing what was tapped

    func play(_ i: INPlayMediaIntent) async -> INPlayMediaIntentResponseCode {
        await start(i.mediaContainer?.identifier ?? i.mediaItems?.first?.identifier ?? "", i.mediaSearch)
    }
    private func start(_ id: String, _ search: INMediaSearch?) async -> INPlayMediaIntentResponseCode {
        guard Account.shared.signedIn, Account.shared.emailVerified, Updater.shared.required == nil else { return .failureRequiringAppLaunch }
        // iOS can hand over the same tap twice.
        if !id.isEmpty, lastPlayed.0 == id, Date().timeIntervalSince(lastPlayed.1) < 4 { return .success }
        lastPlayed = (id, Date())
        let t0 = Date()
        Backend.shared.addLog("suggestions: asked to play \(id.isEmpty ? "by voice" : id)")
        let app = UIApplication.shared, bg = app.beginBackgroundTask(withName: "play suggestion")
        // With no page of Shir's on screen, the engine only runs out of the window (the same as in the car).
        func engine() {
            guard !app.connectedScenes.contains(where: { $0 is UIWindowScene && ($0.activationState == .foregroundActive || $0.activationState == .foregroundInactive) }) else { return }
            Backend.shared.carMode(true)
            var o: NSObjectProtocol?
            o = NotificationCenter.default.addObserver(forName: UIScene.willEnterForegroundNotification, object: nil, queue: .main) { n in
                guard n.object is UIWindowScene else { return }
                if let o { NotificationCenter.default.removeObserver(o) }
                MainActor.assumeIsolated { Backend.shared.carMode(false) }
            }
        }
        // A song that's already on the phone doesn't need the engine: moving that first only kept the sound waiting.
        let here = known.last { $0.id == id }.flatMap { k in k.song ?? k.list?.songs.first }.flatMap { Player.shared.knownSound(of: $0) }.map { Library.shared.hasAudio($0) } ?? false
        if !here { engine() }
        let p = Player.shared
        let started: Bool
        if !id.isEmpty { started = await play(id: id) } else { started = await spoken(search) }
        guard started else { if here { engine() }; app.endBackgroundTask(bg); return .failureUnknownMediaType }
        // iOS lets a sleeping app start sound only while this is being answered, so wait for the sound (it allows about 10 seconds).
        for _ in 0..<80 { if p.isPlaying || p.error != nil { break }; try? await Task.sleep(nanoseconds: 100_000_000) }
        if here { engine() }
        Backend.shared.addLog(String(format: "suggestions: playing %.1f s after the tap, Shir was started %.1f s before it, mix %@", Date().timeIntervalSince(t0), t0.timeIntervalSince(Self.launched), p.mixing == nil ? "off" : "on"))
        Task { try? await Task.sleep(nanoseconds: 15_000_000_000); app.endBackgroundTask(bg) }
        return p.error == nil ? .success : .failure
    }

    private func play(id: String) async -> Bool {
        let k = Kosher.shared, p = Player.shared
        guard let pick = known.last(where: { $0.id == id }), pick.allowed else { return false }
        if let l = pick.list {
            // It can have been emptied or deleted since.
            if l.kind == "liked" { let s = Library.shared.liked.filter(k.ok); guard !s.isEmpty else { return false }; p.play(s); return true }
            l.play(); return true
        }
        if let a = pick.album {
            guard let page = try? await Backend.shared.album(a.id) else { return false }
            let s = page.songs.filter(k.ok); guard !s.isEmpty else { return false }
            p.play(s); return true
        }
        if let t = pick.song { p.play(t); return true }
        return false
    }

    /// "Play … in Shir", said to Siri. With no name: carries on, or plays what you played lately.
    private func spoken(_ q: INMediaSearch?) async -> Bool {
        let k = Kosher.shared, p = Player.shared
        let words = [q?.mediaName, q?.artistName, q?.albumName].compactMap { $0 }.filter { !$0.isEmpty }
        if words.isEmpty {
            if !p.queue.isEmpty { p.resume(); return true }
            let s = Library.shared.recent.filter(k.ok); guard !s.isEmpty else { return false }
            p.play(s); return true
        }
        let s = ((try? await Backend.shared.search(words.joined(separator: " "), nil).songs) ?? []).filter { $0.videoType != "video" && k.ok($0) }
        guard !s.isEmpty else { return false }
        p.play(Array(s.prefix(20))); return true
    }
}

final class PlayMediaHandler: NSObject, INPlayMediaIntentHandling {
    func handle(intent: INPlayMediaIntent, completion: @escaping (INPlayMediaIntentResponse) -> Void) {
        Task { @MainActor in completion(INPlayMediaIntentResponse(code: await Suggestions.shared.play(intent), userActivity: nil)) }
    }
}

/// Only here because iOS hands a tap on a suggested cover, and the address for notifications, to the app's delegate.
final class ShirAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handlerFor intent: INIntent) -> Any? { intent is INPlayMediaIntent ? PlayMediaHandler() : nil }
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) { Notices.shared.got(deviceToken) }
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) { Backend.shared.addLog("notifications: \(error.localizedDescription)") }
}
