import AVFoundation
import SwiftUI

/// How one song goes into the next in a playlist with Mix on.
enum MixJoin: String, Codable, CaseIterable, Identifiable {
    case auto, blend, fade, cut, none
    var id: String { rawValue }
    var label: String { switch self { case .auto: "Auto"; case .blend: "Blend"; case .fade: "Fade"; case .cut: "Cut on the beat"; case .none: "None" } }
    var icon: String { switch self { case .auto: "sparkles"; case .blend: "circle.lefthalf.filled"; case .fade: "chart.line.downtrend.xyaxis"; case .cut: "scissors"; case .none: "minus" } }
    var about: String {
        switch self {
        case .auto: "Shir picks what suits these two songs, by their speed and key."
        case .blend: "The beats are lined up and both songs play together for a while."
        case .fade: "One song gets quieter while the next gets louder."
        case .cut: "The next song starts exactly on the beat."
        case .none: "The song plays to its very end."
        }
    }
}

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
        guard t.videoType != "video" else { return nil }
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
    nonisolated private static func read(_ u: URL, whole: Bool) async -> SongBeat? {
        await Task.detached(priority: .utility) { () -> SongBeat? in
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
            return BeatFinder.find(x, whole: whole)
        }.value
    }
}

<<<<<<< HEAD
/// When and how the next song comes in.
=======
/// When and how the next song comes in. Every song keeps its own speed: changing the speed of a song that's playing makes iOS
/// drop the sound for a moment each time. So how long two songs play together depends on how well their speeds match.
>>>>>>> main
struct MixPlan: Equatable {
    var outAt: Double       // in the song that's ending
    var inAt: Double        // in the song that's starting
    var secs: Double        // both together
<<<<<<< HEAD
    var rate: Double        // the next song's speed while they are, so the beats stay together
=======
>>>>>>> main
    var step: Double        // one beat
    var words: String

    static func make(_ a: SongBeat, _ b: SongBeat, _ join: MixJoin) -> MixPlan? {
        guard a.whole, b.whole, join != .none else { return nil }
        let out = a.endBpm > 0 ? a.endBpm : a.bpm, step = 60 / out
<<<<<<< HEAD
        // The next song's speed against this one's; half and double time go together too.
        let r = [1.0, 2, 0.5].map { out * $0 / b.bpm }.min { abs(log2($0)) < abs(log2($1)) }!
        let fits = abs(r - 1) <= 0.08, d = abs(a.hour - b.hour), ring = min(d, 12 - d), sweet = ring <= 1 || (ring == 2 && a.minor == b.minor)
        var beats = 0.0, kind = join
        if join == .auto { kind = fits && sweet ? .blend : fits ? .cut : .fade; if kind == .cut { beats = 8 } }
        let slow = out < 90 ? 0.5 : 1.0
        switch kind {
        case .blend: beats = 16 * slow
        case .cut: if join == .cut { beats = 0 } else { beats = 8 * slow }
        default: break
        }
        if kind == .fade {
            let secs = min(6, max(3, (a.last - 20) / 10))
            return MixPlan(outAt: max(5, a.last - secs), inAt: max(0, b.first - 0.1), secs: secs, rate: 1, step: 0, words: "fade \(Int(secs)) s")
        }
        if beats == 0 { return MixPlan(outAt: a.lastBeat, inAt: b.first, secs: 0.12, rate: 1, step: step, words: "cut on the beat") }
        let outAt = a.lastBeat - beats * step
        guard outAt > 15 else { return nil }
        return MixPlan(outAt: outAt, inAt: b.first, secs: beats * step, rate: fits ? r : 1, step: step, words: String(format: "blend %.0f beats, speed ×%.3f", beats, fits ? r : 1))
=======
        if join == .fade {
            let secs = min(6, max(3, (a.last - 20) / 10))
            return MixPlan(outAt: max(5, a.last - secs), inAt: max(0, b.first - 0.1), secs: secs, step: 0, words: "fade \(Int(secs)) s")
        }
        if join == .cut { return MixPlan(outAt: a.lastBeat, inAt: b.first, secs: 0.12, step: step, words: "cut on the beat") }
        // The next song's speed against this one's; half and double time go together too.
        let r = [1.0, 2, 0.5].map { out * $0 / b.bpm }.min { abs(log2($0)) < abs(log2($1)) }!, off = abs(r - 1)
        let d = abs(a.hour - b.hour), ring = min(d, 12 - d), sweet = ring <= 1 || (ring == 2 && a.minor == b.minor)
        // As long as the beats stay within an eighth of a beat of each other. Clashing keys or speeds: only a moment together,
        // the next song coming in right on the beat.
        var beats = off <= 0.008 ? 16.0 : off <= 0.016 ? 8 : off <= 0.032 ? 4 : 2
        if !sweet, join == .auto { beats = min(beats, 4) }
        while beats > 2, beats * step > 9 { beats /= 2 }
        let outAt = a.lastBeat - beats * step
        guard outAt > 15 else { return nil }
        return MixPlan(outAt: outAt, inAt: b.first, secs: beats * step, step: step, words: String(format: "together for %.0f beats, speeds %.1f%% apart", beats, off * 100))
>>>>>>> main
    }
    /// Loudness of each while both play: the new one comes up first, then the old one goes.
    func levels(_ x: Double) -> (old: Float, new: Float) {
        if step == 0 || secs < 1 { return (Float(cos(x * .pi / 2)), Float(sin(x * .pi / 2))) }
        return (Float(cos(max(0, (x - 0.35) / 0.65) * .pi / 2)), Float(sin(min(1, x / 0.6) * .pi / 2)))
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
    func join(_ a: String, _ b: String) -> MixJoin { joins?[Self.joinKey(a, b)].flatMap(MixJoin.init) ?? .auto }
}
