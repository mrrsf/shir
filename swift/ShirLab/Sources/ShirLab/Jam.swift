import SwiftUI
import CoreImage.CIFilterBuiltins
import MultipeerConnectivity
import AVFoundation

/// A Jam, as Spotify does it: friends share one queue. One phone (the host's) runs it and the music comes out of that phone.
/// For everyone else the Jam IS their player: Shir's own player, queue, Lock Screen buttons and Watch all work on it (the
/// same way as on another device of your own, see Player.away). Each guest can also choose to hear it on their own phone.
/// It lives under jams/{code} in the Realtime Database; only someone who has the code can find it.
@MainActor final class Jam: NSObject, ObservableObject {
    static let shared = Jam()
    private let db = "https://live.shir.invalid"
    struct Member: Codable, Equatable { var name: String; var joined: Double }
    struct Info: Codable, Equatable { var host: String; var hostName: String; var together: Bool; var control: Bool; var seen: Double; var v: Int? = nil; var device: String? = nil }
    struct State: Codable, Equatable {
        var queue: [Track]; var index: Int; var time: Double; var at: Double; var isPlaying: Bool; var duration: Double
        var by: [String]? = nil, who: [String]? = nil       // who added each song (name, account); "" = it came by itself
        var again: Int? = nil, loading: Bool? = nil
        var current: Track? { queue.indices.contains(index) ? queue[index] : nil }
    }
    struct Ask: Codable { var uid: String; var name: String; var cmd: String; var at: Double; var track: Track?; var id: String?; var time: Double?; var tracks: [Track]? = nil; var before: String? = nil }
    struct Credit: Equatable { var uid: String; var name: String }
    struct Near: Identifiable, Equatable { var id: String { code }; var code: String; var host: String; var peer: MCPeerID }

    @Published private(set) var code: String?
    @Published private(set) var info: Info?
    @Published private(set) var members: [String: Member] = [:]
    @Published private(set) var state: State?
    @Published private(set) var near: [Near] = []
    @Published private(set) var busy = false
    /// Something to say, for a few seconds: in the Jam's page and under the song in the small player.
    @Published var note: String? { didSet {
        noteOff?.cancel(); guard note != nil else { return }
        noteOff = Task { [weak self] in try? await Task.sleep(nanoseconds: 4_000_000_000); if !Task.isCancelled { self?.note = nil } }
    } }
    private var noteOff: Task<Void, Never>?
    @Published var open = false                 // the Jam page is showing
    /// The database lets Jams through. Until it does, nothing about Jams is shown.
    @Published private(set) var ready = UserDefaults.standard.bool(forKey: "jamReady")
    func check() async {
        for _ in 0..<60 { if Account.shared.uid != nil { break }; try? await Task.sleep(nanoseconds: 1_000_000_000) }
        guard let tok = try? await Account.shared.token(), let u = URL(string: "\(db)/jams/AAAAAAAA/info.json?auth=\(tok)"), let (_, r) = try? await URLSession.shared.data(from: u) else { return }
        ready = (r as? HTTPURLResponse)?.statusCode == 200; UserDefaults.standard.set(ready, forKey: "jamReady")
        // Shir was closed during a Jam: back into it, without a sound of its own accord.
        if ready, code == nil, let c = UserDefaults.standard.string(forKey: "jamIn") { await join(c, back: true) }
    }
    /// Opens the Jam's page, from anywhere: over the full-screen player nothing else can open, so that closes first.
    func show() {
        NotificationCenter.default.post(name: .init("shirClosePlayer"), object: nil)
        Task { try? await Task.sleep(nanoseconds: 500_000_000); open = true }
    }
    private var me: String? { Account.shared.uid ?? (Lab.on ? "lab" : nil) }
    /// The host is one phone: another one signed in to the same account isn't.
    var hosting: Bool { code != nil && info?.host == me && (info?.device ?? Account.shared.deviceId) == Account.shared.deviceId }
    var guest: Bool { code != nil && info != nil && !hosting }
    /// What's pressed on this phone is meant for the Jam (and isn't the Jam itself moving this phone's player).
    var steers: Bool { guest && !following }
    /// Guests may play, skip, remove and change the order.
    var may: Bool { hosting || info?.control == true }
    var title: String { hosting ? "Your Jam" : "\(info?.hostName ?? "")’s Jam" }
    var hostFirst: String { (info?.hostName ?? "").split(separator: " ").first.map(String.init) ?? "The host" }
    /// "Hear it on this phone too": this phone plays along with the host's. Off unless you turn it on.
    @Published private(set) var hear = false
    /// Playing along, but stopped on this phone only (a phone call, headphones pulled out, or not allowed to pause for everyone).
    private(set) var quiet = false
    func set(hear on: Bool) { guard guest, on != hear else { return }; hear = on; quiet = false; showIt(); Haptics.tab() }
    /// The server's clock minus this phone's (ms), so every phone means the same moment.
    private var ahead = 0.0
    private var now: Double { Date().timeIntervalSince1970 * 1000 + ahead }
    private var stream: Task<Void, Never>?, beat: Task<Void, Never>?, pushing: Task<Void, Never>?
    private var tree: [String: Any] = [:], done = Set<String>(), sent: (sig: String, start: Double)?, following = false
    private var steered = 0, lastSeek = Date.distantPast, seeks = (id: "", n: 0), lead = 0.0
    private var ad: MCNearbyServiceAdvertiser?, browser: MCNearbyServiceBrowser?
    override init() {
        super.init()
        let nc = NotificationCenter.default
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { Jam.shared.woke() } }
        for n in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification] { nc.addObserver(forName: n, object: nil, queue: .main) { _ in MainActor.assumeIsolated { Jam.shared.left() } } }
    }
    private lazy var peer = MCPeerID(displayName: String((Account.shared.name ?? "Shir").prefix(30)))

    // MARK: Starting, joining, leaving
    func start() async {
        guard code == nil, !busy else { return }
        guard let uid = Account.shared.uid else { note = "Sign in to Shir first."; return }
        busy = true; defer { busy = false }; note = nil
        if let old = UserDefaults.standard.string(forKey: "jamHosted") { _ = await write("DELETE", "jams/\(old)") }
        let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789"), c = String((0..<8).map { _ in letters.randomElement()! }), name = Account.shared.name ?? "Host"
        let i = Info(host: uid, hostName: name, together: false, control: true, seen: 0, v: 2, device: Account.shared.deviceId)
        var body = dict(i) ?? [:]; body["seen"] = [".sv": "timestamp"]
        guard let back = await write("PUT", "jams/\(c)/info", body) else { note = "Couldn't start the Jam. Check your internet and try again."; return }
        clockFrom(back)
        _ = await write("PUT", "jams/\(c)/members/\(uid)", dict(Member(name: name, joined: now)) ?? [:])
        UserDefaults.standard.set(c, forKey: "jamHosted"); UserDefaults.standard.set(c, forKey: "jamIn")
        code = c; info = i; members = [uid: Member(name: name, joined: now)]; done = []; sent = nil; credit = [:]
        if Player.shared.shuffle { settleShuffle() }
        run(); advertise(); await push(force: true); await setClock()
        Backend.shared.addLog("jam: started")
    }
    /// `text`: the code as typed or scanned, with or without spaces.
    func join(_ text: String, back: Bool = false) async {
        let c = text.uppercased().filter { $0.isLetter || $0.isNumber }
        guard c.count == 8, !busy else { note = "A Jam code has 8 letters and numbers."; return }
        guard c != code else { return }
        guard let uid = Account.shared.uid else { note = "Sign in to Shir first, then join."; return }
        busy = true; defer { busy = false }; note = nil
        if code != nil { await leave() }
        guard let d = await read("jams/\(c)/info"), let i = decode(d, Info.self) else {
            if back { UserDefaults.standard.removeObject(forKey: "jamIn") } else { note = "There's no Jam with that code. It may have ended." }; return
        }
        let mine = i.host == uid
        if mine, let d = i.device, d != Account.shared.deviceId { UserDefaults.standard.removeObject(forKey: "jamIn"); if !back { note = "Your other phone is running this Jam. What you play there, it plays in the Jam." }; return }
        // Left alone since: it's over.
        if now - i.seen > (mine ? 6 : 0.5) * 3_600_000, i.seen > 0 { UserDefaults.standard.removeObject(forKey: "jamIn"); if !back { note = "That Jam has ended." }; if mine { _ = await write("DELETE", "jams/\(c)") }; return }
        let name = Account.shared.name ?? "Guest"
        guard let said = await write("PUT", "jams/\(c)/members/\(uid)", ["name": name, "joined": [".sv": "timestamp"]]) else { if !back { note = "Couldn't join. Try again." }; return }
        clockFrom(said, "joined")
        UserDefaults.standard.set(c, forKey: "jamIn")
        done = []; sent = nil; quiet = false; credit = [:]; members = [uid: Member(name: name, joined: now)]
        if mine {
            // Who added what, from before Shir was closed.
            if let s = decode(await read("jams/\(c)/state"), State.self), let n = s.by, let w = s.who, n.count == s.queue.count, w.count == n.count { for (k, t) in s.queue.enumerated() where !w[k].isEmpty { credit[t.id] = Credit(uid: w[k], name: n[k]) } }
            code = c; info = i; run(); advertise(); await push(force: true) }
        else { hear = i.together && !back; Player.shared.keepOwn(); code = c; info = i; run() }      // an older Shir's "Play on everyone's phone"
        Backend.shared.addLog("jam: joined"); await setClock()
    }
    func leave() async {
        guard let c = code else { return }
        let host = hosting
        close(); guard let uid = Account.shared.uid else { return }
        if host { UserDefaults.standard.removeObject(forKey: "jamHosted"); _ = await write("DELETE", "jams/\(c)") } else { _ = await write("DELETE", "jams/\(c)/members/\(uid)") }
    }
    private func close(_ why: String? = nil) {
        let was = guest
        stream?.cancel(); stream = nil; beat?.cancel(); beat = nil; pushing?.cancel()
        ad?.stopAdvertisingPeer(); ad = nil
        code = nil; info = nil; members = [:]; state = nil; tree = [:]; note = why; credit = [:]; hear = false; quiet = false; steered = 0
        UserDefaults.standard.removeObject(forKey: "jamIn")
        if was { Player.shared.backToOwn() }        // your own song and queue again, paused
    }
    func opened(_ u: URL) {
        guard u.scheme == "shir", u.host == "jam", ready else { return }
        let c = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "c" }?.value ?? u.lastPathComponent
        show()
        Task { for _ in 0..<40 { if Account.shared.uid != nil { break }; try? await Task.sleep(nanoseconds: 250_000_000) }; await join(c) }
    }
    var link: URL? { code.map { URL(string: "https://site.shir.invalid/jam.html?c=\($0)")! } }

    // MARK: What you do in it
    /// Moves this phone's player for the Jam, so it isn't taken for a button you pressed.
    func locally(_ f: () -> Void) { let was = following; following = true; f(); following = was }
    /// Play or pause.
    func press(_ on: Bool) {
        if quiet, hear {
            guard on else { return }
            quiet = false; if state?.isPlaying == false, may { tell("play") } else { showIt() }
            return
        }
        quiet = false
        if !may, hear, !on { locally { Player.shared.pause() }; quiet = true; note = "Paused on this phone only"; return }
        tell(on ? "play" : "pause")
    }
    /// The sound stopped on this phone only (a phone call, headphones pulled out): the Jam goes on.
    func hush() { if hear { quiet = true } }
    /// A song, playlist or album put on by a guest: it plays in the Jam. Where the host keeps that to themselves, it's added instead.
    func play(_ l: [Track], at i: Int) {
        let i = max(0, min(i, l.count - 1)), t = l[i]
        guard may, info?.v != nil else { add(t); return }
        tell("start", track: t, tracks: Array(l[i...].prefix(50)))
    }
    func add(_ t: Track, next: Bool = false) {
        if hosting { put(t, Credit(uid: me ?? "", name: Account.shared.name ?? ""), next: next); changed() }
        else { ask("\(next && may ? "next up" : "add")", track: t) }
        note = "Added “\(t.title)”"; Haptics.tab()
    }
    /// Songs people chose that haven't played yet.
    func picked() -> [Track] { guard hosting else { return [] }; let p = Player.shared; return p.queue.dropFirst(p.index + 1).filter { credit[$0.id] != nil } }
    /// In a Jam the queue is what plays next, so shuffling mixes the queue itself, after the songs people chose.
    func settleShuffle() {
        Task {
            Player.shared.shuffle = false
            if guest { tell("shuffle"); return }
            let p = Player.shared, up = Array(p.queue.dropFirst(p.index + 1)), mine = up.filter { credit[$0.id] != nil }
            p.setUpcoming(mine + Player.shuffled(up.filter { credit[$0.id] == nil }, after: (p.current.map { [$0] } ?? []) + mine))
        }
    }
    func canDrop(_ t: Track) -> Bool { may || credit[Player.shared.listed(t) ?? t.id]?.uid == me }
    /// The last thing asked of the host (for the tests).
    private(set) var asked = ""
    private func ask(_ cmd: String, track: Track? = nil, id: String? = nil, time: Double? = nil, tracks: [Track]? = nil, before: String? = nil) {
        asked = cmd
        guard let c = code, let uid = Account.shared.uid else { return }
        let a = Ask(uid: uid, name: Account.shared.name ?? "Guest", cmd: cmd, at: now, track: track.map(Self.whole), id: id, time: time, tracks: tracks?.map(Self.whole), before: before)
        Task { if await write("POST", "jams/\(c)/asks", dict(a) ?? [:]) == nil { note = "That didn't reach the Jam. Try again."; undo() } }
    }
    /// Something a guest pressed. It shows at once; the host's phone does it and answers with how things are.
    func tell(_ cmd: String, id: String? = nil, time: Double? = nil, before: String? = nil, track: Track? = nil, tracks: [Track]? = nil) {
        guard guest else { return }
        guard may || (cmd == "drop" && credit[id ?? ""]?.uid == me) else { note = "\(hostFirst) is choosing what plays"; return }
        if var s = state {
            func go(_ i: Int) { s.index = i; s.time = 0; s.duration = Double(s.queue[i].duration); s.isPlaying = true; s.loading = true }
            func upcoming(_ id: String?) -> Int? { s.queue.indices.first { $0 > s.index && s.queue[$0].id == id } }
            switch cmd {
            case "play": s.isPlaying = true
            case "pause": s.time = liveTime; s.isPlaying = false
            case "seek": s.time = time ?? 0
            case "skip": if s.queue.indices.contains(s.index + 1) { go(s.index + 1) }
            case "back": if liveTime > 4 || s.index <= 0 { s.time = 0 } else { go(s.index - 1) }
            case "jump": if let i = upcoming(id) ?? s.queue.firstIndex(where: { $0.id == id }) { go(i) }
            case "start": if let l = tracks, !l.isEmpty { s.queue = l; go(0) }
            case "drop": if let i = upcoming(id) { s.queue.remove(at: i) }
            case "clear": s.queue = Array(s.queue.prefix(s.index + 1))
            case "move": if let i = upcoming(id) { let t = s.queue.remove(at: i); s.queue.insert(t, at: upcoming(before) ?? s.queue.count) }
            case "repeat": s.again = Int(time ?? 0)
            default: break
            }
            if ["play", "seek", "back"].contains(cmd) || s.loading == true { s.at = now }
            state = s; showIt()
        }
        steered += 1; let n = steered
        ask(cmd, track: track, id: id, time: time, tracks: tracks, before: before)
        Task {
            try? await Task.sleep(nanoseconds: 7_000_000_000)
            guard steered == n, guest, !Lab.on else { return }
            note = info?.v == nil ? "\(hostFirst) needs the newest Shir for that" : "\(hostFirst)’s phone isn’t answering. Open Shir there."; undo()
        }
    }
    private func undo() { steered = 0; state = decode(tree["state"], State.self).flatMap(seen); showIt() }
    func set(control: Bool) {
        guard hosting, let c = code, var i = info else { return }
        i.control = control; info = i
        Task { _ = await write("PATCH", "jams/\(c)/info", ["control": control]) }
    }
    func remove(_ uid: String) { guard hosting, let c = code else { return }; Task { _ = await write("DELETE", "jams/\(c)/members/\(uid)") } }
    /// Who added a song; the songs without a name came by themselves.
    @Published private(set) var credit: [String: Credit] = [:]

    // MARK: The host's phone does it
    private func put(_ t: Track, _ by: Credit, next: Bool) {
        let p = Player.shared
        guard Kosher.shared.ok(t) else { return }
        if p.queue.isEmpty { p.play([t]); credit[t.id] = by; return }
        if let i = p.queue.indices.first(where: { $0 > p.index && p.queue[$0].id == t.id }) {
            if credit[t.id] != nil, !next { return }
            p.removeFromQueue(at: i)
        }
        // The queue had run out: this is what plays now.
        let over = !p.isPlaying && !p.loading && p.index == p.queue.count - 1 && p.duration > 5 && p.time >= p.duration - 1
        // After what people chose, before the songs Shir would go on with by itself.
        var i = p.index + 1
        if !next { while p.queue.indices.contains(i), credit[p.queue[i].id] != nil { i += 1 } }
        credit[t.id] = by; p.insertInQueue(t, at: i)
        if over { p.next() }
    }
    private func handle(_ key: String, _ a: Ask) {
        guard done.insert(key).inserted, let c = code else { return }
        Task { _ = await write("DELETE", "jams/\(c)/asks/\(key)") }
        guard members[a.uid] != nil, now - a.at < 120_000 else { return }
        serve(a)
        changed(force: true)        // always an answer, also to "no"
    }
    func serve(_ a: Ask) {
        let p = Player.shared, may = info?.control == true
        func upcoming(_ id: String?) -> Int? { p.queue.indices.first { $0 > p.index && p.listed(p.queue[$0]) == id } ?? p.queue.indices.first { $0 > p.index && p.queue[$0].id == id } }
        switch a.cmd {
        case "add", "next up":
            guard let t = a.track else { return }
            put(t, Credit(uid: a.uid, name: a.name), next: a.cmd == "next up" && may)
        case "start" where may:
            let l = (a.tracks ?? []).filter(Kosher.shared.ok)
            guard let t = a.track, l.contains(where: { $0.id == t.id }) else { return }
            p.play(l, at: l.firstIndex { $0.id == t.id } ?? 0)
        case "pause" where may: p.pause()
        case "play" where may: p.outsideResume()
        case "skip" where may: p.next()
        case "back" where may: p.previous()
        case "seek" where may: if let t = a.time { p.seek(t) }
        case "repeat" where may: p.repeatOne = a.time == 2; p.repeatAll = a.time == 1
        case "shuffle" where may: settleShuffle()
        case "clear" where may: p.clearQueue()
        case "jump" where may: if let i = upcoming(a.id) ?? p.queue.firstIndex(where: { $0.id == a.id }) { p.jump(to: i) }
        case "move" where may: if let i = upcoming(a.id) { p.moveInQueue(from: IndexSet(integer: i), to: upcoming(a.before) ?? p.queue.count) }
        case "drop" where may || credit[a.id ?? ""]?.uid == a.uid: if let i = upcoming(a.id) { p.removeFromQueue(at: i) }
        default: return
        }
    }

    // MARK: Keeping everyone in step
    /// The host's player did something.
    func changed(force: Bool = false) {
        guard hosting else { return }
        Awake.shared.update()
        if force { sent = nil }
        pushing?.cancel()
        pushing = Task { try? await Task.sleep(nanoseconds: 150_000_000); if !Task.isCancelled { await push() } }
    }
    private func push(force: Bool = false) async {
        guard hosting, let c = code else { return }
        let p = Player.shared, lo = max(0, p.index - 3), hi = min(p.queue.count, p.index + 60)
        guard lo < hi else { return }
        let q = Array(p.queue[lo..<hi]), left = Set(p.queue.dropFirst(p.index).map(\.id))
        if credit.keys.contains(where: { !left.contains($0) }) { credit = credit.filter { left.contains($0.key) } }
        let s = State(queue: q.map(Self.whole), index: p.index - lo, time: p.loading ? p.time : p.heard, at: now, isPlaying: p.isPlaying && !p.loading, duration: p.duration,
                      by: q.map { credit[$0.id]?.name ?? "" }, who: q.map { credit[$0.id]?.uid ?? "" }, again: p.repeatOne ? 2 : p.repeatAll ? 1 : 0, loading: p.loading)
        // Only when something other than the clock moved on.
        let start = s.isPlaying ? s.at / 1000 - s.time : s.time
        let sig = s.queue.map(\.id).joined() + "|\(s.index)\(s.isPlaying)\(p.loading)\(s.again ?? 0)\(Int(s.duration))" + (s.who ?? []).joined()
        if !force, let was = sent, was.sig == sig, abs(was.start - start) < 0.25 { return }
        sent = (sig, start); state = s
        if await write("PUT", "jams/\(c)/state", dict(s) ?? [:]) == nil { sent = nil }        // it didn't arrive: again in two seconds
    }
    private func run() {
        stream?.cancel(); beat?.cancel()
        stream = Task { await listen() }
        beat = Task {
            var n = 0, last = Date()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000); n += 1
                if Task.isCancelled { return }
                if Date().timeIntervalSince(last) > 12 { woken = Date() }; last = Date()         // it slept: what it knows is old until it has heard again
                if hosting { Awake.shared.update(); await push(); if n % 15 == 0, let c = code { _ = await write("PUT", "jams/\(c)/info/seen", [".sv": "timestamp"]) } }
                else if guest {
                    if hear { showIt() }
                    // iOS puts the host's Shir to sleep while nothing plays, so a pause may last; music that plays keeps it awake.
                    if let i = info, i.seen > 0, Date().timeIntervalSince(woken) > 25, now - i.seen > (state?.isPlaying == true ? 180_000 : 1_800_000) { close("The Jam has ended.") }
                }
            }
        }
    }
    /// Back in Shir: the connection was closed while it slept.
    private var woken = Date()
    func left() { Awake.shared.update() }          // Shir is leaving the screen
    func woke() { woken = Date(); Awake.shared.update(); if code != nil { run(); if hosting { changed(force: true) } } }
    /// Where the song is now on the host's phone.
    var liveTime: Double { guard let s = state else { return 0 }; return s.isPlaying && s.loading != true ? min(s.duration > 0 ? s.duration : .infinity, s.time + max(0, now - s.at) / 1000) : s.time }

    /// Puts the Jam in this phone's player.
    private func showIt() { guard guest else { return }; locally { place() } }
    private func place() {
        let p = Player.shared
        guard let s = state, let t = s.current else { p.mirrorJam(nil, name: title); return }
        if hear, !quiet, s.isPlaying || p.away == nil, along(s, t) { return }
        // The sound comes from the host's phone only.
        let on = (s.isPlaying || s.loading == true) && !quiet
        p.mirrorJam(Connect.PlayState(queue: s.queue, index: s.index, time: liveTime, at: srvNow(), isPlaying: on, duration: s.duration, again: s.again), name: title)
        if hear, !Library.shared.hasAudio(t.id), !Uploads.isUpload(t.id) { _ = Library.shared.job(for: t.id) }      // on its way for when it starts
    }
    /// "Hear it on this phone too": the same song at the same moment. false: this phone has nothing to play right now.
    private func along(_ s: State, _ t: Track) -> Bool {
        let p = Player.shared
        guard p.away == nil, p.listed(p.current) == t.id || p.current?.id == t.id else {
            // This phone is a breath ahead (its next song already started) or behind (the last one is just ending): let it.
            if p.away == nil, p.isPlaying, let c = p.listed(p.current) {
                if s.queue.indices.contains(s.index + 1), s.queue[s.index + 1].id == c, s.duration > 0, liveTime > s.duration - 4 { return true }
                if s.index > 0, s.queue[s.index - 1].id == c, p.duration - p.heard < 1.5, liveTime < 3 { return true }
            }
            guard s.isPlaying, s.loading != true else { return false }
            p.radio = false; seeks = (t.id, 0)
            p.play(s.queue, at: s.index, from: liveTime + 0.3, playing: true); return true
        }
        p.line(up: s.queue, s.index)
        if let r = s.again { if p.repeatOne != (r == 2) { p.repeatOne = r == 2 }; if p.repeatAll != (r == 1) { p.repeatAll = r == 1 } }
        if p.loading || s.loading == true || p.error != nil { return true }
        if s.isPlaying != p.isPlaying { if !s.isPlaying { p.pause() } else if liveTime < s.duration - 2 { p.resume() }; return true }
        guard s.isPlaying, liveTime < s.duration - 2 else { return true }
        let off = p.heard - liveTime
        if seeks.id != t.id { seeks = (t.id, 0) }
        // Each jump takes this phone a moment; what the last one fell short by is added to the next.
        if abs(off) > 0.2, Date().timeIntervalSince(lastSeek) > 3.5, seeks.n < 4 || abs(off) > 1 {
            if seeks.n > 0, abs(off) < 1.5 { lead = max(0, min(1.5, lead - off)) }
            seeks.n += 1; lastSeek = Date(); p.seek(liveTime + lead, exact: true)
        }
        return true
    }
    private func listen() async {
        var wait: UInt64 = 1
        while !Task.isCancelled, let c = code {
            do {
                let tok = try await Account.shared.token()
                var r = URLRequest(url: URL(string: "\(db)/jams/\(c).json?auth=\(tok)")!); r.setValue("text/event-stream", forHTTPHeaderField: "Accept"); r.timeoutInterval = 3600
                let (bytes, resp) = try await URLSession.shared.bytes(for: r)
                guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                wait = 1; var event = ""
                for try await line in bytes.lines {
                    if line.hasPrefix("event:") { event = line.dropFirst(6).trimmingCharacters(in: .whitespaces) }
                    else if line.hasPrefix("data:") {
                        if event == "auth_revoked" || event == "cancel" { break }
                        if event == "put" || event == "patch" { apply(event, String(line.dropFirst(5))) }
                    }
                    if Task.isCancelled { return }
                }
            } catch {}
            if Task.isCancelled { return }
            try? await Task.sleep(nanoseconds: wait * 1_000_000_000); wait = min(wait * 2, 15)
        }
    }
    private func apply(_ event: String, _ json: String) {
        guard let o = (try? JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)) as? [String: Any], let path = o["path"] as? String else { return }
        let parts = path.split(separator: "/").map(String.init)
        if event == "put" { tree = Self.setting(tree, parts, o["data"]) } else if let d = o["data"] as? [String: Any] { for (k, v) in d { tree = Self.setting(tree, parts + k.split(separator: "/").map(String.init), v) } }
        refresh(whole: parts.isEmpty, state: parts.first == nil || parts.first == "state")
    }
    private func refresh(whole: Bool, state fresh: Bool) {
        guard let i = decode(tree["info"], Info.self) else { if code != nil { close("The Jam has ended.") }; return }
        if i != info { info = i }
        var m: [String: Member] = [:]; for (k, v) in tree["members"] as? [String: Any] ?? [:] { m[k] = decode(v, Member.self) }
        if m != members {
            if !whole, let new = m.first(where: { members[$0.key] == nil && $0.key != me }) { note = "\(new.value.name) joined the Jam" }
            else if !whole, let gone = members.first(where: { m[$0.key] == nil && $0.key != me }) { note = "\(gone.value.name) left the Jam" }
            members = m
        }
        if hosting { for (k, v) in (tree["asks"] as? [String: Any] ?? [:]).sorted(by: { $0.key < $1.key }) { if let a = decode(v, Ask.self) { handle(k, a) } } }
        else {
            if let me, m[me] == nil { close("You're no longer in the Jam."); return }
            guard fresh else { return }
            steered = 0         // the host's phone answered
            let raw = decode(tree["state"], State.self), s = raw.flatMap(seen)
            var by: [String: Credit] = [:]
            if let raw, let n = raw.by, let w = raw.who, n.count == raw.queue.count, w.count == n.count { for (k, t) in raw.queue.enumerated() where !w[k].isEmpty { by[t.id] = Credit(uid: w[k], name: n[k]) } }
            if by != credit { credit = by }
            if s != state || Player.shared.away == nil { state = s }
            showIt()
        }
    }
    /// The Jam as this phone may show it: songs its own filter doesn't let through (Female Music off, say) are left out.
    private func seen(_ s: State) -> State? {
        guard let t = s.current, Kosher.shared.ok(t) else { return nil }
        var s = s; let before = s.queue.prefix(s.index).filter(Kosher.shared.ok)
        s.queue = before + [t] + s.queue.dropFirst(s.index + 1).filter(Kosher.shared.ok); s.index = before.count
        s.by = nil; s.who = nil         // kept in `credit`
        return s
    }
    #if DEBUG
    /// The tests' pretend Jam: what the database would say.
    func lab(_ json: String, host: Bool = false) {
        if code == nil { if !host { Player.shared.keepOwn() }; code = "LABLABLA"; info = Info(host: host ? "lab" : "h", hostName: "Sarah Levi", together: false, control: true, seen: 0, v: 2); ready = true }
        if !json.isEmpty { apply("put", json) }
    }
    #endif
    /// The database drops empty lists, and a song without its artists couldn't be read again.
    private static func whole(_ t: Track) -> Track { var t = t; if t.artists.isEmpty { t.artists = [ArtistRef(name: "", id: "")] }; return t }
    private static func setting(_ t: [String: Any], _ path: [String], _ v: Any?) -> [String: Any] {
        guard let f = path.first else { return v as? [String: Any] ?? [:] }
        var t = t
        if path.count == 1 { if v == nil || v is NSNull { t[f] = nil } else { t[f] = v } } else { t[f] = setting(t[f] as? [String: Any] ?? [:], Array(path.dropFirst()), v) }
        return t
    }
    /// Three quick looks at the server's clock; the fastest answer is the most exact one.
    private func setClock() async {
        guard let c = code, let uid = Account.shared.uid else { return }
        var best = Double.infinity
        for _ in 0..<3 {
            let t0 = Date().timeIntervalSince1970 * 1000
            guard let t = await write("PUT", hosting ? "jams/\(c)/info/seen" : "jams/\(c)/members/\(uid)/joined", [".sv": "timestamp"]) as? Double, code == c else { return }
            let t1 = Date().timeIntervalSince1970 * 1000
            if t1 - t0 < best { best = t1 - t0; ahead = t - (t0 + t1) / 2 }
        }
        if hosting { changed() } else { showIt() }
    }
    private func clockFrom(_ back: Any, _ key: String = "seen") { if let t = (back as? [String: Any])?[key] as? Double { ahead = t - Date().timeIntervalSince1970 * 1000 } }
    private func dict<T: Encodable>(_ v: T) -> [String: Any]? { (try? JSONEncoder().encode(v)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }
    private func decode<T: Decodable>(_ v: Any?, _ type: T.Type) -> T? { guard let v, JSONSerialization.isValidJSONObject(v), let d = try? JSONSerialization.data(withJSONObject: v) else { return nil }; return try? JSONDecoder().decode(T.self, from: d) }
    private func read(_ path: String) async -> Any? { await send("GET", path, nil) }
    private func write(_ m: String, _ path: String, _ body: [String: Any]? = nil) async -> Any? { await send(m, path, body) }
    private func send(_ m: String, _ path: String, _ body: [String: Any]?) async -> Any? {
        guard let tok = try? await Account.shared.token(), let u = URL(string: "\(db)/\(path).json?auth=\(tok)") else { return nil }
        var r = URLRequest(url: u); r.httpMethod = m; r.timeoutInterval = 12
        if let body { r.httpBody = try? JSONSerialization.data(withJSONObject: body) }
        guard let (d, resp) = try? await URLSession.shared.data(for: r) else { return nil }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { Backend.shared.addLog("jam: HTTP \(code) \(m) \(path.split(separator: "/").dropFirst(2).joined(separator: "/"))"); return nil }
        let o = try? JSONSerialization.jsonObject(with: d, options: .fragmentsAllowed)
        return m == "GET" && (o == nil || o is NSNull) ? nil : o ?? true
    }

    // MARK: Phones close by (Bluetooth and Wi-Fi, no pairing)
    private func advertise() {
        ad?.stopAdvertisingPeer(); guard let c = code, hosting else { return }
        ad = MCNearbyServiceAdvertiser(peer: peer, discoveryInfo: ["c": c, "h": String((info?.hostName ?? "").prefix(40))], serviceType: "shir-jam")
        ad?.startAdvertisingPeer()
    }
    func look(_ on: Bool) {
        if on, code == nil, browser == nil { near = []; browser = MCNearbyServiceBrowser(peer: peer, serviceType: "shir-jam"); browser?.delegate = self; browser?.startBrowsingForPeers() }
        if !on { browser?.stopBrowsingForPeers(); browser = nil; near = [] }
    }
    func qr(_ s: String) -> UIImage? {
        let f = CIFilter.qrCodeGenerator(); f.message = Data(s.utf8); f.correctionLevel = "M"
        guard let o = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 14, y: 14)), let c = CIContext().createCGImage(o, from: o.extent) else { return nil }
        return UIImage(cgImage: c)
    }
}
extension Jam: MCNearbyServiceBrowserDelegate {
    nonisolated func browser(_ b: MCNearbyServiceBrowser, foundPeer p: MCPeerID, withDiscoveryInfo d: [String: String]?) {
        guard let c = d?["c"], c.count == 8 else { return }; let h = d?["h"] ?? p.displayName
        Task { @MainActor in if !Jam.shared.near.contains(where: { $0.code == c }) { Jam.shared.near.append(Near(code: c, host: h, peer: p)) } }
    }
    nonisolated func browser(_ b: MCNearbyServiceBrowser, lostPeer p: MCPeerID) { Task { @MainActor in Jam.shared.near.removeAll { $0.peer == p } } }
    nonisolated func browser(_ b: MCNearbyServiceBrowser, didNotStartBrowsingForPeers e: Error) { Task { @MainActor in Backend.shared.addLog("jam: can't look for phones nearby: \(e.localizedDescription)") } }
}
