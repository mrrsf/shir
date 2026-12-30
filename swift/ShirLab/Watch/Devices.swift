import Foundation
import WatchKit

/// The Watch as one of your account's devices, exactly like the iPhone app's Connect.swift (same database, same words):
/// it says what it plays, sees what the others play, and one song plays at a time.
@MainActor final class Devices: ObservableObject {
    static let shared = Devices()
    struct State {
        var queue: [Song], index: Int, time: Double, at: Double, playing: Bool, duration: Double
        var song: Song? { queue.indices.contains(index) ? queue[index] : nil }
        var now: Double { playing ? time + max(0, Date().timeIntervalSince1970 * 1000 - at) / 1000 : time }
    }
    struct Device: Identifiable {
        var id: String, name: String, model: String, lastSeen: Double, state: State?
        var online: Bool { Date().timeIntervalSince1970 * 1000 - lastSeen < 90_000 }
        var icon: String { let m = model.lowercased(); return m.contains("watch") ? "applewatch" : m.contains("ipad") ? "ipad" : m.contains("mac") ? "laptopcomputer" : "iphone" }
    }
    @Published private(set) var all: [Device] = []
    var online: [Device] { all.filter(\.online) }
    var playing: Device? { online.filter { $0.state?.playing == true }.max { $0.lastSeen < $1.lastSeen } }

    private let db = "https://live.shir.invalid"
    let me: String = {
        if let i = UserDefaults.standard.string(forKey: "w.device") { return i }
        let i = "watch-" + UUID().uuidString; UserDefaults.standard.set(i, forKey: "w.device"); return i
    }()
    private var tree: [String: Any] = [:]
    private var stream: Task<Void, Never>?, beat: Task<Void, Never>?, soon: Task<Void, Never>?
    private var lastCommand = UserDefaults.standard.double(forKey: "w.lastCommand")
    private var active = false, wasPlaying = false, claimed = Date.distantPast, told = Set<String>()

    /// The connection is open while Shir is on the screen or playing; otherwise closed, for the battery.
    func screen(on: Bool) { active = on; on || Watch.shared.playing ? start() : stop() }
    private func start() {
        guard Cloud.shared.uid != nil else { return }
        if stream == nil { stream = Task { await listen() } }
        if beat == nil { beat = Task { while !Task.isCancelled { await report(); try? await Task.sleep(nanoseconds: 30_000_000_000) } } }
    }
    private func stop() { stream?.cancel(); stream = nil; beat?.cancel(); beat = nil; Task { await report() } }

    /// Something about the Watch's own playing changed.
    func changed() {
        let on = Watch.shared.playing
        if on, !wasPlaying { claimed = Date(); told = []; start(); claim() }
        wasPlaying = on
        soon?.cancel()
        soon = Task { try? await Task.sleep(nanoseconds: 400_000_000); if !Task.isCancelled { await report(); if !on, !active { stop() } } }
    }
    private func claim() {
        guard Watch.shared.playing, Date().timeIntervalSince(claimed) < 6 else { return }
        for d in online where d.state?.playing == true && !told.contains(d.id) && (d.state?.at ?? 0) < claimed.timeIntervalSince1970 * 1000 + 500 { told.insert(d.id); send("pause", to: d.id) }
    }

    // MARK: Moving the music

    func playHere(from d: Device) {
        guard let s = d.state, !s.queue.isEmpty else { return }
        send("pause", to: d.id); Watch.shared.play(s.queue, at: s.index, from: s.now)
    }
    func move(to d: Device) {
        let w = Watch.shared
        if w.here, w.current != nil { send("take", to: d.id, state: mine(playing: true)); w.pause() }
        else if let r = playing, r.id != d.id, var s = raw(r.id) {
            s["time"] = r.state?.now ?? 0; s["isPlaying"] = true; s["at"] = Date().timeIntervalSince1970 * 1000
            send("take", to: d.id, state: s); send("pause", to: r.id)
        }
    }
    func send(_ cmd: String, to id: String, state: [String: Any]? = nil, time: Double? = nil) {
        guard let uid = Cloud.shared.uid else { return }
        var c: [String: Any] = ["cmd": cmd, "at": Date().timeIntervalSince1970 * 1000, "from": me]
        if let state { c["state"] = state }; if let time { c["time"] = time }
        Task { await put("users/\(uid)/commands/\(id)", c) }
        if let i = all.firstIndex(where: { $0.id == id }), var s = all[i].state {        // shown at once
            switch cmd {
            case "pause": s.time = s.now; s.playing = false
            case "resume": s.at = Date().timeIntervalSince1970 * 1000; s.playing = true
            case "seek": s.time = time ?? s.time; s.at = Date().timeIntervalSince1970 * 1000
            default: break
            }
            all[i].state = s; Phone.shared.merge()
        }
    }
    private func handle(_ c: [String: Any]) {
        let at = c["at"] as? Double ?? 0, w = Watch.shared
        guard at > lastCommand, c["from"] as? String != me, Date().timeIntervalSince1970 * 1000 - at < 120_000 else { return }
        lastCommand = at; UserDefaults.standard.set(at, forKey: "w.lastCommand")
        switch c["cmd"] as? String ?? "" {
        case "take": if let s = Self.state(c["state"]), !s.queue.isEmpty { w.play(s.queue, at: s.index, from: s.now) }
        case "pause": w.pause()
        case "resume": w.resume()
        case "next": w.next()
        case "previous": w.previous()
        case "seek": if let t = (c["time"] as? NSNumber)?.doubleValue { w.seek(t) }
        case "shuffle": w.shuffle = (c["time"] as? NSNumber)?.intValue == 1; changed()
        case "repeat": w.again = (c["time"] as? NSNumber)?.intValue ?? 0; changed()
        case "queue": if let s = Self.state(c["state"]) { w.follow(s.queue) }
        default: break
        }
    }

    // MARK: What's sent and read

    private func mine(playing: Bool) -> [String: Any]? {
        let w = Watch.shared
        guard w.here, w.current != nil else { return nil }
        let lo = max(0, w.index - 5), hi = min(w.queue.count, w.index + 50)
        return ["queue": w.queue[lo ..< hi].map(Cloud.track), "index": w.index - lo, "time": w.time.isFinite ? w.time : 0, "at": Date().timeIntervalSince1970 * 1000, "isPlaying": playing, "duration": w.duration.isFinite ? w.duration : 0, "shuffle": w.shuffle, "again": w.again]
    }
    private func report() async {
        guard let uid = Cloud.shared.uid else { return }
        var d: [String: Any] = ["id": me, "name": WKInterfaceDevice.current().name, "model": "Apple Watch", "lastSeen": Date().timeIntervalSince1970 * 1000]
        if let s = mine(playing: Watch.shared.playing) { d["state"] = s }
        await put("users/\(uid)/devices/\(me)", d)
    }
    private func put(_ path: String, _ v: [String: Any]) async {
        guard let tok = try? await Cloud.shared.token(), let body = try? JSONSerialization.data(withJSONObject: v) else { return }
        var r = URLRequest(url: URL(string: "\(db)/\(path).json?auth=\(tok)")!); r.httpMethod = "PUT"; r.httpBody = body
        _ = try? await URLSession.shared.data(for: r)
    }
    private func raw(_ id: String) -> [String: Any]? { ((tree["devices"] as? [String: Any])?[id] as? [String: Any])?["state"] as? [String: Any] }
    static func state(_ v: Any?) -> State? {
        guard let s = v as? [String: Any], let q = s["queue"] as? [Any], let d = try? JSONSerialization.data(withJSONObject: q), let l = try? JSONDecoder().decode([WTrack].self, from: d) else { return nil }
        func n(_ k: String) -> Double { (s[k] as? NSNumber)?.doubleValue ?? 0 }
        return State(queue: l.map(\.song), index: Int(n("index")), time: n("time"), at: n("at"), playing: s["isPlaying"] as? Bool ?? false, duration: n("duration"))
    }
    private func listen() async {
        var wait: UInt64 = 1
        while !Task.isCancelled, let uid = Cloud.shared.uid {
            do {
                var r = URLRequest(url: URL(string: "\(db)/users/\(uid).json?auth=\(try await Cloud.shared.token())")!)
                r.setValue("text/event-stream", forHTTPHeaderField: "Accept"); r.timeoutInterval = 3600
                let (bytes, resp) = try await URLSession.shared.bytes(for: r)
                guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                wait = 1; var event = ""
                for try await line in bytes.lines {
                    if line.hasPrefix("event:") { event = line.dropFirst(6).trimmingCharacters(in: .whitespaces) }
                    else if line.hasPrefix("data:") {
                        if event == "auth_revoked" || event == "cancel" { break }
                        if event == "put" || event == "patch" { apply(event, String(line.dropFirst(5))) }
                    }
                }
            } catch {}
            if Task.isCancelled { return }
            try? await Task.sleep(nanoseconds: wait * 1_000_000_000); wait = min(wait * 2, 30)
        }
    }
    func apply(_ event: String, _ json: String) {
        guard let o = (try? JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)) as? [String: Any], let path = o["path"] as? String else { return }
        let parts = path.split(separator: "/").map(String.init)
        if event == "put" { tree = Self.set(tree, parts, o["data"]) }
        else if let d = o["data"] as? [String: Any] { for (k, v) in d { tree = Self.set(tree, parts + k.split(separator: "/").map(String.init), v) } }
        all = (tree["devices"] as? [String: Any] ?? [:]).compactMap { k, v in
            guard k != me, let d = v as? [String: Any] else { return nil }
            return Device(id: k, name: d["name"] as? String ?? "Device", model: d["model"] as? String ?? "", lastSeen: (d["lastSeen"] as? NSNumber)?.doubleValue ?? 0, state: Self.state(d["state"]))
        }.sorted { $0.name < $1.name }
        if parts.isEmpty || parts.first == "commands", let c = (tree["commands"] as? [String: Any])?[me] as? [String: Any] { handle(c) }
        Phone.shared.merge(); claim()
    }
    private static func set(_ t: [String: Any], _ path: [String], _ v: Any?) -> [String: Any] {
        guard let first = path.first else { return v as? [String: Any] ?? [:] }
        var t = t
        if path.count == 1 { if v == nil || v is NSNull { t[first] = nil } else { t[first] = v } }
        else { t[first] = set(t[first] as? [String: Any] ?? [:], Array(path.dropFirst()), v) }
        return t
    }
}
