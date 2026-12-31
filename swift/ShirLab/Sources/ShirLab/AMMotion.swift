import SwiftUI
import UIKit

// How things move in the Apple Music theme, measured frame by frame from recordings of the Music app on the iPhone Duo (iOS 27):
// the player growing out of the small one, a card growing into its page, titles that glide, swiping a song, the short message.

// MARK: The player grows out of the small player

/// One number drives it all: `p`, 0 = the small player, 1 = the whole screen. The card's edges and the cover each go in a straight
/// line from where they are in the small player to where they belong, all with the same `p`; what's left halves about every
/// 0.05 s, without a bounce. The finger pulls the card down (`y`) and letting go carries on at the finger's speed.
@MainActor final class AMRise: NSObject, ObservableObject {
    static let shared = AMRise()
    @Published private(set) var p: CGFloat = 1
    @Published private(set) var y: CGFloat = 0
    /// The player is up: the small one hides its own cover and words, which are the ones flying.
    @Published private(set) var up = false
    weak var bar: UIView?, art: UIView?
    private(set) var from = CGRect.zero, fromArt = CGRect.zero, full = CGRect.zero
    private weak var host: UIView?
    private let dim = UIView()
    /// The card itself is the system's Liquid Glass, as the small player is, so one turns into the other without a change of looks.
    private let glass: UIVisualEffectView = {
        let v = UIVisualEffectView()
        if #available(iOS 26.0, *) { v.effect = UIGlassEffect(style: .regular) } else { v.effect = UIBlurEffect(style: .systemUltraThinMaterialDark); v.clipsToBounds = true }
        v.overrideUserInterfaceStyle = .dark; v.isUserInteractionEnabled = false
        return v
    }()
    /// The real small player with its glass: out of sight while the card is there, or there'd be glass on glass.
    private weak var real: UIView?
    private func hideReal(_ on: Bool) {
        if on, real == nil, let b = bar, b.window != nil {
            var v: UIView = b
            while let s = v.superview, !(s is UIWindow), s.bounds.width <= b.bounds.width + 24, s.bounds.height <= b.bounds.height + 24 { v = s }
            real = v
        }
        real?.alpha = on ? 0 : 1
        if !on { real = nil }
    }
    private var link: CADisplayLink?, last: CFTimeInterval = 0, target: CGFloat = 1, speed: CGFloat = 0, ySpeed: CGFloat = 0
    private var done: (() -> Void)?
    var omega: CGFloat = 15      // the tests slow it down to take pictures on the way

    private func look() {
        guard let w = host?.window ?? bar?.window ?? UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
        full = w.bounds
        if let b = bar, b.window === w, b.bounds.width > 60 { from = b.convert(b.bounds, to: nil) }
        else { from = CGRect(x: 16, y: full.height - 120, width: full.width - 32, height: 48) }
        if let a = art, a.window === w, a.bounds.width > 10 { fromArt = a.convert(a.bounds, to: nil) }
        else { fromArt = CGRect(x: from.minX + 10, y: from.midY - 16, width: 32, height: 32) }
    }
    /// Before the player is put on screen.
    func ready() {
        stop(); done = nil; host = nil; look(); p = 0; y = 0; up = true
        // If the player's view never reported in, it's simply shown: better without the movement than a screen you can't use.
        Task { try? await Task.sleep(nanoseconds: 700_000_000); if up, p == 0, link == nil, host == nil { Backend.shared.addLog("player: shown without its movement"); gone() } }
    }
    /// The player's view is on screen now (AMRiseProbe).
    func attach(_ v: UIView) {
        guard up else { return }
        host = v; look()
        if let s = v.superview { dim.frame = s.bounds; dim.autoresizingMask = [.flexibleWidth, .flexibleHeight]; dim.backgroundColor = .black; dim.isUserInteractionEnabled = false; s.insertSubview(dim, belowSubview: v); s.insertSubview(glass, belowSubview: v) }
        hideReal(true)
        draw(); run(to: 1)
    }
    func close(_ then: @escaping () -> Void) {
        guard host?.window != nil else { then(); gone(); return }
        done = then; look(); up = true; hideReal(true)
        run(to: 0, speed: -max(0, ySpeed) / max(200, from.minY - y))
    }
    /// The open player always fills the window. After the window changed size (the Duo folding, iOS's pictures for the app switcher)
    /// it was once seen left at another size: cut off at the bottom, with the page showing under it.
    func fit() {
        guard up, resting, link == nil, var v = host, let w = v.window, UIApplication.shared.applicationState == .active else { return }
        while v !== w, let s = v.superview {
            if v.transform.isIdentity, abs(v.frame.height - s.bounds.height) > 1 || abs(v.frame.width - s.bounds.width) > 1 || abs(v.frame.minX) > 1 || abs(v.frame.minY) > 1 {
                Backend.shared.addLog("player: \(type(of: v)) was \(v.frame) in \(s.bounds), window \(w.bounds), safe \(w.safeAreaInsets): put right")
                v.frame = s.bounds; v.setNeedsLayout()
            }
            v = s
        }
    }
    /// The player was taken away some other way.
    func gone() { stop(); host?.layer.mask = nil; dim.removeFromSuperview(); glass.removeFromSuperview(); hideReal(false); up = false; p = 1; y = 0; ySpeed = 0; done = nil }
    func drag(_ v: CGFloat) { guard target == 1 else { return }; stop(); quiet { p = 1; y = max(0, v) }; draw() }
    func letGo(speed v: CGFloat) { ySpeed = v }
    func back() { run(to: 1) }

    /// On its way down. The small player's buttons are back almost at once then; on the way up they go slowly.
    var closing: Bool { target == 0 }
    /// The card, in the window.
    var card: CGRect {
        func l(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * p }
        let f = full.offsetBy(dx: 0, dy: y)
        return CGRect(x: l(from.minX, f.minX), y: l(from.minY, f.minY), width: l(from.width, f.width), height: l(from.height, f.height))
    }
    var resting: Bool { p == 1 && y == 0 }
    private func quiet(_ f: () -> Void) { var t = Transaction(); t.disablesAnimations = true; withTransaction(t, f) }
    private func stop() { link?.invalidate(); link = nil }
    private func run(to t: CGFloat, speed v: CGFloat = 0) {
        target = t; speed = v
        if UIAccessibility.isReduceMotionEnabled { quiet { p = t; y = 0 }; draw(); finish(); return }
        guard link == nil else { return }
        last = CACurrentMediaTime()
        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common); link = l
    }
    @objc private func tick(_ l: CADisplayLink) {
        var dt = CGFloat(min(1.0 / 30, max(0, l.targetTimestamp - last))), a = p, b = y
        last = l.targetTimestamp
        while dt > 0 {
            let h = min(dt, 1.0 / 240); dt -= h
            speed += (-omega * omega * (a - target) - 2 * omega * speed) * h; a += speed * h
            if target == 1 { ySpeed += (-omega * omega * b - 2 * omega * ySpeed) * h; b += ySpeed * h }
        }
        // About a point to go: there. (Waiting for the last hundredth of a point kept the card up for a moment too long.)
        let there = abs(a - target) * max(1, full.height) < (target == 0 ? 1.2 : 0.4) && (target == 0 || abs(b) < 0.3)
        quiet { p = there ? target : min(1, max(0, a)); y = there ? 0 : max(0, b) }
        draw(); if there { finish() }
    }
    private func finish() {
        stop(); speed = 0; ySpeed = 0
        guard target == 0 else { return }
        // It stays as small as it is until it's really off the screen (gone): put back now, it was seen again for a moment.
        // The real one is back underneath first, so there's no moment without either.
        hideReal(false); up = false
        let d = done; done = nil; d?()
    }
    /// The card's outline. Only there while it moves: under an outline, glass buttons stop being glass.
    private func draw() {
        guard let v = host else { return }
        dim.alpha = 0.5 * p * (1 - min(1, y / max(1, full.height)))
        guard !resting else { v.layer.mask = nil; glass.isHidden = true; return }
        glass.isHidden = false
        let c = card, r = min(c.height / 2, from.height / 2 + (52 - from.height / 2) * min(1, p * 1.6))
        let m = (v.layer.mask as? CAShapeLayer) ?? CAShapeLayer()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        m.path = UIBezierPath(roundedRect: v.convert(c, from: nil), cornerRadius: r).cgPath
        if v.layer.mask !== m { v.layer.mask = m }
        if let s = v.superview { glass.frame = s.convert(c, from: nil) }
        if #available(iOS 26.0, *) { glass.cornerConfiguration = .corners(radius: .fixed(r)) } else { glass.layer.cornerRadius = r }
        CATransaction.commit()
    }
    /// 0 before `a`, 1 after `b`.
    static func ramp(_ p: CGFloat, _ a: CGFloat, _ b: CGFloat) -> Double { Double(min(1, max(0, (p - a) / (b - a)))) }
}

/// Marks a view, so AMRise can ask where it is on the screen at any moment.
struct AMSpot: UIViewRepresentable {
    enum Kind { case bar, art, host }
    let kind: Kind
    final class V: UIView {
        var kind = Kind.bar
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            switch kind {
            case .bar: AMRise.shared.bar = self
            case .art: AMRise.shared.art = self
            case .host:
                var r: UIResponder? = self
                while let x = r { if let c = x as? UIViewController, c.parent == nil, c.presentingViewController != nil { AMRise.shared.attach(c.view); return }; r = x.next }
            }
        }
    }
    func makeUIView(context: Context) -> V { let v = V(); v.kind = kind; v.isUserInteractionEnabled = false; v.backgroundColor = .clear; return v }
    func updateUIView(_ v: V, context: Context) {}
}

/// Words and buttons of the player: they're there once the card is more than half way.
struct AMRiseIn: ViewModifier {
    @ObservedObject var m = AMRise.shared
    var backdrop = false
    func body(content: Content) -> some View {
        content.opacity(backdrop ? (m.closing ? AMRise.ramp(m.p, 0.08, 0.5) : AMRise.ramp(m.p, 0.35, 0.97)) : (m.closing ? AMRise.ramp(m.p, 0.6, 0.92) : AMRise.ramp(m.p, 0.48, 0.85)))
    }
}
/// The cover: one picture all the way, from its place in the small player to its place in the big one.
struct AMRiseCover: ViewModifier {
    @ObservedObject var m = AMRise.shared
    /// How much smaller it's drawn than its place (it sinks back while paused).
    let drawn: CGFloat
    func body(content: Content) -> some View {
        let p = m.p, art = m.fromArt, card = m.card, y = m.y, on = p < 1, drawn = drawn
        content.visualEffect { c, g in
            guard on else { return c.scaleEffect(1).offset(x: 0, y: 0) }
            let f = g.frame(in: .global), end = CGPoint(x: f.midX - card.minX, y: f.midY - card.minY + y)       // where it belongs with the card full size
            let s = art.width / max(1, f.width * drawn)
            let at = CGPoint(x: art.midX + (end.x - art.midX) * p, y: art.midY + (end.y - art.midY) * p)
            return c.scaleEffect(s + (1 - s) * p).offset(x: at.x - f.midX, y: at.y - f.midY)
        }
    }
}
/// The whole player: goes along with the card, and takes the pull.
struct AMRiseHost: ViewModifier {
    @ObservedObject var m = AMRise.shared
    let close: () -> Void
    @LabState private var on = false
    @LabState private var asked: CGPoint?
    func body(content: Content) -> some View {
        content
            .offset(x: m.resting ? 0 : m.card.minX, y: m.resting ? 0 : m.card.minY)
            .overlay(alignment: .topLeading) {
                if !m.resting {
                    GeometryReader { _ in
                        // Going up, what's at the right stays at the card's right edge; coming down it's where it will end.
                        AMMiniWords().frame(width: m.closing ? m.from.width : m.card.width, height: m.from.height)
                            .offset(x: m.card.minX, y: m.card.minY).opacity(m.closing ? 1 - AMRise.ramp(m.p, 0.9, 0.99) : 1 - AMRise.ramp(m.p, 0.35, 0.78))
                    }.ignoresSafeArea().allowsHitTesting(false)
                }
            }
            .background(AMSpot(kind: .host).frame(width: 1, height: 1))
            .simultaneousGesture(DragGesture(minimumDistance: 14, coordinateSpace: .global)
                .onChanged { v in
                    if asked != v.startLocation {      // decided once per touch
                        asked = v.startLocation
                        on = PlayerDrag.shared.allowed(at: v.startLocation) && v.startLocation.y < m.full.height * 0.6 && v.translation.height > abs(v.translation.width)
                    }
                    if on { m.drag(v.translation.height - 14) }
                }
                .onEnded { v in
                    asked = nil
                    guard on else { return }
                    on = false; m.letGo(speed: v.velocity.height)
                    if v.translation.height > 140 || v.predictedEndTranslation.height > 320 { close() } else { m.back() }
                })
            .onDisappear { m.gone() }
    }
}
/// The small player's words and buttons on the growing card, where they were; the cover has already left.
struct AMMiniWords: View {
    @ObservedObject var p = Player.shared
    @ObservedObject var m = AMRise.shared
    private func icon(_ n: String, _ on: Bool = false) -> some View { Image(systemName: n).font(.system(size: 17, weight: .semibold)).foregroundStyle(on ? amTabBlue : .white).frame(width: 38, height: 34) }
    private var play: some View { Image(systemName: p.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 19)).frame(width: 34, height: 34) }
    private func words(_ t: Track) -> some View {
        HStack(spacing: 10) {
            Color.clear.frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 0) {
                AMGlide(text: t.title).font(.subheadline.weight(.semibold))
                Text(p.loading ? "Loading…" : (p.error ?? t.artistLine)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
        }
    }
    var body: some View {
        if let t = p.current {
            Group {
                // The Duo open: the same row as the wide bar (AMAccessory.wide).
                if m.from.width >= 480 {
                    HStack(spacing: 6) {
                        icon("shuffle", p.shuffle); icon("backward.fill"); play; icon("forward.fill"); icon(p.repeatOne ? "repeat.1" : "repeat", p.repeatOne || p.repeatAll)
                        words(t).padding(.leading, 10)
                        icon("ellipsis"); icon("quote.bubble"); icon("list.bullet")
                    }
                } else {
                    HStack(spacing: 10) { words(t); play; Image(systemName: "forward.fill").font(.system(size: 17)).frame(width: 34, height: 34) }
                }
            }.foregroundStyle(.white).padding(.horizontal, 10)
        }
    }
}
/// What's in the real small player while the big one is up.
struct AMMiniHide: ViewModifier {
    @ObservedObject var m = AMRise.shared
    func body(content: Content) -> some View { content.opacity(m.up ? 0 : 1) }
}

// MARK: A card grows into its page

/// Which card was tapped for a page: the same mix can be on Home more than once, and it has to come out of the one you touched.
@MainActor enum AMCardTap { static var from: [Route: String] = [:] }
private struct AMZoomKey: EnvironmentKey { static let defaultValue: Namespace.ID? = nil }
extension EnvironmentValues { var amZoom: Namespace.ID? { get { self[AMZoomKey.self] } set { self[AMZoomKey.self] = newValue } } }

/// A card that opens a page. `edge` is the part of the label the page grows out of.
struct AMCardLink<L: View>: View {
    let route: Route
    @ViewBuilder let label: (String) -> L
    @LabState private var me = UUID().uuidString
    var body: some View {
        Button { AMCardTap.from[route] = me; Nav.shared.open(route) } label: { label(me) }.buttonStyle(Press())
    }
}
struct AMCardEdge: ViewModifier {
    let id: String; var radius: CGFloat = amRadius
    @Environment(\.amZoom) private var ns
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), let ns { content.matchedTransitionSource(id: id, in: ns) { $0.clipShape(.rect(cornerRadius: radius, style: .continuous)) } } else { content }
    }
}
struct AMCardPage: ViewModifier {
    let route: Route
    @Environment(\.amZoom) private var ns
    @LabState private var from: String?
    init(_ r: Route) { route = r; _from = LabState(wrappedValue: AMCardTap.from[r]) }
    func body(content: Content) -> some View {
        Group {
            if #available(iOS 18.0, *), let ns, let from { content.navigationTransition(.zoom(sourceID: from, in: ns)) } else { content }
        }.onAppear { AMCardTap.from[route] = nil }
    }
}

// MARK: A title that's too long glides past

/// Stands still for a while, glides round once, stands still again. It fades out at the edges instead of ending in dots.
struct AMGlide: View {
    let text: String
    @LabState private var full: CGFloat = 0
    @LabState private var room: CGFloat = 0
    @LabState private var since = Date()
    private let gap: CGFloat = 44, pace: CGFloat = 34, rest: Double = 4
    var body: some View {
        Text(text).lineLimit(1).hidden()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { room = $0 }
            .overlay(alignment: .leading) {
                if full > room + 1, room > 0, !UIAccessibility.isReduceMotionEnabled {
                    TimelineView(.animation(minimumInterval: 1.0 / 60)) { tl in
                        let trip = Double((full + gap) / pace), t = tl.date.timeIntervalSince(since).truncatingRemainder(dividingBy: rest + trip)
                        let x = CGFloat(max(0, t - rest)) * pace
                        HStack(spacing: gap) { Text(text).fixedSize(); Text(text).fixedSize() }.offset(x: -x)
                            .frame(width: room, alignment: .leading).clipped()
                            .mask(LinearGradient(stops: [.init(color: x > 0 ? .clear : .black, location: 0), .init(color: .black, location: min(0.2, 14 / room)), .init(color: .black, location: 1 - min(0.3, 22 / room)), .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing))
                    }
                } else { Text(text).lineLimit(1) }
            }
            .background(alignment: .leading) { Text(text).fixedSize().hidden().onGeometryChange(for: CGFloat.self) { $0.size.width } action: { full = $0 } }
            .environment(\.layoutDirection, .leftToRight)
            .onChange(of: text) { _, _ in since = Date() }
            .accessibilityElement().accessibilityLabel(text)
    }
}

// MARK: Swiping a song

/// To the right: play next. To the left: a favourite; once it is one, download it (and once that's here, remove it).
/// The buttons are iOS's own (rows outside a List can have them since iOS 27).
struct AMSwipes: ViewModifier {
    let t: Track, on: Bool
    @ObservedObject var lib = Library.shared
    func body(content: Content) -> some View {
        if #available(iOS 27.0, *), on {
            content
                .swipeActions(edge: .leading) {
                    Button { Player.shared.playNext(t); Haptics.tab(); AMNote.shared.say("Playing Next", "text.line.first.and.arrowtriangle.forward") } label: { Image(systemName: "text.line.first.and.arrowtriangle.forward").accessibilityLabel("Play Next") }
                        .tint(Color(red: 0.41, green: 0.41, blue: 1))
                }
                .swipeActions(edge: .trailing) {
                    if !lib.isLiked(t) {
                        Button { lib.toggleLike(t); AMNote.shared.say("Added to Favourites", "checkmark.circle.fill") } label: { Image(systemName: "plus").foregroundStyle(amTabBlue).accessibilityLabel("Favourite") }
                            .tint(Color(red: 0.11, green: 0.11, blue: 0.12))
                    } else if !lib.isDownloaded(t) {
                        Button { lib.download(t); Haptics.tab() } label: { Image(systemName: "arrow.down").accessibilityLabel("Download") }.tint(amTabBlue)
                    } else {
                        Button { lib.removeDownload(t); Haptics.tab() } label: { Image(systemName: "xmark").accessibilityLabel("Remove Download") }.tint(Color(red: 0.11, green: 0.11, blue: 0.12))
                    }
                }
        } else { content }
    }
}
struct AMSwipeRoom: ViewModifier {
    func body(content: Content) -> some View { if #available(iOS 27.0, *) { content.swipeActionsContainer() } else { content } }
}

// MARK: The short message

/// "Added to Favourites": just above the small player for a second and a half.
@MainActor final class AMNote: ObservableObject {
    static let shared = AMNote()
    @Published private(set) var note: (text: String, icon: String)?
    private(set) var above = CGRect.zero
    private var off: Task<Void, Never>?
    func say(_ text: String, _ icon: String) {
        if let b = AMRise.shared.bar, b.window != nil { above = b.convert(b.bounds, to: nil) } else { above = .zero }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { note = (text, icon) }
        off?.cancel(); off = Task { try? await Task.sleep(nanoseconds: 1_600_000_000); if !Task.isCancelled { withAnimation(.easeOut(duration: 0.22)) { note = nil } } }
    }
}
struct AMNoteView: View {
    @ObservedObject var n = AMNote.shared
    var body: some View {
        GeometryReader { g in
            if let x = n.note {
                let a = n.above == .zero ? CGRect(x: 0, y: g.size.height - 110, width: g.size.width, height: 48) : n.above
                Label(x.text, systemImage: x.icon).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 18).frame(height: 53)
                    .background(Color(white: 0.15).opacity(0.96), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
                    .position(x: a.midX, y: a.minY - 17 - 26)
            }
        }.ignoresSafeArea().allowsHitTesting(false)
    }
}
