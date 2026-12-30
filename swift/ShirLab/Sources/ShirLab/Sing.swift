import AVFoundation
import SwiftUI

// Sing (karaoke), like the Music app's: turns the singer down while the music plays on. VoiceRemover makes a version of the
// song without the singer, just ahead of where it's playing, and SingTap mixes it with the song as the slider asks.
// Only used while Sing is on; otherwise the sound isn't touched at all.

@MainActor final class Sing: ObservableObject {
    static let shared = Sing()
    @Published private(set) var on = false
    /// How loud the singer is: 0 = gone, 1 = as recorded.
    @Published var level: Double = 0 { didSet { if on { SingTap.level.pointee = Float(level) } } }
    /// Shown under the seek bar.
    @Published private(set) var note = ""
    /// What's been set up for a song in line.
    private final class Setup { var tap: SingTap?; var problem: String?; var logged = false }
    private var setups = NSMapTable<AVPlayerItem, Setup>.weakToStrongObjects()
    /// The last song worked on, so turning Sing off and on again is instant.
    private var recent: (path: String, remover: VoiceRemover)?
    private var timer: Timer?

    func toggle() { on ? turnOff() : turnOn() }
    private func turnOn() {
        on = true; note = Self.wait
        level = 0                              // always starts with the singer gone, wherever the slider was left
        for i in (setups.keyEnumerator().allObjects as? [AVPlayerItem]) ?? [] where setups.object(forKey: i)?.tap == nil { setups.removeObject(forKey: i) }   // try those again
        SingTap.level.pointee = Float(level)
        Player.shared.plainSong()              // it works on the song's own file, not on a change's
        keep(Player.shared.player.items())
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
    }
    private func turnOff() {
        on = false; note = ""
        timer?.invalidate(); timer = nil
        SingTap.level.pointee = 1             // the voice comes back smoothly; songs already set up stay so, untouched, ready for the next tap
    }
    static let wait = "Getting ready…"
    var busy: Bool { on && note == Self.wait }
    /// Loads the model as soon as the button is on the screen, so the first tap doesn't have to wait for that.
    func warmUp() {
        guard let model = Backend.resourceBundle.url(forResource: "Voice", withExtension: "mlmodelc") else { return }
        Task.detached(priority: .utility) { _ = try? await VoiceNet.shared(model) }
    }
    /// Every song in line gets it while Sing is on (called as the song plays, so the next ones have it too).
    func keep(_ items: [AVPlayerItem]) {
        guard on else { return }
        for item in items where setups.object(forKey: item) == nil {
            let s = Setup(); setups.setObject(s, forKey: item)
            let playing = item === Player.shared.player.currentItem
            Task {
                do { try await setUp(s, item, at: playing ? Player.shared.time : 0) }
                catch let VoiceRemover.Problem.message(m) { s.problem = m } catch { s.problem = error.localizedDescription }
                if let p = s.problem { Backend.shared.addLog("sing: " + p) }
            }
        }
    }
    private func setUp(_ s: Setup, _ item: AVPlayerItem, at time: Double) async throws {
        guard let model = Backend.resourceBundle.url(forResource: "Voice", withExtension: "mlmodelc") else { throw VoiceRemover.Problem.message("the voice model is missing") }
        guard let url = (item.asset as? AVURLAsset)?.url else { throw VoiceRemover.Problem.message("no file") }
        // Playing while it downloads (how most songs start when they aren't on the phone yet): iOS gives no access to that
        // sound. So: finish the download, get the singer out, then carry on from the file at the same spot.
        if url.scheme == "shirlong" {
            let file: URL
            do { file = try await Player.shared.fileOnceDownloaded() } catch is CancellationError { return }
            guard on, Player.shared.player.currentItem === item else { return }
            let r = try await remover(file, at: Player.shared.time, model)
            let next = Player.shared.item(from: file)
            guard let track = try await next.asset.loadTracks(withMediaType: .audio).first else { throw VoiceRemover.Problem.message("no sound in the file") }
            let tap = SingTap(r)
            guard let mix = tap.mix(track) else { throw VoiceRemover.Problem.message("iOS didn't allow working on the sound") }
            next.audioMix = mix
            // Switch when the coming seconds are ready, so the singer is gone from the first moment.
            for _ in 0..<150 where on && r.failed == nil {
                r.playhead = Int(Player.shared.time * r.rate)
                if r.has(r.playhead, Int(r.rate * 2)) { break }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            guard on, r.failed == nil else { s.problem = r.failed; return }
            let n = Setup(); n.tap = tap; setups.setObject(n, forKey: next)
            if await Player.shared.carryOn(with: next, insteadOf: item) { Backend.shared.addLog("sing: carried on from the finished download") }
            return
        }
        // The song's own file, or the one its download is writing (then as soon as that's finished).
        let file: URL
        if url.isFileURL { file = url }
        else if url.scheme == "shirstream", let id = url.host(percentEncoded: false) { file = try await Library.shared.job(for: id).finished() }
        else { throw VoiceRemover.Problem.message(Player.shared.videoOn ? "a music video" : "unknown source \(url.scheme ?? "")") }
        let r = try await remover(file, at: time, model)
        guard on, let track = try await item.asset.loadTracks(withMediaType: .audio).first else { return }
        let tap = SingTap(r)
        guard let mix = tap.mix(track) else { throw VoiceRemover.Problem.message("iOS didn't allow working on the sound") }
        s.tap = tap; item.audioMix = mix
    }
    private func remover(_ file: URL, at time: Double, _ model: URL) async throws -> VoiceRemover {
        if let k = recent, k.path == file.path { return k.remover }
        let r = try await VoiceRemover(file: file, playingAt: time)
        VoiceRemover.start(r, model: model)
        recent = (file.path, r)
        return r
    }
    private func check() {
        guard let item = Player.shared.player.currentItem, let s = setups.object(forKey: item) else { return }
        let new: String
        if s.problem != nil || s.tap?.remover.failed != nil { new = Player.shared.videoOn ? "Switch to the song to sing" : "Sing isn't available for this one" }
        else if let t = s.tap, t.working || !Player.shared.isPlaying { new = "Sing" } else { new = Self.wait }
        if new != note { note = new }
        guard let t = s.tap else { return }
        if !s.logged, let f = t.remover.failed { s.logged = true; Backend.shared.addLog("sing: failed: \(f)") }
        if !s.logged, let f = t.remover.firstAfter, !t.format.isEmpty {
            s.logged = true; Backend.shared.addLog(String(format: "sing: first piece after %.1f s, then %.2f s for every %.1f s of song; ", f, t.remover.perPiece, Double(VoiceRemover.piece) / t.remover.rate) + t.format)
        }
        if t.captured, !t.measuring {
            t.measuring = true
            Task.detached(priority: .userInitiated) {
                let r = t.measure()
                if let r { await MainActor.run { Backend.shared.addLog(r) } }
            }
        }
    }
}

/// What Sing is doing, where there's no seek bar to say it: getting ready, or not possible for this song.
struct SingNote: View {
    @ObservedObject var s = Sing.shared
    var body: some View {
        if s.on, s.note != "Sing", !s.note.isEmpty { Text(s.note).font(.footnote.weight(.semibold)).foregroundStyle(.white.opacity(0.75)).transition(.opacity) }
    }
}

/// The Music app's Sing button: tap to turn it on or off; while it's on, slide up for more of the singer, down for less.
/// `across`: lies down, for a row of buttons; then slide right for more, left for less.
struct SingButton: View {
    var across = false
    @ObservedObject var s = Sing.shared
    @LabState private var start: Double?
    @LabState private var moved = false
    private var w: CGFloat { across ? 40 : 43 }
    private var tall: CGFloat { 78 }
    private var mic: some View {
        ZStack {
            Image(systemName: "music.microphone").font(.system(size: 19, weight: .medium))
            Image(systemName: "sparkle").font(.system(size: 6, weight: .bold)).offset(x: -10, y: -7)
            Image(systemName: "sparkle").font(.system(size: 6, weight: .bold)).offset(x: 10, y: 6)
        }
        .opacity(s.busy ? 0.45 : 1).animation(s.busy ? .easeInOut(duration: 0.6).repeatForever(autoreverses: true) : .default, value: s.busy)
        .frame(width: across && s.on ? tall * 0.5 : w, height: !across && s.on ? tall * 0.44 : w)
    }
    var body: some View {
        let side: Alignment = across ? .leading : .bottom
        ZStack(alignment: side) {
            Color.clear
            // Like the Music app's: a sliver of white at the lowest, and the microphone turns dark where the white covers it.
            let fill = s.on ? tall * (0.13 + 0.87 * s.level) : 0
            if s.on { Rectangle().fill(.white).frame(width: across ? fill : nil, height: across ? nil : fill).transition(.opacity) }
            mic.foregroundStyle(.white)
            if s.on { mic.foregroundStyle(Color.black.opacity(0.65)).background(.white).mask(alignment: side) { Rectangle().frame(width: across ? fill : nil, height: across ? nil : fill) } }
        }
        .frame(width: across && s.on ? tall : w, height: !across && s.on ? tall : w)
        .clipShape(Capsule())
        .modifier(Glass(shape: Capsule()))
        .contentShape(Capsule())
        .highPriorityGesture(DragGesture(minimumDistance: 0)
            .onChanged { v in
                if start == nil { start = s.level; moved = false }
                let by = across ? v.translation.width : -v.translation.height
                if s.on, abs(by) > 8 { moved = true }          // while it's off, a finger that slips a little is still a tap
                if s.on, moved, let a = start { s.level = min(1, max(0, a + by / 90)) }
            }
            .onEnded { _ in
                if !moved { Haptics.tab(); withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { s.toggle() } }
                start = nil
            })
        .onAppear { s.warmUp() }
        .accessibilityElement()
        .accessibilityLabel("Sing").accessibilityAddTraits(.isButton)
        .accessibilityValue(s.on ? "Singer at \(Int(s.level * 100)) percent" : "Off")
        .accessibilityAction { s.toggle() }
        .accessibilityAdjustableAction { d in s.level = min(1, max(0, s.level + (d == .increment ? 0.1 : -0.1))) }
    }
}
