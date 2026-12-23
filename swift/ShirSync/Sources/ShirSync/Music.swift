import Foundation
import AVFoundation
import UIKit
import ShirKosher
import CLame

func releases(_ list: [AlbumItem], _ all: AllReleases) -> [AlbumItem] {
    list.enumerated().sorted { ($1.element.year ?? "", $0.offset) < ($0.element.year ?? "", $1.offset) }.map(\.element)
}
enum AllReleases { case all }

/// The same kosher rules as Shir (ShirKosher package + Shir's no-instrumentals rule). Only sound is ever sent: a music video goes as its song.
@MainActor final class Kosher: ObservableObject {
    static let shared = Kosher()
    let settings = UserDefaultsKosherSettings()
    let whitelist: KosherWhitelist
    @Published var female: Bool { didSet { settings.kosherFemaleMusic = female; names = nil; version += 1; Catalog.forget() } }
    @Published private(set) var version = 0
    private var names: KosherSearch.ArtistIndex?
    init() {
        whitelist = KosherWhitelist(settings: settings); female = settings.kosherFemaleMusic
        settings.kosherFilterEnabled = true
        first = Task { await whitelist.rules.refresh(); whitelist.rulesChanged(); names = nil; version += 1 }
        Task { await first?.value; await whitelist.refresh(); names = nil; version += 1 }
    }
    private var first: Task<Void, Never>?
    /// The newest rules have arrived (or 6 seconds went by without internet): only then is it known what's allowed.
    func settled() async { try? await withTimeout(6) { await self.first?.value } }
    nonisolated static let noVocals = try! NSRegularExpression(
        pattern: #"\b(instrumentals?|karaoke|piano|minus one|playback|backing tracks?|music box|lullab\w*|relax\w*|sleep music|meditation|no vocals|without vocals|key notes)\b|ללא מילים|בלי מילים|כלי נגינה|פסנתר|קריוקי"#, options: [.caseInsensitive])
    private func sung(_ s: String) -> Bool { Self.noVocals.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) == nil }
    /// YouTube sometimes joins names into one: two spellings ("ישי ריבו - Ishay Ribo", "Gad Elbaz-גד אלבז") or a list of singers
    /// ("Dovid Gabay, Ari Goldwag & Shlomo Simcha"). Such a name isn't on the list as such, so each part is checked on its own, and ALL must be allowed.
    nonisolated static func halves(_ a: [ArtistRef]) -> [ArtistRef] {
        func hebrew(_ s: String) -> Bool { s.unicodeScalars.contains { (0x5D0...0x5EA).contains($0.value) } }
        return a.flatMap { x -> [ArtistRef] in
            for sep in [" - ", " – ", " | ", " / ", "-"] {
                let p = x.name.components(separatedBy: sep).map { $0.trimmingCharacters(in: .whitespaces) }
                if p.count == 2, !p[0].isEmpty, !p[1].isEmpty, hebrew(p[0]) != hebrew(p[1]) { return p.map { ArtistRef(name: $0, id: x.id) } }
            }
            return [x]
        }
    }
    private func singers(_ a: [ArtistRef]) -> [ArtistRef] {
        Self.halves(a).flatMap { x -> [ArtistRef] in
            guard x.name.contains(",") || x.name.contains(" & "), !whitelist.artistsAllowed([x.name], ids: [x.id]) else { return [x] }
            return x.name.replacingOccurrences(of: " & ", with: ",").split(separator: ",").map { ArtistRef(name: $0.trimmingCharacters(in: .whitespaces), id: x.id) }.filter { !$0.name.isEmpty }
        }
    }
    /// The singers on a song who aren't on the kosher list, to say why it's left out.
    func missing(_ t: Track) -> [String] { singers(t.artists).filter { !whitelist.artistsAllowed([$0.name], ids: [$0.id]) }.map(\.name) }
    func ok(_ t: Track) -> Bool {
        let a = singers(t.artists)
        return t.id != "77FsST1bUI0" && sung(t.title + " " + (t.album?.name ?? "")) &&
        whitelist.allowsSong(KosherSong(id: t.id, title: t.title, artists: a.map(\.name), musicVideoType: t.videoType, thumbnail: t.thumb, album: t.album?.name, artistIds: a.map(\.id)))
    }
    func ok(_ a: AlbumItem) -> Bool {
        let h = singers(a.artists)
        return sung(a.title) && whitelist.allows(.album(KosherAlbum(id: a.id, title: a.title, artists: h.map(\.name), year: a.year, thumbnail: a.thumb, artistIds: h.map(\.id))))
    }
    func ok(_ a: ArtistItem) -> Bool { Self.halves([ArtistRef(name: a.name, id: a.id)]).allSatisfy { whitelist.allows(.artist(name: $0.name, id: $0.id)) } }
    func suggest(_ q: String) -> [String] { if names == nil { names = .init(whitelist: whitelist) }; return names!.suggest(q) }
}

/// One song on its way to a device, and where it goes.
struct Pick: Codable, Identifiable, Hashable {
    var track: Track
    var album = "", year = "", number = 0
    var playlist: String?
    var kind: String?        // Album, EP or Single
    var by: String?          // the album's singer: keeps an album with guests in one folder
    var singerRef: ArtistRef { let f = track.artists.first; guard let by else { return f ?? ArtistRef(name: "", id: "") }; return ArtistRef(name: by, id: track.artists.first { a in Kosher.halves([a]).contains { $0.name == by } }?.id ?? "") }
    var id: String { track.id + "|" + (playlist ?? "") }
    /// `folders`: playlists as folders of their own (players); otherwise the song sits with its singer and album (phones).
    @MainActor func path(_ latin: Bool, folders: Bool) -> [String] {
        func n(_ s: String) -> String { safeName(latin ? latinName(s) : s) }
        let lead = number > 0 && (playlist == nil || folders) ? String(format: "%02d ", number) : ""
        if folders, let p = playlist { return ["Playlists", n(p), lead + n(track.title) + ".mp3"] }
        let who = Names.of(singerRef); return [n(who.isEmpty ? "Unknown" : who), album.isEmpty ? "Songs" : n(album), lead + n(track.title) + ".mp3"]
    }
}
/// One spelling per singer, so a music player doesn't list "Ishay Ribo" and "ישי ריבו" as two people. English when YouTube has given it.
@MainActor enum Names {
    private static var kept = UserDefaults.standard.dictionary(forKey: "names") as? [String: String] ?? [:]
    static func of(_ a: ArtistRef) -> String {
        func latin(_ s: String) -> Bool { !s.unicodeScalars.contains { (0x5D0...0x5EA).contains($0.value) } }
        let h = Kosher.halves([a]).map(\.name), name = h.first(where: latin) ?? h[0]
        guard !a.id.isEmpty else { return name }
        if let k = kept[a.id] { return k }
        kept[a.id] = name; UserDefaults.standard.set(kept, forKey: "names"); return name
    }
    /// The English spelling, where songs being sent together have both.
    static func learn(_ t: [Track]) {
        for a in t.flatMap(\.artists) where !a.id.isEmpty { let h = Kosher.halves([a]).map(\.name); if let e = h.first(where: { x in !x.unicodeScalars.contains { (0x5D0...0x5EA).contains($0.value) } }), kept[a.id] == nil { kept[a.id] = e } }
        UserDefaults.standard.set(kept, forKey: "names")
    }
}
func latinName(_ s: String) -> String {
    guard s.unicodeScalars.contains(where: { $0.value >= 0x590 && $0.value < 0x600 }) else { return s }
    let plain = String(String.UnicodeScalarView(s.unicodeScalars.filter { !(0x591...0x5C7).contains($0.value) }))
    return (plain.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false) ?? plain)
        .replacingOccurrences(of: "ʻ", with: "").replacingOccurrences(of: "ʼ", with: "").capitalized
}

/// Gets songs ready: download, make an MP3 (every player takes those), remember it for next time.
@MainActor final class Maker {
    static let shared = Maker()
    private let dir: URL = { let u = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("mp3"); try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }()
    private var running: [String: Task<URL, Error>] = [:]
    private func file(_ id: String, _ k: Int) -> URL { dir.appendingPathComponent("\(id)-\(k).mp3") }
    private var gains = UserDefaults.standard.dictionary(forKey: "gains") as? [String: Double] ?? [:]
    /// How much a player should turn a song up or down so they all sound equally loud.
    func gain(_ id: String) -> Double? { gains[id] }
    private func keep(_ id: String, _ lufs: Double) { guard lufs > -60 else { return }; if gains.count > 5000 { gains = [:] }; gains[id] = -18 - lufs; UserDefaults.standard.set(gains, forKey: "gains") }
    func isReady(_ id: String) -> Bool { FileManager.default.fileExists(atPath: file(id, Prefs.shared.kbps).path) }
    func mp3(_ t: Track) async throws -> URL {
        let k = Prefs.shared.kbps, out = file(t.id, k), key = "\(t.id)-\(k)"
        if FileManager.default.fileExists(atPath: out.path) { return out }
        if let r = running[key] { return try await r.value }
        let task = Task { () throws -> URL in
            #if DEBUG
            if let f = Demo.file { try await Task.sleep(nanoseconds: 1_500_000_000); keep(t.id, try await Task.detached { try convert(f, out, k, expect: 0) }.value); return out }
            #endif
            let src = FileManager.default.temporaryDirectory.appendingPathComponent(t.id + ".m4a")
            // YouTube lists many album songs as their music video: take the song itself, without the film's intro and talking.
            var real = t
            if t.videoType == "video", let v = try? await Backend.shared.call("songVersion", [t.id, t.title, t.artists.first?.name ?? "", t.artists.first?.id ?? ""], as: Track?.self), Kosher.shared.ok(v) { real = v }
            let id = real.id, secs = real.duration
            var last: Error = Fail("Couldn't get the song.")
            for wait in [0.0, 2, 5] {      // patchy signal: try again before giving up
                if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
                do {
                    _ = try await withTimeout(240) { try await Backend.shared.download(id, to: src) }
                    keep(t.id, try await Task.detached(priority: .userInitiated) { try convert(src, out, k, expect: secs) }.value)
                    try? FileManager.default.removeItem(at: src); return out
                } catch is CancellationError { throw CancellationError() } catch { last = error; Backend.shared.addLog("make \(t.id): \(error.localizedDescription)") }
            }
            throw last is Fail ? last : Fail(Self.plain(last))
        }
        running[key] = task; defer { running[key] = nil }
        return try await task.value
    }
    /// What went wrong, in words that say what to do.
    static func plain(_ e: Error) -> String {
        let t = e.localizedDescription.lowercased()
        if t.contains("bot") || t.contains("login_required") { return "YouTube isn't giving songs to this internet connection right now. Try again later." }
        if t.contains("not playable") || t.contains("unavailable") { return "This song isn't available right now." }
        if e is URLError || e is EngineTimeout || t.contains("internet") || t.contains("offline") || t.contains("network") { return "The internet dropped out. Try again." }
        return "This song couldn't be downloaded. Try again."
    }
    func trim(keep: Set<String>, limit: Int = 600 << 20) {
        let f = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])) ?? []
        var all = f.map { u -> (URL, Date, Int) in let v = try? u.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]); return (u, v?.contentModificationDate ?? .distantPast, v?.fileSize ?? 0) }.sorted { $0.1 < $1.1 }
        var sum = all.reduce(0) { $0 + $1.2 }
        while sum > limit, !all.isEmpty { let x = all.removeFirst(); if keep.contains(String(x.0.lastPathComponent.prefix(11))) { continue }; try? FileManager.default.removeItem(at: x.0); sum -= x.2 }
    }
    private var covers: [String: Data] = [:]
    func cover(_ t: Track) async -> Data? {
        if let c = covers[t.thumb] { return c }
        guard let u = artURL(t.art, 500), let i = await ImageStore.shared.load(u) else { return nil }
        let side = min(i.size.width, i.size.height), f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = true
        let z = 480 / side
        let d = UIGraphicsImageRenderer(size: CGSize(width: 480, height: 480), format: f).jpegData(withCompressionQuality: 0.82) { _ in
            i.draw(in: CGRect(x: (480 - i.size.width * z) / 2, y: (480 - i.size.height * z) / 2, width: i.size.width * z, height: i.size.height * z)) }
        if covers.count > 60 { covers = [:] }; covers[t.thumb] = d; return d
    }
}

func convert(_ src: URL, _ out: URL, _ kbps: Int, expect: Int) throws -> Double {
    let asset = AVURLAsset(url: src)
    guard let tr = asset.tracks(withMediaType: .audio).first else { throw Fail("This song's sound couldn't be read.") }
    let reader = try AVAssetReader(asset: asset)
    let o = AVAssetReaderTrackOutput(track: tr, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2,
        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
    o.alwaysCopiesSampleData = false; reader.add(o)
    guard reader.startReading(), let lame = sl_new(44100, Int32(kbps)) else { throw reader.error ?? Fail("This song couldn't be converted.") }
    defer { sl_free(lame) }
    let tmp = out.appendingPathExtension("part"); FileManager.default.createFile(atPath: tmp.path, contents: nil)
    let h = try FileHandle(forWritingTo: tmp); defer { try? h.close() }
    let loud = loud_new(44100); var measured = false; defer { if !measured { _ = loud_end(loud) } }
    var frames = 0, buf = [UInt8](repeating: 0, count: 1 << 18)
    while let s = o.copyNextSampleBuffer() {
        try autoreleasepool {
            guard let b = CMSampleBufferGetDataBuffer(s) else { return }
            var pcm = Data(count: CMBlockBufferGetDataLength(b)); let bytes = pcm.count
            pcm.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(b, atOffset: 0, dataLength: bytes, destination: $0.baseAddress!) }
            let total = bytes / 4; var at = 0
            while at < total {
                let n = min(16384, total - at)
                let got = pcm.withUnsafeBytes { p in sl_encode(lame, p.bindMemory(to: Int16.self).baseAddress! + at * 2, Int32(n), &buf, Int32(buf.count)) }
                guard got >= 0 else { throw Fail("This song couldn't be converted.") }
                if got > 0 { try h.write(contentsOf: Data(buf[0..<Int(got)])) }
                at += n
            }
            pcm.withUnsafeBytes { loud_add(loud, $0.bindMemory(to: Int16.self).baseAddress!, Int32(total)) }
            frames += total
        }
    }
    guard reader.status == .completed, frames > 44100 else { throw reader.error ?? Fail("This song's sound stopped early.") }
    if expect > 30, frames / 44100 < expect * 9 / 10 { throw Fail("Only part of the song arrived.") }
    let got = sl_flush(lame, &buf, Int32(buf.count)); if got > 0 { try h.write(contentsOf: Data(buf[0..<Int(got)])) }
    try? FileManager.default.removeItem(at: out); try FileManager.default.moveItem(at: tmp, to: out)
    measured = true; return loud_end(loud)
}

@MainActor final class Prefs: ObservableObject {
    static let shared = Prefs()
    @Published var kbps = UserDefaults.standard.object(forKey: "kbps") as? Int ?? 192 { didSet { UserDefaults.standard.set(kbps, forKey: "kbps") } }
    @Published var latin = UserDefaults.standard.bool(forKey: "latin") { didSet { UserDefaults.standard.set(latin, forKey: "latin") } }
}

/// The songs picked, and sending them.
@MainActor final class Sync: ObservableObject {
    static let shared = Sync()
    enum Mark: Equatable { case waiting, getting, copying, done, already, failed(String) }
    enum Phase: Equatable { case idle, running, stopped(String), finished }
    @Published private(set) var picks: [Pick] = [] { didSet { if let d = try? JSONEncoder().encode(picks) { try? d.write(to: store, options: .atomic) } } }
    @Published private(set) var marks: [String: Mark] = [:]
    @Published private(set) var phase = Phase.idle
    @Published private(set) var sent = 0
    @Published private(set) var current: Pick?
    private(set) var madeLists: [String] = []
    private var job: Task<Void, Never>?, prep: Task<Void, Never>?
    private let store = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("picks.json")
    init() { if let d = try? Data(contentsOf: store), let p = try? JSONDecoder().decode([Pick].self, from: d) { picks = p }; prepare() }

    var finished: Int { marks.values.filter { switch $0 { case .done, .already, .failed: true; default: false } }.count }
    var running: Bool { phase == .running }
    var bytes: Int64 { picks.reduce(0) { $0 + Int64(max($1.track.duration, 60)) * Int64(Prefs.shared.kbps) * 125 + 70_000 } }
    var readyCount: Int { picks.filter { Maker.shared.isReady($0.track.id) }.count }
    func has(_ t: Track) -> Bool { picks.contains { $0.track.id == t.id } }
    func hasAll(_ t: [Track]) -> Bool { !t.isEmpty && t.allSatisfy(has) }
    func add(_ p: [Pick]) {
        guard !running else { return }
        if phase != .idle { reset() }
        let have = Set(picks.map(\.id)); var seen = Set<String>()
        picks += p.filter { Kosher.shared.ok($0.track) && !have.contains($0.id) && seen.insert($0.id).inserted }
        UIImpactFeedbackGenerator(style: .light).impactOccurred(); prepare()
    }
    func remove(_ ids: Set<String>) { guard !running else { return }; picks.removeAll { ids.contains($0.id) } }
    func removeSong(_ t: Track) { guard !running else { return }; picks.removeAll { $0.track.id == t.id } }
    func removeSongs(_ t: [Track]) { guard !running else { return }; let ids = Set(t.map(\.id)); picks.removeAll { ids.contains($0.track.id) } }
    func empty() { guard !running else { return }; picks = []; reset() }
    func reset() { phase = .idle; marks = [:]; sent = 0; current = nil }
    /// Starts fetching as soon as songs are picked, so plugging in and sending takes seconds.
    private func prepare() {
        prep?.cancel()
        prep = Task { for p in picks.prefix(40) { if Task.isCancelled || running { return }; if !Maker.shared.isReady(p.track.id) { _ = try? await Maker.shared.mp3(p.track); objectWillChange.send() } } }
    }
    func start() {
        guard !running, let t = Devices.shared.target else { return }
        prep?.cancel(); reset(); phase = .running; Devices.shared.busy = true
        UIApplication.shared.isIdleTimerDisabled = true
        let bg = UIApplication.shared.beginBackgroundTask()
        job = Task {
            await run(t)
            UIApplication.shared.isIdleTimerDisabled = false; UIApplication.shared.endBackgroundTask(bg)
            Devices.shared.busy = false; await Devices.shared.refresh()
        }
    }
    func stop() { job?.cancel() }
    private func run(_ target: SyncTarget) async {
        let list = picks, latin = Prefs.shared.latin
        list.forEach { marks[$0.id] = .waiting }
        let have: Set<String>
        do { have = Set(try await target.songs().map { $0.id.precomposedStringWithCanonicalMapping.lowercased() }) }
        catch { phase = .stopped(error.localizedDescription); return }
        var taken = Set<String>(), failed = 0, lists: [String: [[String]]] = [:], placed: [String: [String]] = [:]
        let folders = !target.playlistFiles
        Names.learn(list.map(\.track))
        for (i, p) in list.enumerated() {
            if Task.isCancelled { phase = .stopped("Stopped. The songs already copied are fine."); return }
            guard Kosher.shared.ok(p.track) else { marks[p.id] = .failed("Not on the kosher list"); failed += 1; continue }
            current = p
            var path = p.path(latin, folders: folders)
            if !folders, let was = placed[p.track.id] {      // the same song again, for a playlist: it's already there once
                if let l = p.playlist { lists[l, default: []].append(was) }; marks[p.id] = .already; sent += 1; continue
            }
            func key() -> String { path.joined(separator: "/").precomposedStringWithCanonicalMapping.lowercased() }
            if have.contains(key()) { placed[p.track.id] = path; if let l = p.playlist { lists[l, default: []].append(path) }; marks[p.id] = .already; sent += 1; continue }
            var n = 2; let base = path.last!.dropLast(4); while !taken.insert(key()).inserted { path[path.count - 1] = "\(base) (\(n)).mp3"; n += 1 }
            marks[p.id] = .getting
            for q in list.dropFirst(i + 1).prefix(2) { Task { _ = try? await Maker.shared.mp3(q.track) } }     // the next two meanwhile
            let data: Data
            do {
                let f = try await Maker.shared.mp3(p.track), cover = await Maker.shared.cover(p.track)
                func n(_ s: String) -> String { latin ? latinName(s) : s }
                let who = n(Names.of(p.singerRef)), mixed = folders && p.playlist != nil, artists = p.track.artists.map { n(Names.of($0)) }
                data = id3(SongTags(title: n(p.track.title), artist: artists.joined(separator: ", "), albumArtist: mixed ? "Various Artists" : who, album: n(mixed ? p.playlist! : p.album.isEmpty ? "Songs" : p.album), year: p.year, number: p.playlist == nil || folders ? p.number : 0, cover: cover, artists: artists, mixed: mixed,
                    genres: folders ? [] : list.filter { $0.track.id == p.track.id }.compactMap(\.playlist), kind: folders ? "" : ((p.kind ?? "").lowercased() + (p.album.range(of: "live|לייב|בהופעה", options: [.regularExpression, .caseInsensitive]) != nil && p.kind != nil ? "+live" : "")), gain: Maker.shared.gain(p.track.id))) + (try Data(contentsOf: f))
            } catch { marks[p.id] = .failed(error.localizedDescription); failed += 1; continue }
            marks[p.id] = .copying
            do { try await target.write(data, path); placed[p.track.id] = path; if let l = p.playlist { lists[l, default: []].append(path) }; marks[p.id] = .done; sent += 1 }
            catch {
                Backend.shared.addLog("copy: \(error)"); marks[p.id] = .failed(error.localizedDescription)
                let e = error as NSError, full = e.code == NSFileWriteOutOfSpaceError || (error as? PhoneTarget.Refused)?.code == 0x200C
                phase = .stopped(full ? "There's no space left. Remove some songs from it, then send again." : "Copying stopped: \(error.localizedDescription) Check the cable, then send again. It carries on where it left off.")
                UINotificationFeedbackGenerator().notificationOccurred(.error); return
            }
            await Devices.shared.updateSpace()
        }
        // Playlist files: what was sent before under the same name stays on them.
        madeLists = []
        if !folders {
            var saved = UserDefaults.standard.dictionary(forKey: "sentLists") as? [String: [[String]]] ?? [:]
            for (l, new) in lists {
                var got = Set<[String]>(); let all = ((saved[l] ?? []).filter { have.contains($0.joined(separator: "/").precomposedStringWithCanonicalMapping.lowercased()) } + new).filter { got.insert($0).inserted }
                do { try await target.write(m3u(l, all), ["Playlists", safeName(l) + ".m3u"]); saved[l] = all; madeLists.append(l) } catch { Backend.shared.addLog("playlist \(l): \(error.localizedDescription)") }
            }
            UserDefaults.standard.set(saved, forKey: "sentLists")
        }
        current = nil; phase = .finished; UINotificationFeedbackGenerator().notificationOccurred(failed == 0 ? .success : .warning)
        Maker.shared.trim(keep: [])
    }
    /// After sending: keep only the songs that didn't make it.
    func finish() { let bad = Set(marks.filter { if case .failed = $0.value { true } else { false } }.keys); picks.removeAll { !bad.contains($0.id) }; reset() }
}
