import SwiftUI
import UIKit

/// Whether the page beside the player is laid out narrow. Separate from the motion, so a moving panel never
/// redraws the pages.
@MainActor final class PanelLayout: ObservableObject {
    static let shared = PanelLayout()
    @Published fileprivate(set) var narrow = false
}

/// Opens and closes the side player like Spotify: the player rises, the page slides over in step with it, and the old
/// page layout dissolves into the new one on the way. One number, `p` (0 closed, 1 open), drives everything, so the
/// finger can grab it at any point and letting go carries on at the same speed.
///
/// The page is laid out once, hidden under a picture of itself; after that only layers move, which keeps every frame cheap.
@MainActor final class PanelMotion: NSObject, ObservableObject {
    static let shared = PanelMotion()
    @Published private(set) var p: CGFloat = 0
    /// How far the page moves over (panel width + margins).
    var shift: CGFloat = 0
    var tab = 0
    let host = UIView()
    private struct Weak { weak var view: UIView? }
    private var navs: [Int: Weak] = [:]
    private var picture: UIView?
    private var pictureFrom: CGFloat = 0   // where `p` was when the picture was taken
    private var link: CADisplayLink?
    private var target: CGFloat = 0, speed: CGFloat = 0, last: CFTimeInterval = 0, wait = 0
    private var settled: CFTimeInterval = 0
    private let omega: CGFloat = 15        // settles in about 0.4 s without bouncing, as measured from Spotify

    func register(_ v: UIView?, tab: Int) { navs[tab] = Weak(view: v) }

    func animate(to t: CGFloat, speed v: CGFloat = 0) {
        target = t; speed = v
        guard p != t || picture != nil else { return }
        prepare()
        guard link == nil else { return }
        last = CACurrentMediaTime()
        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }
    func drag(to value: CGFloat) {
        stop(); prepare()
        p = min(1, max(0, value)); apply()
    }
    /// Straight to open or closed (the window changed size).
    func jump(to t: CGFloat) {
        stop(); target = t; speed = 0; p = t
        PanelLayout.shared.narrow = t == 1
        clearPicture(); apply()
    }

    /// Speed the finger had when it let go, used once by the closing animation.
    var released: CGFloat = 0
    func release() -> CGFloat { defer { released = 0 }; return released }

    private func stop() { link?.invalidate(); link = nil }

    /// Before the first movement: take a picture of the page, then switch the real page to its other layout under it.
    private func prepare() {
        guard picture == nil, p == 0 || p == 1 else { return }
        pictureFrom = p
        if let nav = navs[tab]?.view, nav.window != nil, host.window != nil, let s = nav.snapshotView(afterScreenUpdates: false) {
            s.frame = nav.convert(nav.bounds, to: host)
            host.addSubview(s); picture = s
        }
        PanelLayout.shared.narrow = p == 0
        wait = 2   // let the new layout settle before anything moves
        settled = CACurrentMediaTime() + 0.05
        apply()
    }

    @objc private func tick(_ l: CADisplayLink) {
        if wait > 0 { wait -= 1; last = l.targetTimestamp; return }
        var dt = CGFloat(min(1.0 / 30, max(0, l.targetTimestamp - last)))
        last = l.targetTimestamp
        var x = p
        while dt > 0 {
            let h = min(dt, 1.0 / 240); dt -= h
            speed += (-omega * omega * (x - target) - 2 * omega * speed) * h
            x += speed * h
        }
        if abs(x - target) < 0.0008 && abs(speed) < 0.02 { p = target; stop(); finish() } else { p = min(1, max(0, x)) }
        apply()
    }

    private func finish() {
        let want = target == 1
        if PanelLayout.shared.narrow != want {
            // Turned back half way: restore the layout under the picture, then take the picture away.
            PanelLayout.shared.narrow = want
            Task { try? await Task.sleep(nanoseconds: 60_000_000); if self.link == nil && self.p == self.target { self.clearPicture() } }
        } else { clearPicture() }
    }
    private func clearPicture() { picture?.removeFromSuperview(); picture = nil; refreshEdges() }

    /// iOS works out a page's side margins (and where its scroll bar goes) from where the page is drawn. If it did that
    /// while the page was still moved over, the scroll bar stayed in the middle of the screen: have it look again at rest.
    private func refreshEdges() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.link == nil, self.picture == nil, let v = self.navs[self.tab]?.view, v.window != nil,
                  let nc = v.next as? UINavigationController else { return }
            let insets = nc.additionalSafeAreaInsets
            nc.additionalSafeAreaInsets.right = insets.right + 1
            v.layoutIfNeeded()
            nc.additionalSafeAreaInsets = insets
            v.layoutIfNeeded()
        }
    }

    private func apply() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if let s = picture {
            s.layer.transform = CATransform3DMakeTranslation(shift * (p - pictureFrom), 0, 0)
            s.alpha = 1 - min(1, max(0, (abs(p - pictureFrom) - 0.08) / 0.5))
        }
        // While the new layout settles (hidden under the picture) the page stays where it really is.
        let hidden = picture != nil && CACurrentMediaTime() < settled
        let x = hidden ? 0 : PanelLayout.shared.narrow ? shift * (p - 1) : shift * p
        for (t, w) in navs {
            // sublayerTransform moves what's drawn without changing any frame, so nothing is laid out again.
            w.view?.layer.sublayerTransform = t == tab && x != 0 ? CATransform3DMakeTranslation(x, 0, 0) : CATransform3DIdentity
        }
        CATransaction.commit()
    }
}

/// Holds the picture of the page while it moves.
struct PanelPicture: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView { let v = PanelMotion.shared.host; v.isUserInteractionEnabled = false; return v }
    func updateUIView(_ v: UIView, context: Context) {}
}

/// Tells PanelMotion which UIKit view holds a tab's pages.
struct NavProbe: UIViewRepresentable {
    let tab: Int
    final class Probe: UIView {
        var tab = 0
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            var r: UIResponder? = next
            while let x = r { if let nc = x as? UINavigationController { PanelMotion.shared.register(nc.view, tab: tab); return }; r = x.next }
        }
    }
    func makeUIView(context: Context) -> Probe { let v = Probe(); v.tab = tab; v.isUserInteractionEnabled = false; return v }
    func updateUIView(_ v: Probe, context: Context) {}
}

/// The panel's height follows the motion.
struct PanelRise: ViewModifier {
    @ObservedObject var m = PanelMotion.shared
    let height: CGFloat
    func body(content: Content) -> some View {
        content.offset(y: (1 - m.p) * (height + 40)).opacity(m.p == 0 ? 0 : 1)   // fully out of sight when closed
    }
}

/// Lays something over a view that fills the window, lined up with the window's own edge.
struct FullHeight<Over: View>: ViewModifier {
    var alignment = Alignment.topLeading
    @ViewBuilder let over: () -> Over
    func body(content: Content) -> some View { content.overlay(alignment: alignment, content: over) }
}

/// The small player fades out where it is while the big one comes up, and back in on the way down.
struct MiniFade: ViewModifier {
    @ObservedObject var m = PanelMotion.shared
    let on: Bool
    func body(content: Content) -> some View {
        content.opacity(on ? Double(min(1, max(0, (0.8 - m.p) / 0.65))) : 1).allowsHitTesting(!on || m.p < 0.3)
    }
}

// MARK: - Page margins

private struct PageEdgeKey: EnvironmentKey { static let defaultValue: CGFloat = 16 }
extension EnvironmentValues { var pageEdge: CGFloat { get { self[PageEdgeKey.self] } set { self[PageEdgeKey.self] = newValue } } }
/// The space at the sides of a page: 16 on a phone, 24 on wide screens, the same on every page.
private struct PageEdge: ViewModifier {
    @Environment(\.pageEdge) private var edge
    func body(content: Content) -> some View { content.padding(.horizontal, edge) }
}
extension View { func pageEdge() -> some View { modifier(PageEdge()) } }

// MARK: - Small touches used everywhere

/// Buttons, cards and rows sink slightly while pressed.
struct Press: ButtonStyle {
    func makeBody(configuration c: Configuration) -> some View {
        c.label.contentShape(Rectangle())   // the whole button takes taps, also where it's only an outline
            .scaleEffect(c.isPressed ? 0.96 : 1).opacity(c.isPressed ? 0.7 : 1)
            .animation(c.isPressed ? .easeOut(duration: 0.08) : .spring(response: 0.3, dampingFraction: 0.7), value: c.isPressed)
    }
}

/// The song's position. Kept apart from Player, so only clocks and progress bars redraw as it ticks.
@MainActor final class PlayClock: ObservableObject { @Published var time: Double = 0 }

/// A progress line that glides between ticks instead of stepping.
struct GlidingLine: View {
    @ObservedObject var clock = Player.shared.clock
    let duration: Double
    var back = Color.white.opacity(0.25)
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(back)
                Capsule().fill(.white).frame(width: g.size.width * CGFloat(duration > 0 ? min(1, clock.time / duration) : 0))
                    .animation(.linear(duration: 0.25), value: clock.time)
            }
        }.frame(height: 2)
    }
}

/// Spotify's thin seek bar with times: the dot grows while you drag.
struct SpSeekBar: View {
    @ObservedObject var clock = Player.shared.clock
    let duration: Double
    @LabState private var drag: Double?
    func fmt(_ s: Double) -> String { let s = Int(max(0, s)); return String(format: "%d:%02d", s / 60, s % 60) }
    var body: some View {
        let total = max(1, duration), cur = drag ?? clock.time
        VStack(spacing: 4) {
            GeometryReader { g in
                let x = g.size.width * CGFloat(min(1, max(0, cur / total)))
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.3)).frame(height: drag == nil ? 4 : 6)
                    Capsule().fill(.white).frame(width: x, height: drag == nil ? 4 : 6)
                    Circle().fill(.white).frame(width: 12, height: 12).scaleEffect(drag == nil ? 1 : 1.5).offset(x: x - 6)
                }
                .animation(drag == nil ? .linear(duration: 0.25) : nil, value: cur)
                .animation(.spring(response: 0.25, dampingFraction: 0.8), value: drag == nil)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in drag = Double(max(0, min(1, v.location.x / max(1, g.size.width)))) * total }
                    .onEnded { _ in if let d = drag { Player.shared.seek(d) }; drag = nil })
            }.frame(height: 20)
            HStack { Text(fmt(cur)); Spacer(); Text("-" + fmt(max(0, duration - cur))) }
                .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.7))
        }
    }
}
