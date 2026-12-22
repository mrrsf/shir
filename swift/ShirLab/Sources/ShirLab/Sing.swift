import AVFoundation
import SwiftUI

// Sing (karaoke), like the Music app's: turns the singer down while the music plays on. iOS's own voice separator
// (AUSoundIsolation) picks the voice out of the sound as it plays, and as much of it as you ask is taken away again.
// Only used while Sing is on; otherwise the sound isn't touched at all.

@MainActor final class Sing: ObservableObject {
    static let shared = Sing()
    @Published private(set) var on = false
    /// How loud the singer is: 0 = gone, 1 = as recorded.
    @Published var level: Double = 0 { didSet { if on { SingTap.level.pointee = Float(level) } } }
    /// Shown under the seek bar.
    @Published private(set) var note = ""
    private var taps = NSMapTable<AVPlayerItem, SingTap>.weakToStrongObjects()
    private var timer: Timer?
    private var logged = Set<ObjectIdentifier>()

    func toggle() { on ? turnOff() : turnOn() }
    private func turnOn() {
        on = true; note = "Sing"
        SingTap.level.pointee = Float(level)
        keep(Player.shared.player.items())
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
    }
    private func turnOff() {
        on = false; note = ""
        timer?.invalidate(); timer = nil
        SingTap.level.pointee = 1             // the voice comes back smoothly, then the sound is left alone again
        let items = (taps.keyEnumerator().allObjects as? [AVPlayerItem]) ?? []
        Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !on else { return }
            items.forEach { $0.audioMix = nil }
            taps.removeAllObjects()
        }
    }
    /// Every song in line gets it while Sing is on (called as the song plays, so the next ones have it too).
    func keep(_ items: [AVPlayerItem]) {
        guard on else { return }
        for item in items where taps.object(forKey: item) == nil {
            let tap = SingTap()
            taps.setObject(tap, forKey: item)
            Task {
                // Long mixes that play while they download come in pieces, which iOS doesn't let apps work on.
                guard let track = try? await item.asset.loadTracks(withMediaType: .audio).first, let mix = tap.mix(track) else {
                    if on, Player.shared.player.currentItem === item { note = "Sing isn't available for this one" }
                    Backend.shared.addLog("sing: no audio track to work on")
                    return
                }
                guard on else { return }
                item.audioMix = mix
                if Player.shared.player.currentItem === item { note = "Sing" }
            }
        }
    }
    private func check() {
        guard let item = Player.shared.player.currentItem, let tap = taps.object(forKey: item) else { return }
        if tap.started, logged.insert(ObjectIdentifier(tap)).inserted { Backend.shared.addLog("sing: " + tap.how) }
        if tap.captured, !tap.measuring {
            tap.measuring = true
            Task.detached(priority: .userInitiated) {
                let r = tap.measure()
                await MainActor.run { Backend.shared.addLog(r) }
            }
        }
    }
}

/// The Music app's Sing button: tap to turn it on or off; while it's on, slide up for more of the singer, down for less.
struct SingButton: View {
    @ObservedObject var s = Sing.shared
    @LabState private var start: Double?
    @LabState private var moved = false
    private let w: CGFloat = 43, tall: CGFloat = 78
    var body: some View {
        ZStack(alignment: .bottom) {
            Color.clear
            if s.on { Rectangle().fill(.white).frame(height: tall * (0.44 + 0.56 * s.level)).transition(.opacity) }
            ZStack {
                Image(systemName: "music.microphone").font(.system(size: 19, weight: .medium))
                Image(systemName: "sparkle").font(.system(size: 6, weight: .bold)).offset(x: -10, y: -7)
                Image(systemName: "sparkle").font(.system(size: 6, weight: .bold)).offset(x: 10, y: 6)
            }.foregroundStyle(s.on ? Color.black.opacity(0.65) : .white).frame(width: w, height: s.on ? tall * 0.44 : w)
        }
        .frame(width: w, height: s.on ? tall : w)
        .clipShape(Capsule())
        .modifier(Glass(shape: Capsule()))
        .contentShape(Capsule())
        .highPriorityGesture(DragGesture(minimumDistance: 0)
            .onChanged { v in
                if start == nil { start = s.level; moved = false }
                if abs(v.translation.height) > 5 { moved = true }
                if s.on, moved, let a = start { s.level = min(1, max(0, a - v.translation.height / 90)) }
            }
            .onEnded { _ in
                if !moved { Haptics.tab(); withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { s.toggle() } }
                start = nil
            })
        .accessibilityElement()
        .accessibilityLabel("Sing").accessibilityAddTraits(.isButton)
        .accessibilityValue(s.on ? "Singer at \(Int(s.level * 100)) percent" : "Off")
        .accessibilityAction { s.toggle() }
        .accessibilityAdjustableAction { d in s.level = min(1, max(0, s.level + (d == .increment ? 0.1 : -0.1))) }
    }
}
