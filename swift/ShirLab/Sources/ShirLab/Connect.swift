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
    private let db = "https://shir-admin-default-rtdb.firebaseio.com"

    struct PlayState: Codable, Equatable {
        var queue: [Track]
        var index: Int
        var time: Double
        var at: Double          // when `time` was measured (ms since 1970)
        var isPlaying: Bool
        var duration: Double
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

    @Published private(set) var devices: [Device] = []          // other devices of this account
    /// The other device that's playing right now, when this one isn't (shown as "Playing on …").
    var remote: Device? {
        guard !Player.shared.isPlaying else { return nil }
        return devices.filter { $0.online && $0.state?.isPlaying == true }.max { $0.lastSeen < $1.lastSeen }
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
                }
            }
        }
    }
    func stop() { stream?.cancel(); stream = nil; heartbeat?.cancel(); heartbeat = nil; devices = []; tree = [:] }
    private func backgrounded() {
        // Keep going while music plays (so other phones can see and control it); otherwise close the connection.
        if !Player.shared.isPlaying { Task { await report(); stop() } }
    }

    // MARK: Reporting

    func playbackChanged() {
        reportTask?.cancel()
        reportTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            if !Task.isCancelled { await self.report() }
        }
    }
    private func myState() -> PlayState? {
        let p = Player.shared
        guard p.current != nil else { return nil }
        // Only send the songs around the current one (keeps it small).
        let lo = max(0, p.index - 5), hi = min(p.queue.count, p.index + 50)
        return PlayState(queue: Array(p.queue[lo..<hi]), index: p.index - lo, time: p.time,
                         at: Date().timeIntervalSince1970 * 1000, isPlaying: p.isPlaying, duration: p.duration)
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
    func send(_ cmd: String, to id: String, state: PlayState? = nil, time: Double? = nil) {
        guard let uid = Account.shared.uid else { return }
        let c = Command(cmd: cmd, at: Date().timeIntervalSince1970 * 1000, from: me, state: state, time: time)
        Task { await put("users/\(uid)/commands/\(id)", c) }
        // Show the change straight away instead of waiting for the other phone's report.
        if let i = devices.firstIndex(where: { $0.id == id }), var s = devices[i].state {
            switch cmd {
            case "pause": s.time = s.liveTime; s.isPlaying = false
            case "resume": s.at = c.at; s.isPlaying = true
            case "seek": s.time = time ?? s.time; s.at = c.at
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
        case "pause": p.pause()
        case "resume": p.outsideResume()
        case "next": p.next()
        case "previous": p.previous()
        case "seek": if let t = c.time { p.seek(t) }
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

    private func apply(_ event: String, _ json: String) {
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
        if changed.first == "commands" || changed.isEmpty, let c = decode((tree["commands"] as? [String: Any])?[me], Command.self) { handle(c) }
    }
}
