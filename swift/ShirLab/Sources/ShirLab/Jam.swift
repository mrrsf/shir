import SwiftUI
import CoreImage.CIFilterBuiltins
import MultipeerConnectivity

/// A Jam: friends add songs to one queue. One phone (the host's) runs it; the others see the queue, add to it and, if the
/// host allows, pause and skip. The music comes from the host's phone, or from everybody's at the same moment.
/// It lives under jams/{code} in the Realtime Database; only someone who has the code can find it.
@MainActor final class Jam: NSObject, ObservableObject {
    static let shared = Jam()
    private let db = "https://shir-admin-default-rtdb.firebaseio.com"
    struct Member: Codable, Equatable { var name: String; var joined: Double }
    struct Info: Codable, Equatable { var host: String; var hostName: String; var together: Bool; var control: Bool; var seen: Double }
    struct State: Codable, Equatable {
        var queue: [Track]; var index: Int; var time: Double; var at: Double; var isPlaying: Bool; var duration: Double
        var current: Track? { queue.indices.contains(index) ? queue[index] : nil }
    }
    struct Ask: Codable { var uid: String; var name: String; var cmd: String; var at: Double; var track: Track?; var id: String?; var time: Double? }
    struct Near: Identifiable, Equatable { var id: String { code }; var code: String; var host: String; var peer: MCPeerID }

    @Published private(set) var code: String?
    @Published private(set) var info: Info?
    @Published private(set) var members: [String: Member] = [:]
    @Published private(set) var state: State?
    @Published private(set) var near: [Near] = []
    @Published private(set) var busy = false
    @Published var note: String?
    @Published var open = false                 // the Jam page is showing
    /// The database lets Jams through. Until it does, nothing about Jams is shown.
    @Published private(set) var ready = UserDefaults.standard.bool(forKey: "jamReady")
    func check() async {
        for _ in 0..<60 { if Account.shared.uid != nil { break }; try? await Task.sleep(nanoseconds: 1_000_000_000) }
        guard let tok = try? await Account.shared.token(), let u = URL(string: "\(db)/jams/AAAAAAAA/info.json?auth=\(tok)"), let (_, r) = try? await URLSession.shared.data(from: u) else { return }
        ready = (r as? HTTPURLResponse)?.statusCode == 200; UserDefaults.standard.set(ready, forKey: "jamReady")
    }
    var hosting: Bool { code != nil && info?.host == Account.shared.uid }
    var guest: Bool { code != nil && info != nil && !hosting }
    /// The server's clock minus this phone's (ms), so every phone means the same moment.
    private var ahead = 0.0
    private var now: Double { Date().timeIntervalSince1970 * 1000 + ahead }
    private var stream: Task<Void, Never>?, beat: Task<Void, Never>?, pushing: Task<Void, Never>?
    private var tree: [String: Any] = [:], done = Set<String>(), sent = "", following = false, gone = 0
    private var ad: MCNearbyServiceAdvertiser?, browser: MCNearbyServiceBrowser?
    private lazy var peer = MCPeerID(displayName: String((Account.shared.name ?? "Shir").prefix(30)))

    // MARK: Starting, joining, leaving
    func start(together: Bool = false) async {
        guard code == nil, !busy else { return }
        guard let uid = Account.shared.uid else { note = "Sign in to Shir first."; return }
        busy = true; defer { busy = false }; note = nil
        if let old = UserDefaults.standard.string(forKey: "jamHosted") { _ = await write("DELETE", "jams/\(old)") }
        let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789"), c = String((0..<8).map { _ in letters.randomElement()! }), name = Account.shared.name ?? "Host"
        let i = Info(host: uid, hostName: name, together: together, control: true, seen: 0)
        var body = dict(i) ?? [:]; body["seen"] = [".sv": "timestamp"]
        guard let back = await write("PUT", "jams/\(c)/info", body) else { note = "Couldn't start the Jam. Check your internet and try again."; return }
        clockFrom(back)
        _ = await write("PUT", "jams/\(c)/members/\(uid)", dict(Member(name: name, joined: now)) ?? [:])
        UserDefaults.standard.set(c, forKey: "jamHosted")
        code = c; info = i; members = [uid: Member(name: name, joined: now)]; done = []; sent = ""
        run(); advertise(); await push(force: true)
        Backend.shared.addLog("jam: started")
    }
    /// `text`: the code as typed or scanned, with or without spaces.
    func join(_ text: String) async {
        let c = text.uppercased().filter { $0.isLetter || $0.isNumber }
        guard c.count == 8, !busy else { note = "A Jam code has 8 letters and numbers."; return }
        guard c != code else { open = true; return }
        guard let uid = Account.shared.uid else { note = "Sign in to Shir first, then join."; return }
        busy = true; defer { busy = false }; note = nil
        if code != nil { await leave() }
        guard let d = await read("jams/\(c)/info"), let i = decode(d, Info.self) else { note = "There's no Jam with that code. It may have ended."; return }
        let name = Account.shared.name ?? "Guest"
        guard let back = await write("PUT", "jams/\(c)/members/\(uid)", ["name": name, "joined": [".sv": "timestamp"]]) else { note = "Couldn't join. Try again."; return }
        clockFrom(back, "joined")
        code = c; info = i; done = []; gone = 0
        if i.together { Player.shared.pause() }
        run(); Backend.shared.addLog("jam: joined")
    }
    func leave() async {
        guard let c = code, let uid = Account.shared.uid else { return }
        let host = hosting
        close()
        if host { UserDefaults.standard.removeObject(forKey: "jamHosted"); _ = await write("DELETE", "jams/\(c)") } else { _ = await write("DELETE", "jams/\(c)/members/\(uid)") }
    }
    private func close(_ why: String? = nil) {
        if guest, info?.together == true { Player.shared.radio = true }      // it was off so the phone kept to the Jam's queue
        stream?.cancel(); stream = nil; beat?.cancel(); beat = nil; pushing?.cancel()
        ad?.stopAdvertisingPeer(); ad = nil
        code = nil; info = nil; members = [:]; state = nil; tree = [:]; note = why
    }
    func opened(_ u: URL) {
        guard u.scheme == "shir", u.host == "jam", ready else { return }
        let c = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "c" }?.value ?? u.lastPathComponent
        open = true
        Task { for _ in 0..<40 { if Account.shared.uid != nil { break }; try? await Task.sleep(nanoseconds: 250_000_000) }; await join(c) }
    }
    var link: URL? { code.map { URL(string: "https://shirmusic.web.app/jam.html?c=\($0)")! } }

    // MARK: What you do in it
    /// For a guest, tapping a song or a play button is meant for the Jam. true = taken care of.
    func takes(_ t: Track?, next: Bool = false) -> Bool {
        guard guest, !following else { return false }
        if let t { ask(next ? "next up" : "add", t); note = "“\(t.title)” is in the Jam's queue" }
        return true
    }
    func ask(_ cmd: String, _ t: Track? = nil, id: String? = nil, time: Double? = nil) {
        guard let c = code, let uid = Account.shared.uid else { return }
        let a = Ask(uid: uid, name: Account.shared.name ?? "Guest", cmd: cmd, at: now, track: t.map(Self.whole), id: id, time: time)
        Task { if await write("POST", "jams/\(c)/asks", dict(a) ?? [:]) == nil { note = "That didn't reach the Jam. Try again." } }
    }
    func add(_ t: Track) { if hosting { Player.shared.addToQueue(t); credit[t.id] = Account.shared.name ?? ""; changed() } else { ask("add", t) }; Haptics.tab() }
    func set(together: Bool? = nil, control: Bool? = nil) {
        guard hosting, let c = code, var i = info else { return }
        if let together { i.together = together }; if let control { i.control = control }
        info = i
        Task { _ = await write("PATCH", "jams/\(c)/info", ["together": i.together, "control": i.control]) }
    }
    func remove(_ uid: String) { guard hosting, let c = code else { return }; Task { _ = await write("DELETE", "jams/\(c)/members/\(uid)") } }
    /// Who added a song (host's phone only knows this session).
    @Published private(set) var credit: [String: String] = [:]

    private func handle(_ key: String, _ a: Ask) {
        guard done.insert(key).inserted, let c = code else { return }
        Task { _ = await write("DELETE", "jams/\(c)/asks/\(key)") }
        guard members[a.uid] != nil, now - a.at < 120_000 else { return }
        let p = Player.shared, may = info?.control == true
        switch a.cmd {
        case "add", "next up":
            guard let t = a.track, Kosher.shared.ok(t), !p.queue.dropFirst(p.index).contains(where: { $0.id == t.id }) else { return }
            // Before the songs Shir would go on with by itself, after what people chose.
            credit[t.id] = a.name
            if a.cmd == "next up", may { p.playNext(t) } else if p.queue.isEmpty { p.play([t]) } else {
                var i = p.index + 1; while p.queue.indices.contains(i), credit[p.queue[i].id] != nil { i += 1 }
                p.queue.insert(t, at: min(i, p.queue.count))
            }
        case "pause" where may: p.pause()
        case "play" where may: p.outsideResume()
        case "skip" where may: p.next()
        case "back" where may: p.previous()
        case "jump" where may: if let i = p.queue.firstIndex(where: { $0.id == a.id }) { p.jump(to: i) }
        case "drop" where may || credit[a.id ?? ""] == a.name: if let i = p.queue.lastIndex(where: { $0.id == a.id }), i > p.index { p.removeFromQueue(at: i) }
        default: return
        }
        changed()
    }

    // MARK: Keeping everyone in step
    /// The host's player did something.
    func changed() {
        guard hosting else { return }
        pushing?.cancel()
        pushing = Task { try? await Task.sleep(nanoseconds: 250_000_000); if !Task.isCancelled { await push() } }
    }
    private func push(force: Bool = false) async {
        guard hosting, let c = code else { return }
        let p = Player.shared, lo = max(0, p.index - 3), hi = min(p.queue.count, p.index + 40)
        guard lo < hi else { return }
        let s = State(queue: p.queue[lo..<hi].map(Self.whole), index: p.index - lo, time: p.time, at: now, isPlaying: p.isPlaying && !p.loading, duration: p.duration)
        // Only when something other than the clock moved on.
        let start = s.isPlaying ? Int((s.at / 1000 - s.time) * 2) : Int(s.time * 2)
        let sig = s.queue.map(\.id).joined() + "\(s.index)\(s.isPlaying)", key = sig + "|\(start)"
        if !force, let cut = sent.lastIndex(of: "|"), sent[..<cut] == sig[...], abs((Int(sent[sent.index(after: cut)...]) ?? 0) - start) <= 1 { return }
        sent = key; state = s
        _ = await write("PUT", "jams/\(c)/state", dict(s) ?? [:])
    }
    private func run() {
        stream?.cancel(); beat?.cancel()
        stream = Task { await listen() }
        beat = Task {
            var n = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000); n += 1
                if hosting { await push(); if n % 15 == 0, let c = code { _ = await write("PUT", "jams/\(c)/info/seen", [".sv": "timestamp"]) } }
                else if guest {
                    follow()
                    if let i = info, i.seen > 0, now - i.seen > 150_000 { close("The Jam has ended.") }
                }
            }
        }
    }
    /// Where the song is now on the host's phone.
    var liveTime: Double { guard let s = state else { return 0 }; return s.isPlaying ? min(s.duration > 0 ? s.duration : .infinity, s.time + max(0, now - s.at) / 1000) : s.time }
    /// Everyone's phone plays: the same song at the same second.
    private func follow() {
        guard guest, info?.together == true, let s = state, let t = s.current, Kosher.shared.ok(t) else { return }
        let p = Player.shared; following = true; defer { following = false }
        if p.current?.id != t.id {
            guard s.isPlaying else { return }
            p.radio = false; p.play(Array(s.queue.dropFirst(s.index)).filter(Kosher.shared.ok), at: 0, from: liveTime, playing: true); return
        }
        if s.isPlaying != p.isPlaying, !p.loading { if s.isPlaying { p.resume() } else { p.pause() } }
        if s.isPlaying, p.isPlaying, !p.loading, abs(p.time - liveTime) > 0.35 { p.seek(liveTime + 0.05, exact: true) }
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
        if event == "put" { tree = Self.setting(tree, parts, o["data"]) } else if let d = o["data"] as? [String: Any] { for (k, v) in d { tree = Self.setting(tree, parts + [k], v) } }
        guard let i = decode(tree["info"], Info.self) else { if guest { close("The Jam has ended.") }; return }
        if i != info { info = i }
        var m: [String: Member] = [:]; for (k, v) in tree["members"] as? [String: Any] ?? [:] { m[k] = decode(v, Member.self) }
        if m != members { members = m }
        if hosting { for (k, v) in (tree["asks"] as? [String: Any] ?? [:]).sorted(by: { $0.key < $1.key }) { if let a = decode(v, Ask.self) { handle(k, a) } } }
        else {
            if let uid = Account.shared.uid, m[uid] == nil { close("You're no longer in the Jam."); return }
            if let s = decode(tree["state"], State.self), s != state { state = s; follow() }
        }
    }
    /// The database drops empty lists, and a song without its artists couldn't be read again.
    private static func whole(_ t: Track) -> Track { var t = t; if t.artists.isEmpty { t.artists = [ArtistRef(name: "", id: "")] }; return t }
    private static func setting(_ t: [String: Any], _ path: [String], _ v: Any?) -> [String: Any] {
        guard let f = path.first else { return v as? [String: Any] ?? [:] }
        var t = t
        if path.count == 1 { if v == nil || v is NSNull { t[f] = nil } else { t[f] = v } } else { t[f] = setting(t[f] as? [String: Any] ?? [:], Array(path.dropFirst()), v) }
        return t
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

// MARK: - Screen

struct JamSheet: View {
    @ObservedObject var j = Jam.shared
    @ObservedObject var p = Player.shared
    @Environment(\.dismiss) private var dismiss
    @LabState private var typed = ""
    @LabState private var adding = false
    @LabState private var q = ""
    @LabState private var found: [Track] = []
    @LabState private var ending = false
    private let mint = Color(red: 0.42, green: 0.93, blue: 0.78)

    var body: some View {
        SpSheet(title: j.code == nil ? "Jam" : (j.hosting ? "Your Jam" : "\(j.info?.hostName ?? "")’s Jam")) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if let n = j.note { Text(n).font(.subheadline.weight(.medium)).foregroundStyle(mint).frame(maxWidth: .infinity, alignment: .leading) }
                    if j.code == nil { lobby } else { inside }
                }.padding(.horizontal, 20).padding(.bottom, 40)
            }
        }
        .onAppear { j.look(true) }.onDisappear { j.look(false); j.note = nil }
        .onChange(of: j.code) { _, c in j.look(c == nil) }
        .confirmationDialog(j.hosting ? "End the Jam for everyone?" : "Leave the Jam?", isPresented: $ending, titleVisibility: .visible) { Button(j.hosting ? "End Jam" : "Leave", role: .destructive) { Task { await j.leave() } } }
    }
    private func wide(_ t: String, _ fill: Color, _ ink: Color) -> some View { Text(t).font(.system(size: 16, weight: .bold)).foregroundStyle(ink).frame(maxWidth: .infinity).padding(.vertical, 14).background(fill, in: Capsule()) }
    @ViewBuilder private var lobby: some View {
        Text("Choose the music together. Friends scan your code and add songs to one queue, from their own phones.").font(.system(size: 16)).foregroundStyle(spGray)
        Button { Task { await j.start() } } label: { wide(j.busy ? "One moment…" : "Start a Jam", mint, .black) }.buttonStyle(Press()).disabled(j.busy)
        VStack(alignment: .leading, spacing: 12) {
            HStack { Text("Close to you").font(.system(size: 17, weight: .bold)); if j.near.isEmpty { ProgressView().controlSize(.small) } }
            if j.near.isEmpty { Text("Jams on phones near you show up here. The other phone needs Shir open.").font(.footnote).foregroundStyle(spGray) }
            ForEach(j.near) { n in
                HStack { Image(systemName: "dot.radiowaves.left.and.right").foregroundStyle(mint); Text("\(n.host)’s Jam").font(.system(size: 16, weight: .semibold)); Spacer()
                    Button("Join") { Task { await j.join(n.code) } }.font(.system(size: 15, weight: .bold)).foregroundStyle(.black).padding(.horizontal, 16).padding(.vertical, 7).background(.white, in: Capsule()).buttonStyle(Press()) }
                .padding(14).background(Color(white: 0.19), in: RoundedRectangle(cornerRadius: 12))
            }
        }
        VStack(alignment: .leading, spacing: 12) {
            Text("Have a code?").font(.system(size: 17, weight: .bold))
            HStack(spacing: 10) {
                TextField("ABCD 2345", text: $typed).textInputAutocapitalization(.characters).autocorrectionDisabled().font(.system(size: 20, weight: .semibold, design: .monospaced)).padding(12).background(Color(white: 0.19), in: RoundedRectangle(cornerRadius: 10)).onSubmit { Task { await j.join(typed) } }
                Button { Task { await j.join(typed) } } label: { Text("Join").font(.system(size: 16, weight: .bold)).foregroundStyle(.black).padding(.horizontal, 20).padding(.vertical, 13).background(.white, in: Capsule()) }.buttonStyle(Press()).disabled(typed.isEmpty || j.busy)
            }
            Text("Or point the iPhone's camera at the host's QR code.").font(.footnote).foregroundStyle(spGray)
        }
    }
    @ViewBuilder private var inside: some View {
        if let link = j.link, let code = j.code {
            VStack(spacing: 12) {
                if let i = j.qr(link.absoluteString) { Image(uiImage: i).interpolation(.none).resizable().scaledToFit().frame(width: 180, height: 180).padding(12).background(.white, in: RoundedRectangle(cornerRadius: 14)) }
                Text(code.prefix(4) + " " + code.suffix(4)).font(.system(size: 24, weight: .bold, design: .monospaced)).textSelection(.enabled)
                ShareLink(item: link, message: Text("Join my Jam on Shir. Code: \(code)")) { Label("Invite friends", systemImage: "square.and.arrow.up").font(.system(size: 15, weight: .bold)).foregroundStyle(.black).padding(.horizontal, 20).padding(.vertical, 11).background(mint, in: Capsule()) }.buttonStyle(Press())
            }.frame(maxWidth: .infinity)
        }
        VStack(alignment: .leading, spacing: 10) {
            Text("\(j.members.count) in the Jam").font(.system(size: 17, weight: .bold))
            ForEach(j.members.sorted { $0.value.joined < $1.value.joined }, id: \.key) { id, m in
                HStack(spacing: 12) {
                    Text(String(m.name.prefix(1)).uppercased()).font(.system(size: 15, weight: .bold)).foregroundStyle(.black).frame(width: 32, height: 32).background(Color(hue: Double(abs(id.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }) % 100) / 100, saturation: 0.45, brightness: 0.95), in: Circle())
                    Text(m.name).font(.system(size: 16)); if id == j.info?.host { Text("Host").font(.caption).foregroundStyle(spGray) }
                    Spacer()
                    if j.hosting, id != j.info?.host { Button { j.remove(id) } label: { Image(systemName: "minus.circle").foregroundStyle(spGray) }.buttonStyle(Press()).accessibilityLabel("Remove \(m.name)") }
                }
            }
        }
        if j.hosting {
            VStack(spacing: 14) {
                Toggle(isOn: Binding(get: { j.info?.control ?? true }, set: { j.set(control: $0) })) { VStack(alignment: .leading, spacing: 2) { Text("Let guests control what's playing"); Text("Pause, skip and change the order. Off: they can only add songs.").font(.footnote).foregroundStyle(spGray) } }
                Toggle(isOn: Binding(get: { j.info?.together ?? false }, set: { j.set(together: $0) })) { VStack(alignment: .leading, spacing: 2) { Text("Play on everyone's phone"); Text("For friends who aren't in the room. Off: only your phone plays.").font(.footnote).foregroundStyle(spGray) } }
            }.tint(spGreen).padding(14).background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 12))
        }
        playing
        add
        list
        Button { ending = true } label: { wide(j.hosting ? "End Jam" : "Leave Jam", Color(white: 0.22), .white) }.buttonStyle(Press())
    }
    private var queue: [Track] { j.hosting ? p.queue : j.state?.queue ?? [] }
    private var at: Int { j.hosting ? p.index : j.state?.index ?? 0 }
    private var on: Bool { j.hosting ? p.isPlaying : j.state?.isPlaying ?? false }
    @ViewBuilder private var playing: some View {
        if queue.indices.contains(at) {
            let t = queue[at], may = j.hosting || j.info?.control == true
            HStack(spacing: 14) {
                Artwork(url: t.art, size: 56).clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 3) { Text(t.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(spGreen).lineLimit(1); Text(t.artistLine).font(.system(size: 13)).foregroundStyle(spGray).lineLimit(1) }
                Spacer(minLength: 4)
                if may {
                    Button { if j.hosting { p.toggle() } else { j.ask(on ? "pause" : "play") } } label: { Image(systemName: on ? "pause.fill" : "play.fill").font(.system(size: 24)).frame(width: 40, height: 40) }.buttonStyle(Press())
                    Button { if j.hosting { p.next() } else { j.ask("skip") } } label: { Image(systemName: "forward.end.fill").font(.system(size: 20)).frame(width: 36, height: 40) }.buttonStyle(Press())
                }
            }.padding(12).background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 12))
        } else { Text("Nothing is playing yet. Add a song to get going.").foregroundStyle(spGray) }
    }
    @ViewBuilder private var add: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(spGray)
                TextField("Add a song to the queue", text: $q).autocorrectionDisabled()
                if !q.isEmpty { Button { q = ""; found = [] } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(spGray) } }
            }.padding(13).background(Color(white: 0.19), in: RoundedRectangle(cornerRadius: 12))
            ForEach(found.prefix(8)) { t in
                let inIt = queue.dropFirst(at).contains { $0.id == t.id }
                HStack(spacing: 12) {
                    Artwork(url: t.art, size: 44).clipShape(RoundedRectangle(cornerRadius: 4))
                    VStack(alignment: .leading, spacing: 2) { Text(t.title).lineLimit(1); Text(t.artistLine).font(.system(size: 13)).foregroundStyle(spGray).lineLimit(1) }
                    Spacer()
                    Button { if !inIt { j.add(t) } } label: { Image(systemName: inIt ? "checkmark.circle.fill" : "plus.circle").font(.system(size: 24)).foregroundStyle(inIt ? spGreen : spGray) }.buttonStyle(Press())
                }
            }
        }
        .task(id: q) {
            guard q.count > 1 else { found = []; return }
            try? await Task.sleep(nanoseconds: 350_000_000); guard !Task.isCancelled else { return }
            let r = ((try? await Backend.shared.search(q, "song"))?.songs ?? []).filter(Kosher.shared.ok); if !Task.isCancelled { found = r }
        }
    }
    @ViewBuilder private var list: some View {
        let next = Array(queue.enumerated().dropFirst(at + 1).prefix(30)), may = j.hosting || j.info?.control == true
        if !next.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Next in the queue").font(.system(size: 17, weight: .bold))
                ForEach(next, id: \.offset) { i, t in
                    HStack(spacing: 12) {
                        Artwork(url: t.art, size: 44).clipShape(RoundedRectangle(cornerRadius: 4))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.title).lineLimit(1)
                            Text(t.artistLine + (j.credit[t.id].map { " • added by \($0)" } ?? "")).font(.system(size: 13)).foregroundStyle(spGray).lineLimit(1)
                        }
                        Spacer()
                        if may { Button { if j.hosting { p.removeFromQueue(at: i); j.changed() } else { j.ask("drop", id: t.id) } } label: { Image(systemName: "minus.circle").foregroundStyle(spGray) }.buttonStyle(Press()).accessibilityLabel("Remove") }
                    }.contentShape(Rectangle()).onTapGesture { if may { if j.hosting { p.jump(to: i) } else { j.ask("jump", id: t.id) } } }
                }
            }
        }
    }
}

/// Above the small player while a Jam is on.
struct JamBar: View {
    @ObservedObject var j = Jam.shared
    var body: some View {
        if j.code != nil {
            Button { j.open = true } label: {
                HStack(spacing: 10) {
                    Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 14, weight: .bold))
                    Text(j.hosting ? "Your Jam • \(j.members.count)" : "\(j.info?.hostName ?? "")’s Jam" + (j.state?.current.map { " • " + $0.title } ?? "")).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 0); Image(systemName: "chevron.up").font(.system(size: 12, weight: .bold))
                }.foregroundStyle(.black).padding(.horizontal, 14).padding(.vertical, 9).background(Color(red: 0.42, green: 0.93, blue: 0.78), in: RoundedRectangle(cornerRadius: 8)).padding(.horizontal, 8)
            }.buttonStyle(Press()).transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
