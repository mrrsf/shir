import SwiftUI
import UIKit

/// Opens and closes the side player. One number, `p` (0 closed, 1 open), drives everything, so the finger can grab it at any
/// point and letting go carries on at the same speed. The page beside it is laid out anew for every frame: covers, titles and
/// buttons glide to where they belong at that width. (It used to be a picture that dissolved into the new layout: for a moment
/// everything was there twice.)
@MainActor final class PanelMotion: NSObject, ObservableObject {
    static let shared = PanelMotion()
    @Published private(set) var p: CGFloat = 0
    /// How much room the panel takes (its width + margins).
    var shift: CGFloat = 0
    var tab = 0
    private struct Weak { weak var view: UIView? }
    private var navs: [Int: Weak] = [:]
    private var link: CADisplayLink?
    private var target: CGFloat = 0, speed: CGFloat = 0, last: CFTimeInterval = 0
    private let omega: CGFloat = 15        // settles in about 0.4 s without bouncing, as measured from Spotify

    func register(_ v: UIView?, tab: Int) { navs[tab] = Weak(view: v) }

    func animate(to t: CGFloat, speed v: CGFloat = 0) {
        target = t; speed = v
        guard p != t, link == nil else { return }
        last = CACurrentMediaTime()
        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }
    func drag(to value: CGFloat) { stop(); set(min(1, max(0, value))) }
    /// Straight to open or closed (the window changed size).
    func jump(to t: CGFloat) { stop(); target = t; speed = 0; set(t); refreshEdges() }

    /// Speed the finger had when it let go, used once by the closing animation.
    var released: CGFloat = 0
    func release() -> CGFloat { defer { released = 0 }; return released }

    private func stop() { link?.invalidate(); link = nil }
    private func set(_ v: CGFloat) {
        guard v != p else { return }
        // This is the animation: nothing on the page may start one of its own because of it.
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) { p = v }
    }
    @objc private func tick(_ l: CADisplayLink) {
        var dt = CGFloat(min(1.0 / 30, max(0, l.targetTimestamp - last)))
        last = l.targetTimestamp
        var x = p
        while dt > 0 {
            let h = min(dt, 1.0 / 240); dt -= h
            speed += (-omega * omega * (x - target) - 2 * omega * speed) * h
            x += speed * h
        }
        if abs(x - target) < 0.0008 && abs(speed) < 0.02 { stop(); set(target); refreshEdges() } else { set(min(1, max(0, x))) }
    }
    /// iOS works out a page's side margins (and where its scroll bar goes) from where the page is: have it look again at rest.
    private func refreshEdges() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.link == nil, let v = self.navs[self.tab]?.view, v.window != nil,
                  let nc = v.next as? UINavigationController else { return }
            let insets = nc.additionalSafeAreaInsets
            nc.additionalSafeAreaInsets.right = insets.right + 1
            v.layoutIfNeeded()
            nc.additionalSafeAreaInsets = insets
            v.layoutIfNeeded()
        }
    }
}

/// The page makes room for the player as it rises, frame by frame. Only the tab you're looking at does.
struct PanelRoom: ViewModifier {
    @ObservedObject var m = PanelMotion.shared
    let on: Bool, shift: CGFloat
    func body(content: Content) -> some View { content.padding(.leading, on ? (shift * m.p * 3).rounded() / 3 : 0) }
}

/// A grid with as many columns as fit. When the page gets wider or narrower the tiles grow and shrink with it, and when a column
/// comes or goes they glide to their new places.
struct SmoothGrid<C: View>: View {
    let minimum: CGFloat; var across: CGFloat = 14; var down: CGFloat = 14; var alignment = Alignment.center
    @ViewBuilder let content: () -> C
    @LabState private var count = 0
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: across, alignment: alignment), count: max(1, count)), alignment: .leading, spacing: down, content: content)
            .onGeometryChange(for: Int.self) { [minimum, across] g in max(1, Int((g.size.width + across) / (minimum + across))) } action: { n in
                if count == 0 { count = n } else if n != count { withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) { count = n } }
            }
            .opacity(count == 0 ? 0 : 1)
    }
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
