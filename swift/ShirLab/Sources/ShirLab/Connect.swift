import Foundation
import UIKit
import AVFoundation

/// The server's clock minus this phone's (ms). Everything phones tell each other is in the server's time: two phones' own clocks differ.
var shirAhead = 0.0
func srvNow() -> Double { Date().timeIntervalSince1970 * 1000 + shirAhead }

/// "Play on other devices" (like Spotify Connect), through the Firebase Realtime Database:
///   users/{uid}/devices/{deviceId}  = name, model, lastSeen, and what it's playing (state)
///   users/{uid}/commands/{deviceId} = the last command sent to that device
///   users/{uid}/active              = which device plays for this account, and since when (the server's time)
/// "active" decides, never a guess from old reports: a phone that starts playing writes its name there, and any other one that
/// still plays sees it and stops. So the phone you chose stays the one, until you choose another.
/// (The Watch and Android don't know "active" yet; they're told to pause, as before.)
/// Every signed-in device keeps one streaming connection open (server-sent events), so changes arrive instantly
/// with no polling. Only the account's own devices can see each other (database rules).
@MainActor
final class Connect: ObservableObject {
    static let shared = Connect()
    private let db = "https://live.shir.invalid"

    struct PlayState: Codable, Equatable {
        var queue: [Track]
        var index: Int
        var time: Double
        var at: Double          // when `time` was measured (ms since 1970)
        var isPlaying: Bool
        var duration: Double
        var shuffle: Bool? = nil      // (older versions don't say)
        var sing: Double? = nil, singNote: String? = nil      // Sing on: how loud the singer is, and what it says
        var again: Int? = nil         // repeat: 0 off, 1 everything, 2 this song
        var current: Track? { queue.indices.contains(index) ? queue[index] : nil }
        /// Where the song is now, counting the time since the report.
        var liveTime: Double { isPlaying ? min(duration > 0 ? duration : .infinity, time + max(0, srvNow() - at) / 1000) : time }
    }
    struct Device: Codable, Identifiable, Equatable {
        var id: String = ""
        var name: String
        var model: String
        var lastSeen: Double
        var state: PlayState?
        var v: Int? = nil             // 2: goes by "active"
        var online: Bool { srvNow() - lastSeen < 90_000 }
    }
    struct Command: Codable { var cmd: String; var at: Double; var from: String; var state: PlayState?; var time: Double? }

    @Published private(set) var devices: [Device] = [] { didSet { if !quiet { sync() } } }         // other devices of this account
    private var quiet = false
    /// The player shows what the other device plays, as if it were this phone's own.
    func sync() { Player.shared.mirror(remote) }
    /// A button pressed on this phone while another device plays.
    func tell(_ cmd: String, time: Double? = nil) { if let id = Player.shared.away?.id { send(cmd, to: id, time: time) } }
    /// What's coming up there was changed here. `take`: and it goes to this song now.
    func tellQueue(_ q: [Track], _ i: Int, time: Double, playing: Bool, duration: Double, take: Bool = false) {
        guard let id = Player.shared.away?.id else { return }
        let lo = max(0, i - 5), hi = min(q.count, i + 50)
        let s = PlayState(queue: Array(q[lo..<hi]), index: i - lo, time: time, at: srvNow(), isPlaying: playing, duration: duration, shuffle: Player.shared.shuffle)
        send(take ? "take" : "queue", to: id, state: s)
    }
    /// The other device this phone's player shows and controls: the one that has the music, playing or paused.
    var remote: Device? {
        guard !Player.shared.here else { return nil }
        let chosen = devices.first { $0.id == active?.id && $0.id != me && $0.online && $0.state?.current != nil }
        if let chosen, chosen.state?.isPlaying == true { return chosen }
        // Only a Watch or Android may play without being the chosen one; what a newer phone last reported may be out of date.
        return devices.filter { $0.v == nil && $0.online && $0.state?.isPlaying == true }.max { $0.lastSeen < $1.lastSeen }
            ?? chosen ?? devices.first { $0.id == lastRemote && $0.v == nil && $0.online && $0.state?.current != nil }        // paused there: still the one you're controlling
    }
    private var lastRemote: String?
    private(set) var lastSent = ""         // the last command sent (for the tests)

    // MARK: One device has the music
    struct Active: Equatable { var id: String; var at: Double }
    @Published private(set) var active: Active?
    private var wasHere = false, since = 0.0, claiming = false, told = Set<String>(), started = Date.distantPast
    /// Set when iOS lets the music go on after a phone call: that isn't you choosing this phone again.
    var goingOn = false
    private func adopt(_ a: Active) { if a.at >= (active?.at ?? 0), a != active { active = a } }
    /// This phone plays: is it the one that should?
    private func settle() {
        guard Player.shared.here, !claiming, active?.id != me else { return }
        if let a = active, a.at > since, devices.contains(where: { $0.id == a.id && $0.online }) {
            Backend.shared.addLog("connect: another device has the music now, stopping here")
            Player.shared.pause(); sync(); return
        }
        claiming = true
        Task {
            let at = await claim(); claiming = false
            if let at { adopt(Active(id: me, at: at)); since = at; settle() }
            else if Player.shared.here { try? await Task.sleep(nanoseconds: 4_000_000_000); settle() }         // no internet: again in a moment
        }
    }
    private func claim() async -> Double? {
        guard let uid = Account.shared.uid else { return Lab.on ? srvNow() : nil }
        return ((await raw("users/\(uid)/active", ["id": me, "at": [".sv": "timestamp"]])) as? [String: Any])?["at"] as? Double
    }
    /// The Watch and Android are told to pause, once, when the music starts here.
    private func hushOld() {
        guard Player.shared.here, Date().timeIntervalSince(started) < 6 else { return }
        for d in devices where d.v == nil && d.online && d.state?.isPlaying == true && !told.contains(d.id) && (d.state?.at ?? 0) < since + 500 { told.insert(d.id); send("pause", to: d.id) }
    }
    var me: String { Account.shared.deviceId }
    let myName: String = UIDevice.current.name == "iPhone" ? "iPhone (\(UIDevice.current.model))" : UIDevice.current.name

    private var stream: Task<Void, Never>?
    private var heartbeat: Task<Void, Never>?
    private var lastCommand = UserDefaults.standard.string(forKey: "connectLastKey") ?? ""
    private var heard: [String: Date] = [:], sending: Task<Void, Never>?, clockSet = false
    private var tree: [String: Any] = [:]
    private var reportTask: Task<Void, Never>?

    init() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Connect.shared.start() }
        }
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Connect.shared.backgrounded() }
        }
        Task { @MainActor in try? await Task.sleep(nanoseconds: 1_500_000_000); self.start() }
    }

    /// Opens the live connection and starts reporting this device (only while signed in).
    func start() {
        guard Account.shared.signedIn else { stop(); return }
        if !clockSet { clockSet = true; Task { await setClock() } }
        if stream == nil { stream = Task { await self.listen() } }
        if heartbeat == nil {
            heartbeat = Task { @MainActor in
                while !Task.isCancelled {
                    await self.report()
                    try? await Task.sleep(nanoseconds: 30_000_000_000)
                    if Task.isCancelled { return }
                    self.sync()          // a device that's gone quiet isn't playing any more
                    self.settle(); self.rest()
                }
            }
        }
    }
    func stop() { stream?.cancel(); stream = nil; heartbeat?.cancel(); heartbeat = nil; devices = []; tree = [:]; if !quiet { active = nil; clockSet = false } }
    /// In the background the connection closes, but what's shown stays until it's back and says otherwise.
    private func sleep() { quiet = true; stop(); quiet = false }
    private func backgrounded() { rest() }
    /// In the background with nothing playing, iOS stops this phone within seconds and it can't be reached any more. If it has the
    /// account's music (paused) and you could be controlling it from another device, it's kept awake a while; otherwise it says
    /// it's gone, so nobody waits for an answer from it.
    private func rest() {
        guard UIApplication.shared.applicationState == .background, !Player.shared.here, !Awake.shared.update(), stream != nil else { return }
        let bg = UIApplication.shared.beginBackgroundTask()
        Task {
            await report(gone: true)
            if UIApplication.shared.applicationState != .active, !Player.shared.here { sleep() } else { await report() }
            UIApplication.shared.endBackgroundTask(bg)
        }
    }
    /// Paused here, and another of your devices is open and could press play.
    var awaited: Bool { active?.id == me && Player.shared.away == nil && Player.shared.current != nil && devices.contains { $0.online } }

    // MARK: Reporting

    /// `chosen`: a song was started here that didn't follow by itself from another one playing here.
    func playbackChanged(chosen: Bool = false) {
        let on = Player.shared.here
        if on, chosen || !wasHere {       // also from the Lock Screen, when the connection was closed
            if !goingOn || since == 0 { since = srvNow() }
            started = Date(); told = []; lastRemote = nil; trouble = nil
            wasHere = true; start(); settle(); hushOld()
        }
        goingOn = false; wasHere = Player.shared.here
        _ = Awake.shared.update()
        reportTask?.cancel()
        reportTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 300_000_000)
            if !Task.isCancelled { await self.report(); self.rest() }
        }
    }
    private func myState() -> PlayState? {
        let p = Player.shared
        guard p.away == nil, p.current != nil else { return nil }          // what's playing on another device is that device's to tell
        // Only send the songs around the current one (keeps it small).
        let lo = max(0, p.index - 5), hi = min(p.queue.count, p.index + 50)
        let sing = Sing.shared.on && !Sing.shared.far
        return PlayState(queue: Array(p.queue[lo..<hi]), index: p.index - lo, time: p.time,
                         at: srvNow(), isPlaying: p.here, duration: p.duration, shuffle: p.shuffle, sing: sing ? Sing.shared.level : nil, singNote: sing && Sing.shared.note != "Sing" ? Sing.shared.note : nil, again: p.repeatOne ? 2 : p.repeatAll ? 1 : 0)
    }
    private func report(gone: Bool = false) async {
        guard let uid = Account.shared.uid else { return }
        var d = Device(name: myName, model: UIDevice.current.model, lastSeen: gone ? 0 : srvNow(), state: myState(), v: 2)
        d.id = me
        await put("users/\(uid)/devices/\(me)", d)
    }

    // MARK: Commands

    /// The device you chose, until it has the music. This phone plays on meanwhile, so it's never silent because the other one is asleep.
    @Published private(set) var moving: String?
    @Published var trouble: String?
    private func hand(_ s: PlayState, to d: Device) {
        trouble = nil; moving = d.id
        send("take", to: d.id, state: s)
        Task {
            try? await Task.sleep(nanoseconds: 9_000_000_000)
            guard moving == d.id else { return }
            moving = nil; trouble = "\(d.name) isn’t answering. Open Shir there and try again."
            send("none", to: d.id)          // so it doesn't start by itself later
        }
    }
    /// Moves playback from this phone to `device` (or tells it to play `state`).
    func transfer(to device: Device) {
        guard let st = myState() ?? device.state else { return }
        var s = st; s.isPlaying = true; s.at = srvNow()
        if device.v != nil { hand(s, to: device); return }
        send("take", to: device.id, state: s)
        Player.shared.pause()
    }
    /// Takes over what another device is playing and plays it here.
    func playHere(from device: Device) {
        guard var s = device.state else { return }
        s.time = s.liveTime; moving = nil
        if device.v == nil { send("pause", to: device.id) }
        Player.shared.play(s.queue, at: s.index, from: s.time, playing: true)
    }
    /// Moves what `a` plays to `b` (neither of them this phone).
    func move(from a: Device, to b: Device) {
        guard var s = a.state else { return }
        s.time = s.liveTime; s.isPlaying = true; s.at = srvNow()
        if b.v != nil { hand(s, to: b) } else { send("take", to: b.id, state: s); send("pause", to: a.id) }
    }
    func send(_ cmd: String, to id: String, state: PlayState? = nil, time: Double? = nil) {
        guard let uid = Account.shared.uid ?? (Lab.on ? "lab" : nil) else { return }
        lastSent = cmd
        let c = Command(cmd: cmd, at: srvNow(), from: me, state: state, time: time)
        // One after the other: two at once could arrive the wrong way round.
        let before = sending; sending = Task { await before?.value; await put("users/\(uid)/commands/\(id)", c) }
        if moving != id { expectAnswer(id) }
        // Show the change straight away instead of waiting for the other phone's report.
        if moving != id, let i = devices.firstIndex(where: { $0.id == id }), var s = devices[i].state {
            switch cmd {
            case "pause": s.time = s.liveTime; s.isPlaying = false
            case "resume": s.at = c.at; s.isPlaying = true
            case "seek": s.time = time ?? s.time; s.at = c.at
            case "shuffle": s.shuffle = time == 1
            case "sing": s.sing = (time ?? -1) < 0 ? nil : time; if s.sing == nil { s.singNote = nil } else if devices[i].state?.sing == nil { s.singNote = Sing.wait }
            case "repeat": s.again = Int(time ?? 0)
            case "take", "queue": if let n = state { s = n }
            default: break
            }
            devices[i].state = s
        }
    }
    /// The device you're controlling has to react; when it can't (no battery, no internet), your song stays here, ready to play.
    private func expectAnswer(_ id: String) {
        guard !Lab.on, let d = devices.first(where: { $0.id == id }), d.v != nil else { return }
        let asked = Date()
        Task {
            try? await Task.sleep(nanoseconds: 9_000_000_000)
            guard (heard[id] ?? .distantPast) < asked, Player.shared.away?.id == id, let i = devices.firstIndex(where: { $0.id == id }) else { return }
            devices[i].lastSeen = 0
            Player.shared.error = "\(d.name) isn’t answering. Tap play to hear it here"
        }
    }
    private func handle(_ c: Command) {
        let key = "\(c.from) \(c.at) \(c.cmd)"
        guard key != lastCommand, c.from != me else { return }
        lastCommand = key; UserDefaults.standard.set(key, forKey: "connectLastKey")
        guard abs(srvNow() - c.at) < (c.cmd == "take" ? 45_000 : 120_000) else { return }
        defer { playbackChanged() }         // always an answer
        let p = Player.shared
        switch c.cmd {
        case "take":
            if let s = c.state, p.outsidePlayAllowed, !Jam.shared.guest {
                if let v = s.shuffle, v != p.shuffle { p.shuffle = v }
                if let r = s.again { p.repeatOne = r == 2; p.repeatAll = r == 1 }
                p.play(s.queue, at: s.index, from: s.liveTime, playing: s.isPlaying)
            }
        // Meant for what plays on this phone, never passed on to yet another device.
        case _ where p.away != nil: break
        case "pause": p.pause()
        case "resume": p.outsideResume()
        case "next": p.next()
        case "previous": p.previous()
        case "seek": if let t = c.time { p.seek(t) }
        case "sing": Sing.shared.asked(c.time ?? -1)
        case "shuffle": p.shuffle = c.time == 1; playbackChanged()
        case "repeat": p.repeatOne = c.time == 2; p.repeatAll = c.time == 1; playbackChanged()
        case "queue": if let s = c.state, let cur = p.current, let i = s.queue.firstIndex(where: { $0.id == cur.id }) { p.queue = Array(p.queue.prefix(p.index)) + s.queue[i...]; playbackChanged() }
        default: break
        }
    }

    // MARK: Realtime Database (REST + server-sent events)

    private func put<T: Encodable>(_ path: String, _ value: T) async {
        guard let tok = try? await Account.shared.token(), let body = try? JSONEncoder().encode(value) else { return }
        var r = URLRequest(url: URL(string: "\(db)/\(path).json?auth=\(tok)")!)
        r.httpMethod = "PUT"; r.httpBody = body; r.timeoutInterval = 10
        _ = try? await URLSession.shared.data(for: r)
    }
    private func raw(_ path: String, _ body: [String: Any]) async -> Any? {
        guard let tok = try? await Account.shared.token(), let u = URL(string: "\(db)/\(path).json?auth=\(tok)") else { return nil }
        var r = URLRequest(url: u); r.httpMethod = "PUT"; r.httpBody = try? JSONSerialization.data(withJSONObject: body); r.timeoutInterval = 10
        guard let (d, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: d, options: .fragmentsAllowed)
    }
    private func setClock() async {
        guard let uid = Account.shared.uid else { clockSet = false; return }
        var best = Double.infinity
        for _ in 0..<2 {        // the second time the connection is already open
            let t0 = Date().timeIntervalSince1970 * 1000
            guard let t = await raw("users/\(uid)/clock/\(me)", [".sv": "timestamp"]) as? Double else { clockSet = false; return }
            let t1 = Date().timeIntervalSince1970 * 1000
            if t1 - t0 < best { best = t1 - t0; shirAhead = t - (t0 + t1) / 2 }
        }
        await report()
    }

    private func listen() async {
        var backoff: UInt64 = 1
        while !Task.isCancelled, let uid = Account.shared.uid {
            do {
                let tok = try await Account.shared.token()
                var r = URLRequest(url: URL(string: "\(db)/users/\(uid).json?auth=\(tok)")!)
                r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                r.timeoutInterval = 3600
                let (bytes, resp) = try await URLSession.shared.bytes(for: r)
                guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                backoff = 1
                var event = ""
                for try await line in bytes.lines {
                    if line.hasPrefix("event:") { event = line.dropFirst(6).trimmingCharacters(in: .whitespaces) }
                    else if line.hasPrefix("data:") {
                        let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if event == "auth_revoked" || event == "cancel" { break }   // token expired: reconnect with a fresh one
                        if event == "put" || event == "patch" { apply(event, data) }
                    }
                }
            } catch {}
            if Task.isCancelled { return }
            try? await Task.sleep(nanoseconds: backoff * 1_000_000_000)
            backoff = min(backoff * 2, 30)
        }
    }

    func apply(_ event: String, _ json: String) {
        guard let o = (try? JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)) as? [String: Any],
              let path = o["path"] as? String else { return }
        let parts = path.split(separator: "/").map(String.init)
        let data = o["data"]
        if event == "put" { tree = Self.setting(tree, parts, data) }
        else if let d = data as? [String: Any] { for (k, v) in d { tree = Self.setting(tree, parts + k.split(separator: "/").map(String.init), v) } }
        refresh(changed: parts)
    }
    private static func setting(_ t: [String: Any], _ path: [String], _ v: Any?) -> [String: Any] {
        guard let first = path.first else { return (v as? [String: Any]) ?? [:] }
        var t = t
        if path.count == 1 { if v == nil || v is NSNull { t[first] = nil } else { t[first] = v } }
        else { t[first] = setting((t[first] as? [String: Any]) ?? [:], Array(path.dropFirst()), v) }
        return t
    }
    private func refresh(changed: [String]) {
        func decode<T: Decodable>(_ v: Any?, _ type: T.Type) -> T? {
            guard let v, let d = try? JSONSerialization.data(withJSONObject: v) else { return nil }
            return try? JSONDecoder().decode(T.self, from: d)
        }
        let devs = (tree["devices"] as? [String: Any] ?? [:]).compactMap { (k, v) -> Device? in
            guard k != me, var d = decode(v, Device.self) else { return nil }; d.id = k; return d
        }.sorted { $0.name < $1.name }
        if changed.isEmpty { for d in devs { heard[d.id] = Date() } } else if changed.count > 1, changed[0] == "devices" { heard[changed[1]] = Date() }
        if changed.isEmpty || changed.first == "active" {
            if let a = tree["active"] as? [String: Any], let id = a["id"] as? String, let at = a["at"] as? Double { adopt(Active(id: id, at: at)) }
        }
        if let m = moving, active?.id == m { moving = nil }
        if devs != devices { devices = devs } else if changed.first == "active" { sync() }
        if let r = devs.first(where: { $0.v == nil && $0.online && $0.state?.isPlaying == true }), !Player.shared.here { lastRemote = r.id }
        settle(); hushOld()
        if changed.first == "commands" || changed.isEmpty, let c = decode((tree["commands"] as? [String: Any])?[me], Command.self) { handle(c) }
    }
}

/// iOS puts Shir to sleep soon after the music is paused, and then nobody's "play" can reach this phone any more. While a Jam waits
/// on it, or another of your devices controls it, a silent sound keeps it awake, up to half an hour.
@MainActor final class Awake {
    static let shared = Awake()
    private var silent: AVAudioPlayer?, waiting: Date?, over = false
    /// Whether it's being kept awake.
    @discardableResult func update() -> Bool {
        let p = Player.shared
        guard !p.here, UIApplication.shared.applicationState != .active, Jam.shared.hosting || Connect.shared.awaited else {
            waiting = nil; over = false; silent?.stop(); silent = nil; return false
        }
        if waiting == nil { waiting = Date() }
        // Something else plays now (another app, a call): never in its way, and never again until the music here has played.
        if let s = silent, !s.isPlaying { over = true }
        if !over, Date().timeIntervalSince(waiting!) > 1800 { over = true }
        if over || (silent == nil && AVAudioSession.sharedInstance().isOtherAudioPlaying) { over = true; silent?.stop(); silent = nil; return false }
        if silent != nil { return true }
        func n(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        func w(_ v: UInt16) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        let size: UInt32 = 16000
        var d = Data("RIFF".utf8) + n(36 + size); d += Data("WAVEfmt ".utf8) + n(16); d += w(1) + w(1); d += n(8000) + n(16000); d += w(2) + w(16); d += Data("data".utf8) + n(size); d += Data(count: Int(size))
        silent = try? AVAudioPlayer(data: d); silent?.numberOfLoops = -1
        try? AVAudioSession.sharedInstance().setActive(true)
        if silent?.play() != true { Backend.shared.addLog("couldn't stay awake"); silent = nil; over = true }
        return silent != nil
    }
}
