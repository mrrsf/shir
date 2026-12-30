import AVFoundation
import SwiftUI

/// The speed and key of every song you've mixed, worked out on the phone and kept.
@MainActor final class BeatStore: ObservableObject {
    static let shared = BeatStore()
    @Published private(set) var info: [String: SongBeat] = [:]
    @Published private(set) var left = 0            // songs still being listened to
    private var tried = Set<String>(), queue: [Track] = [], job: Task<Void, Never>?, whole = Set<String>()
    private let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("songBeats.json")
    private init() { if let d = try? Data(contentsOf: file), let x = try? JSONDecoder().decode([String: SongBeat].self, from: d) { info = x } }
    private func save() { let x = info, f = file; Task.detached(priority: .utility) { if let d = try? JSONEncoder().encode(x) { try? d.write(to: f, options: .atomic) } } }

    /// Labels for these songs, soon: from the song itself if it's on the phone, otherwise from a 30-second sample.
    func want(_ l: [Track]) {
        let have = Set(queue.map(\.id))
        let new = l.filter { info[$0.id] == nil && !tried.contains($0.id) && !have.contains($0.id) }
        guard !new.isEmpty else { return }
        queue += new; left = queue.count
        guard job == nil else { return }
        job = Task {
            // Four at a time: nearly all of it is waiting for the sample to arrive.
            while !queue.isEmpty {
                let four = Array(queue.prefix(4))
                let l = four.map { t in Task { await self.listen(t) } }
                for (t, j) in zip(four, l) {
                    if let b = await j.value { info[t.id] = b }
                    tried.insert(t.id); queue.removeAll { $0.id == t.id }; left = queue.count
                }
                save()
            }
            job = nil
        }
    }
    /// All of these known (or tried), for putting them in order.
    func all(_ l: [Track]) async {
        want(l); let ids = Set(l.map(\.id))
        queue = queue.filter { ids.contains($0.id) } + queue.filter { !ids.contains($0.id) }      // these first
        for _ in 0..<3000 { if !queue.contains(where: { ids.contains($0.id) }) { return }; try? await Task.sleep(nanoseconds: 200_000_000) }
    }
    func left(of l: [Track]) -> Int { let ids = Set(l.map(\.id)); return queue.filter { ids.contains($0.id) }.count }
    /// The whole song, for lining up its beats. Quick once it's on the phone (under a second).
    func full(_ id: String) {
        guard info[id]?.whole != true, !whole.contains(id), Library.shared.hasAudio(id) else { return }
        whole.insert(id)
        let u = Library.shared.fileURL(id)
        Task {
            guard let b = await Self.read(u, whole: true) else { return }
            info[id] = b; save()
        }
    }
    private func listen(_ t: Track) async -> SongBeat? {
        if Library.shared.hasAudio(t.id) { return await Self.read(Library.shared.fileURL(t.id), whole: true) }
        if let b = await sample(t) { return b }
        // Nowhere else: the song is fetched (it's needed to play it anyway).
        if t.videoType == "video" {
            let s = await Player.shared.sound(of: t), b = await listen(s)
            if let b { info[s.id] = b }; return b
        }
        _ = Library.shared.job(for: t.id)
        for _ in 0..<120 { if Library.shared.hasAudio(t.id) { return await Self.read(Library.shared.fileURL(t.id), whole: true) }; try? await Task.sleep(nanoseconds: 250_000_000) }
        return nil
    }
    private func sample(_ t: Track) async -> SongBeat? {
        var c = URLComponents(string: "https://api.deezer.com/search")!
        c.queryItems = [.init(name: "limit", value: "8"), .init(name: "q", value: t.title + " " + (t.artists.first?.name.components(separatedBy: " - ").first ?? ""))]
        guard let u = c.url, let (d, _) = try? await URLSession.shared.data(from: u), let l = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["data"] as? [[String: Any]] else { return nil }
        let want = SpotifyData.Song(title: t.title, artist: t.artists.first?.name.components(separatedBy: " - ").first ?? "", album: t.album?.name ?? "", seconds: t.duration > 0 ? t.duration : nil)
        let hit = l.first { x in
            guard let title = x["title"] as? String, let n = x["duration"] as? Int else { return false }
            let names = [(x["artist"] as? [String: Any])?["name"] as? String ?? ""], album = (x["album"] as? [String: Any])?["title"] as? String ?? ""
            // The same length to 2 seconds and the same name, by whichever spelling of the singer.
            return t.duration > 0 && abs(n - t.duration) <= 2 && (SpotifyData.score(want, title: title, artists: names, album: album, seconds: n) > 0 || SpotifyData.parts(title).name == SpotifyData.parts(t.title).name)
        }
        guard let p = hit?["preview"] as? String, let pu = URL(string: p), let (m, _) = try? await URLSession.shared.data(from: pu) else { return nil }
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("beat-\(t.id).mp3"); defer { try? FileManager.default.removeItem(at: f) }
        guard (try? m.write(to: f)) != nil else { return nil }
        return await Self.read(f, whole: false)
    }
    // The picture of each song's sound, for lining up bars and for the page where you choose a change.
    private var waves: [String: MixWave] = [:], drawing: [String: Task<MixWave?, Never>] = [:]
    func wave(_ id: String) -> MixWave? { if waves[id] == nil { Task { _ = await self.draw(id) } }; return waves[id] }
    func draw(_ id: String) async -> MixWave? {
        if let w = waves[id] { return w }
        if let t = drawing[id] { return await t.value }
        guard Library.shared.hasAudio(id) else { return nil }
        let u = Library.shared.fileURL(id), t = Task.detached(priority: .userInitiated) { () -> MixWave? in (await Self.samples(u)).map(MixWave.init) }
        drawing[id] = t; let w = await t.value; drawing[id] = nil
        if waves.count > 24 { waves = [:] }
        waves[id] = w; return w
    }
    nonisolated private static func read(_ u: URL, whole: Bool) async -> SongBeat? {
        await Task.detached(priority: .utility) { () -> SongBeat? in (await samples(u)).flatMap { BeatFinder.find($0, whole: whole) } }.value
    }
    nonisolated private static func samples(_ u: URL) async -> [Float]? {
            let a = AVURLAsset(url: u)
            guard let track = try? await a.loadTracks(withMediaType: .audio).first, let r = try? AVAssetReader(asset: a) else { return nil }
            let o = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: BeatFinder.rate, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false])
            o.alwaysCopiesSampleData = false; r.add(o); guard r.startReading() else { return nil }
            var x: [Float] = []; x.reserveCapacity(Int(BeatFinder.rate) * 240)
            while let s = o.copyNextSampleBuffer(), let b = CMSampleBufferGetDataBuffer(s) {
                let n = CMBlockBufferGetDataLength(b) / 4, at = x.count; guard n > 0 else { continue }
                x.append(contentsOf: repeatElement(0, count: n))
                x.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(b, atOffset: 0, dataLength: n * 4, destination: $0.baseAddress! + at * 4) }
                if x.count > Int(BeatFinder.rate) * 900 { break }      // a quarter of an hour is enough of anything
            }
            return x
    }
}

/// The key's colour on the DJ's wheel, as Spotify shows it.
func camelotColor(_ b: SongBeat) -> Color {
    // Measured from Spotify: 1 turquoise, 3 green, 4 sand, 5 peach, 6 pink, 10 lilac, 11 blue, 12 aqua.
    let hues: [Double] = [0.47, 0.36, 0.25, 0.13, 0.05, 0.98, 0.90, 0.80, 0.72, 0.65, 0.55, 0.50]
    return Color(hue: hues[b.hour - 1], saturation: b.minor ? 0.40 : 0.48, brightness: 0.94)
}

extension Playlist {
    static func joinKey(_ a: String, _ b: String) -> String { a + ">" + b }
    /// What you chose for this change; nil: Shir picks.
    func join(_ a: String, _ b: String) -> MixLook? { joins?[Self.joinKey(a, b)].flatMap(MixLook.init(text:)) }
}
