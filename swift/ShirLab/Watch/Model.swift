import Foundation
import SwiftUI
import WatchConnectivity

struct Song: Codable, Hashable, Identifiable {
    var id: String, title: String, artist: String, art: String, dur: Int
    var artistId: String? = nil, albumId: String? = nil, albumName: String? = nil, videoType: String? = nil
    init?(_ d: [String: Any]?) {
        guard let d, let id = d["id"] as? String, !id.isEmpty else { return nil }
        self.id = id; title = d["title"] as? String ?? ""; artist = d["artist"] as? String ?? ""; art = d["art"] as? String ?? ""; dur = d["dur"] as? Int ?? 0
    }
    init(id: String, title: String, artist: String, art: String, dur: Int) { self.id = id; self.title = title; self.artist = artist; self.art = art; self.dur = dur }
}
extension Song { var card: Shuffle.Song { Shuffle.Song(id: id, title: title, artists: artist.components(separatedBy: ", "), album: albumName ?? "") } }
struct SongList: Codable, Hashable, Identifiable {
    var key: String, title: String, count: Int, art: String
    var id: String { key }
}
/// What the iPhone is playing, as it last told us.
struct PhoneState: Codable {
    var song: Song?
    var playing = false, loading = false, liked = false, shuffle = false
    var time = 0.0, duration = 0.0, stamp = 0.0
    var again = 0            // 0 off, 1 all, 2 this song
    func position(_ now: Date) -> Double { let t = playing ? time + now.timeIntervalSince1970 - stamp : time; return min(max(0, t), max(duration, 0)) }
}

/// The connection to Shir on the iPhone.
@MainActor final class Phone: NSObject, ObservableObject {
    static let shared = Phone()
    @Published var state = PhoneState()      // the other device shown and controlled here: the iPhone, or whichever is playing
    @Published private(set) var via: Devices.Device?          // reached over the internet instead of straight to the iPhone
    var name: String { via?.name ?? "iPhone" }
    private var own = PhoneState()           // what the iPhone itself last said
    @Published var lists: [SongList] = []
    @Published var signedIn: Bool?           // nil: the iPhone hasn't told us yet
    @Published var reachable = false
    @Published var sending = 0
    @Published var problem: String?
    private let d = UserDefaults.standard
    private var session: WCSession { .default }
    private var cache: [String: [Song]] = [:]

    func start() {
        if let x = d.data(forKey: "lists"), let l = try? JSONDecoder().decode([SongList].self, from: x) { lists = l }
        if let v = d.object(forKey: "signedIn") as? Bool { signedIn = v }
        #if DEBUG
        if Demo.on { Demo.fill(); return }
        #endif
        guard WCSession.isSupported() else { return }
        session.delegate = self; session.activate()
    }

    /// Which other device to show: the iPhone when it's near and playing, otherwise whatever plays on the account.
    func merge() {
        let near = session.activationState == .activated && session.isReachable, d = Devices.shared
        if near, own.playing || d.playing == nil { via = nil; state = own }
        else if let x = d.playing ?? d.online.first(where: { $0.id == via?.id && $0.state?.song != nil }), let s = x.state {
            via = x; var n = PhoneState(); n.song = s.song; n.playing = s.playing; n.time = s.time; n.duration = s.duration > 0 ? s.duration : Double(s.song?.dur ?? 0); n.stamp = s.at / 1000
            n.liked = s.song.map { Cloud.shared.isLiked($0.id) } ?? false; state = n
        } else { via = nil; state = own }
        if state.playing { Watch.shared.phoneStarted() }
    }
    /// Asks the iPhone to do something. Shows the result at once and corrects it when the iPhone answers.
    func send(_ cmd: String, _ more: [String: Any] = [:], done: (([String: Any]) -> Void)? = nil) {
        if let v = via, ["toggle", "pause", "next", "prev", "like", "seek"].contains(cmd) {
            switch cmd {
            case "toggle": Devices.shared.send(state.playing ? "pause" : "resume", to: v.id)
            case "prev": Devices.shared.send("previous", to: v.id)
            case "seek": Devices.shared.send("seek", to: v.id, time: more["time"] as? Double)
            case "like": if let s = state.song { state.liked.toggle(); Task { await Cloud.shared.toggleLike(s) } }
            default: Devices.shared.send(cmd, to: v.id)
            }
            return
        }
        switch cmd {
        case "toggle": let n = Date(); state.time = state.position(n); state.stamp = n.timeIntervalSince1970; state.playing.toggle()
        case "like": state.liked.toggle()
        case "shuffle": state.shuffle.toggle()
        case "repeat": state.again = (state.again + 1) % 3
        default: break
        }
        #if DEBUG
        if Demo.on { done?(Demo.answer(cmd, more)); return }
        #endif
        guard session.activationState == .activated else { problem = "Can't reach your iPhone"; done?([:]); return }
        var m = more; m["cmd"] = cmd
        session.sendMessage(m, replyHandler: { r in
            Task { @MainActor in if let s = r["state"] as? [String: Any] { self.take(s) } else if r["signedIn"] != nil { self.take(r) }; if let n = r["sending"] as? Int { self.sending = n }; self.problem = nil; done?(r) }
        }, errorHandler: { _ in Task { @MainActor in self.problem = "Can't reach your iPhone"; done?([:]) } })
    }
    private var silentUntil = Date.distantPast
    /// Has the iPhone look something up. nil when it isn't near or doesn't answer in time; then it's left alone for a minute.
    func ask<T: Decodable>(_ fn: String, _ q: [String: String], within seconds: Double, as: T.Type) async -> T? {
        guard WCSession.isSupported(), session.activationState == .activated, session.isReachable, Date() > silentUntil else { return nil }
        let once = Once()
        let d: Data? = await withCheckedContinuation { c in
            session.sendMessage(["cmd": "ask", "fn": fn, "q": q], replyHandler: { r in let d = r["json"] as? Data; Task { @MainActor in if once.first() { c.resume(returning: d) } } },
                                errorHandler: { _ in Task { @MainActor in if once.first() { c.resume(returning: nil) } } })
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
                if once.first() { if seconds < 5 { self.silentUntil = Date().addingTimeInterval(60) }; c.resume(returning: nil) }
            }
        }
        return d.flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    @MainActor private final class Once { private var used = false; func first() -> Bool { defer { used = true }; return !used } }
    func songs(_ key: String) async -> [Song]? {
        await withCheckedContinuation { c in
            send("songs", ["list": key]) { r in
                let l = (r["songs"] as? [[String: Any]])?.compactMap(Song.init)
                if let l { self.cache[key] = l }
                c.resume(returning: l ?? self.cache[key])
            }
        }
    }
    func tellSaved(_ ids: [String]) { if session.activationState == .activated { try? session.updateApplicationContext(["saved": ids]) } }

    func take(_ s: [String: Any]) {
        if s.keys.contains("auth") || s["signedIn"] as? Bool == false { Cloud.shared.takeAuth(s["auth"] as? [String: Any] ?? [:]) }
        guard let on = s["signedIn"] as? Bool else { return }
        let stamp = s["stamp"] as? Double ?? 0
        guard stamp >= lastStamp else { return }       // an older message that arrived late
        lastStamp = stamp
        signedIn = on; d.set(on, forKey: "signedIn")
        guard on else { own = PhoneState(); state = own; via = nil; lists = []; d.removeObject(forKey: "lists"); Watch.shared.stop(); return }
        var n = PhoneState()
        n.song = Song(s["song"] as? [String: Any]); n.playing = s["playing"] as? Bool ?? false; n.loading = s["loading"] as? Bool ?? false
        n.liked = s["liked"] as? Bool ?? false; n.shuffle = s["shuffle"] as? Bool ?? false; n.again = s["repeat"] as? Int ?? 0
        n.time = s["time"] as? Double ?? 0; n.duration = s["duration"] as? Double ?? 0; n.stamp = stamp
        own = n; merge(); sending = s["sending"] as? Int ?? 0
        if let l = s["lists"] as? [[String: Any]] {
            let new = l.compactMap { x in (x["key"] as? String).map { SongList(key: $0, title: x["title"] as? String ?? "", count: x["count"] as? Int ?? 0, art: x["art"] as? String ?? "") } }
            if new != lists { lists = new; d.set(try? JSONEncoder().encode(new), forKey: "lists") }
        }
    }
    private var lastStamp = 0.0
}
extension Phone: WCSessionDelegate {
    nonisolated func session(_ s: WCSession, activationDidCompleteWith st: WCSessionActivationState, error: Error?) {
        let c = s.receivedApplicationContext, r = s.isReachable
        Task { @MainActor in self.take(c); self.reachable = r; self.tellSaved(Watch.shared.saved.map(\.id)); self.send("state") }
    }
    nonisolated func sessionReachabilityDidChange(_ s: WCSession) { let r = s.isReachable; Task { @MainActor in self.reachable = r; self.merge(); if r { self.send("state") } } }
    nonisolated func session(_ s: WCSession, didReceiveApplicationContext c: [String: Any]) { Task { @MainActor in self.take(c) } }
    nonisolated func session(_ s: WCSession, didReceiveMessage m: [String: Any]) { if let st = m["state"] as? [String: Any] { Task { @MainActor in self.take(st) } } }
    nonisolated func session(_ s: WCSession, didReceive f: WCSessionFile) {
        // The file is deleted when this returns, so move it first.
        guard let song = Song(f.metadata) else { return }
        let to = Watch.file(song.id)
        try? FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: to)
        guard (try? FileManager.default.moveItem(at: f.fileURL, to: to)) != nil else { return }
        Task { @MainActor in Watch.shared.add(song) }
    }
}

#if DEBUG
/// Made-up contents for the automatic screenshots on GitHub.
@MainActor enum Demo {
    static let on = ProcessInfo.processInfo.arguments.contains("-demo")
    static let art = "https://raw.githubusercontent.com/mrrsf/shir/main/swift/ShirLab/Assets.xcassets/Icon-Midnight.appiconset/AppIcon.png"
    static let songs = [("Evergreen", "Zusha"), ("Baer Lights Us Up", "Baer Hatorah"), ("Lev El Hamayan (לב אל המעין)", "Beri Weber"), ("Ma Yedidus", "Yaakov Shwekey"), ("Get Back Up", "Zusha")]
        .enumerated().map { Song(id: "\($0.offset)", title: $0.element.0, artist: $0.element.1, art: art, dur: 190) }
    static func fill() {
        let p = Phone.shared
        Cloud.shared.demo(songs)
        p.signedIn = true
        p.state = PhoneState(song: songs[2], playing: true, liked: true, time: 62, duration: 190, stamp: Date().timeIntervalSince1970)
        p.lists = [("recent", "Recently played", 50), ("liked", "Liked Songs", 24), ("downloads", "Downloaded", 12), ("p:1", "Shabbos", 18), ("m:1", "Kumzitz", 20)].map { SongList(key: $0.0, title: $0.1, count: $0.2, art: art) }
    }
    static func answer(_ c: String, _ m: [String: Any]) -> [String: Any] {
        c == "songs" ? ["songs": songs.map { ["id": $0.id, "title": $0.title, "artist": $0.artist, "art": $0.art, "dur": $0.dur] as [String: Any] }] : [:]
    }
    static var page: String { ProcessInfo.processInfo.arguments.first { $0.hasPrefix("-page=") }.map { String($0.dropFirst(6)) } ?? "" }
}
#endif
