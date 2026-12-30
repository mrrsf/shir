import Foundation
import UIKit

/// "Play on other devices" (like Spotify Connect), through the Firebase Realtime Database:
///   users/{uid}/devices/{deviceId}  = name, model, lastSeen, and what it's playing (state)
///   users/{uid}/commands/{deviceId} = the last command sent to that device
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
        var again: Int? = nil         // repeat: 0 off, 1 everything, 2 this song
        var current: Track? { queue.indices.contains(index) ? queue[index] : nil }
        /// Where the song is now, counting the time since the report.
        var liveTime: Double { isPlaying ? min(duration > 0 ? duration : .infinity, time + (Date().timeIntervalSince1970 * 1000 - at) / 1000) : time }
    }
    struct Device: Codable, Identifiable, Equatable {
        var id: String = ""
        var name: String
        var model: String
        var lastSeen: Double
        var state: PlayState?
        var online: Bool { Date().timeIntervalSince1970 * 1000 - lastSeen < 90_000 }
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
        let s = PlayState(queue: Array(q[lo..<hi]), index: i - lo, time: time, at: Date().timeIntervalSince1970 * 1000, isPlaying: playing, duration: duration, shuffle: Player.shared.shuffle)
        send(take ? "take" : "queue", to: id, state: s)
    }
    /// The other device that's playing right now, when this one isn't (shown as "Playing on …").
    var remote: Device? {
        guard !Player.shared.here else { return nil }
        return devices.filter { $0.online && $0.state?.isPlaying == true }.max { $0.lastSeen < $1.lastSeen }
            ?? devices.first { $0.id == lastRemote && $0.online && $0.state?.current != nil }        // paused there: still the one you're controlling
    }
    private var lastRemote: String?
    private(set) var lastSent = ""         // the last command sent (for the tests)
    // One song at a time per account: whoever starts last plays, the others are paused.
    private var wasPlaying = false, claimed = Date.distantPast, told = Set<String>()
    private func claim() {
        guard Player.shared.away == nil, Player.shared.isPlaying, Date().timeIntervalSince(claimed) < 6 else { return }
        for d in devices where d.online && d.state?.isPlaying == true && !told.contains(d.id) && (d.state?.at ?? 0) < claimed.timeIntervalSince1970 * 1000 + 500 { told.insert(d.id); send("pause", to: d.id) }
    }
    var me: String { Account.shared.deviceId }
    let myName: String = UIDevice.current.name == "iPhone" ? "iPhone (\(UIDevice.current.model))" : UIDevice.current.name

    private var stream: Task<Void, Never>?
    private var heartbeat: Task<Void, Never>?
    private var lastCommandAt = UserDefaults.standard.double(forKey: "connectLastCmd")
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
        if stream == nil { stream = Task { await self.listen() } }
        if heartbeat == nil {
            heartbeat = Task { @MainActor in
                while !Task.isCancelled {
                    await self.report()
                    try? await Task.sleep(nanoseconds: 30_000_000_000)
                    self.sync()          // a device that's gone quiet isn't playing any more
                }
            }
        }
    }
    func stop() { stream?.cancel(); stream = nil; heartbeat?.cancel(); heartbeat = nil; devices = []; tree = [:] }
    /// In the background the connection closes, but what's shown stays until it's back and says otherwise.
    private func sleep() { quiet = true; stop(); quiet = false }
    private func backgrounded() {
        // Keep going while music plays (so other phones can see and control it); otherwise close the connection.
        if !Player.shared.here { Task { await report(); if UIApplication.shared.applicationState == .background { sleep() } } }
    }

    // MARK: Reporting

    func playbackChanged() {
        let on = Player.shared.isPlaying && Player.shared.away == nil
        if on, !wasPlaying { claimed = Date(); told = []; lastRemote = nil; start(); claim() }       // also from the Lock Screen, when the connection was closed
        wasPlaying = on
        reportTask?.cancel()
        reportTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            if !Task.isCancelled { await self.report() }
        }
    }
    private func myState() -> PlayState? {
        let p = Player.shared
        guard p.away == nil, p.current != nil else { return nil }          // what's playing on another device is that device's to tell
        // Only send the songs around the current one (keeps it small).
        let lo = max(0, p.index - 5), hi = min(p.queue.count, p.index + 50)
        return PlayState(queue: Array(p.queue[lo..<hi]), index: p.index - lo, time: p.time,
                         at: Date().timeIntervalSince1970 * 1000, isPlaying: p.isPlaying, duration: p.duration, shuffle: p.shuffle, again: p.repeatOne ? 2 : p.repeatAll ? 1 : 0)
    }
    private func report() async {
        guard let uid = Account.shared.uid else { return }
        var d = Device(name: myName, model: UIDevice.current.model, lastSeen: Date().timeIntervalSince1970 * 1000, state: myState())
        d.id = me
        await put("users/\(uid)/devices/\(me)", d)
    }

    // MARK: Commands

    /// Moves playback from this phone to `device` (or tells it to play `state`).
    func transfer(to device: Device) {
        guard let st = myState() ?? device.state else { return }
        var s = st; s.isPlaying = true; s.at = Date().timeIntervalSince1970 * 1000
        send("take", to: device.id, state: s)
        Player.shared.pause()
    }
    /// Takes over what another device is playing and plays it here.
    func playHere(from device: Device) {
        guard var s = device.state else { return }
        s.time = s.liveTime
        send("pause", to: device.id)
        Player.shared.play(s.queue, at: s.index, from: s.time, playing: true)
    }
    /// Moves what `a` plays to `b` (neither of them this phone).
    func move(from a: Device, to b: Device) {
        guard var s = a.state else { return }
        s.time = s.liveTime; s.isPlaying = true; s.at = Date().timeIntervalSince1970 * 1000
        send("take", to: b.id, state: s); send("pause", to: a.id)
    }
    func send(_ cmd: String, to id: String, state: PlayState? = nil, time: Double? = nil) {
        guard let uid = Account.shared.uid ?? (Lab.on ? "lab" : nil) else { return }
        lastSent = cmd
        let c = Command(cmd: cmd, at: Date().timeIntervalSince1970 * 1000, from: me, state: state, time: time)
        Task { await put("users/\(uid)/commands/\(id)", c) }
        // Show the change straight away instead of waiting for the other phone's report.
        if let i = devices.firstIndex(where: { $0.id == id }), var s = devices[i].state {
            switch cmd {
            case "pause": s.time = s.liveTime; s.isPlaying = false
            case "resume": s.at = c.at; s.isPlaying = true
            case "seek": s.time = time ?? s.time; s.at = c.at
            case "shuffle": s.shuffle = time == 1
            case "repeat": s.again = Int(time ?? 0)
            case "take", "queue": if let n = state { s = n }
            default: break
            }
            devices[i].state = s
        }
    }
    private func handle(_ c: Command) {
        guard c.at > lastCommandAt, c.from != me, Date().timeIntervalSince1970 * 1000 - c.at < 120_000 else { return }
        lastCommandAt = c.at; UserDefaults.standard.set(c.at, forKey: "connectLastCmd")
        let p = Player.shared
        switch c.cmd {
        case "take":
            if let s = c.state, p.outsidePlayAllowed { p.play(s.queue, at: s.index, from: s.liveTime, playing: s.isPlaying) }
        // Meant for what plays on this phone, never passed on to yet another device.
        case _ where p.away != nil: break
        case "pause": p.pause()
        case "resume": p.outsideResume()
        case "next": p.next()
        case "previous": p.previous()
        case "seek": if let t = c.time { p.seek(t) }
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
        r.httpMethod = "PUT"; r.httpBody = body
        _ = try? await URLSession.shared.data(for: r)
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
        if devs != devices { devices = devs }
        if let r = devs.first(where: { $0.online && $0.state?.isPlaying == true }), !Player.shared.here { lastRemote = r.id }
        claim()
        if changed.first == "commands" || changed.isEmpty, let c = decode((tree["commands"] as? [String: Any])?[me], Command.self) { handle(c) }
    }
}
