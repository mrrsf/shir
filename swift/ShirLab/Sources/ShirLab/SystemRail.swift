import SwiftUI
import UIKit

/// The iPhone Duo's own bar down the side: the very same system tab bar Spotify uses there, so the glass, the lens that
/// bends the icons and names, the rainbow edges and every movement are the system's, not a copy. Only the bar is used:
/// its pages are empty and let touches through to Shir's own pages underneath.
@available(iOS 26.1, *)
struct SystemRail: UIViewControllerRepresentable {
    @Binding var tab: AppTab
    func makeUIViewController(context: Context) -> RailHolder { RailHolder() }
    func updateUIViewController(_ c: RailHolder, context: Context) {
        c.pick = { t in tab = t }
        c.show(tab)
    }
    static func dismantleUIViewController(_ c: RailHolder, coordinator: ()) { RailState.shared.held = false }
}

@available(iOS 26.1, *)
final class RailHolder: UIViewController, UITabBarControllerDelegate, UIGestureRecognizerDelegate {
    /// Lets every touch that isn't on the bar through.
    private final class Through: UIView {
        weak var bar: RailHolder?
        // Asks the bar only. (Not super.hitTest here: that asks point(inside:) of this very view, which would go round for ever.)
        private func found(_ p: CGPoint, _ e: UIEvent?) -> UIView? {
            guard let bar, let b = bar.bars.view, !isHidden, let hit = b.hitTest(convert(p, to: b), with: e), bar.isBar(hit) else { return nil }
            return hit
        }
        override func hitTest(_ p: CGPoint, with e: UIEvent?) -> UIView? { found(p, e) }
        override func point(inside p: CGPoint, with e: UIEvent?) -> Bool { found(p, e) != nil }
    }
    fileprivate let bars = UITabBarController()
    var pick: (AppTab) -> Void = { _ in }
    private var shown = AppTab.home, told = "", settings: UITab?

    override func loadView() { let v = Through(); v.bar = self; v.backgroundColor = .clear; view = v }
    override func viewDidLoad() {
        super.viewDidLoad()
        func blank(_: UITab) -> UIViewController { let v = UIViewController(); v.view.backgroundColor = .clear; v.view.isOpaque = false; return v }
        func item(_ t: AppTab, _ name: String) -> UITab {
            let i = UITab(title: name, image: SpGlyph.image(t, filled: false), identifier: String(t.rawValue), viewControllerProvider: blank)
            i.selectedImage = SpGlyph.image(t, filled: true); return i
        }
        let size = UIImage.SymbolConfiguration(pointSize: 19, weight: .regular)
        func gear(_ n: String) -> UIImage? { UIImage(systemName: n, withConfiguration: size)?.withTintColor(.white, renderingMode: .alwaysOriginal) }
        let s = UITab(title: "Settings", image: gear("gearshape"), identifier: String(AppTab.settings.rawValue), viewControllerProvider: blank)
        s.selectedImage = gear("gearshape.fill"); settings = s
        bars.overrideUserInterfaceStyle = .dark
        addChild(bars); bars.view.frame = view.bounds; bars.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        bars.view.backgroundColor = .clear; bars.view.isOpaque = false; bars.view.tintColor = .white
        view.addSubview(bars.view); bars.didMove(toParent: self)
        bars.tabBar.tintColor = .white; bars.tabBar.unselectedItemTintColor = .white
        bars.tabs = [item(.home, "Home"), item(.search, "Search"), item(.library, "Library"), s]
        bars.tabBarMinimizeBehavior = .never
        // In a round button of its own, where Spotify has its plus.
        if #available(iOS 27.0, *) { bars.prominentTabIdentifier = s.identifier }
        bars.delegate = self
        // Only watches how long the bar is held, so the small player can move aside; the bar still gets every touch.
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
        hold.minimumPressDuration = 0.14; hold.allowableMovement = 1000; hold.cancelsTouchesInView = false; hold.delegate = self
        view.addGestureRecognizer(hold)
        show(shown, force: true)
    }
    func show(_ t: AppTab, force: Bool = false) {
        guard isViewLoaded, force || t != shown else { return }
        shown = t
        if let x = t == .settings ? settings : bars.tabs.first(where: { $0.identifier == String(t.rawValue) }), bars.selectedTab !== x { bars.selectedTab = x }
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let b = bars.tabBar.convert(bars.tabBar.bounds, to: view)
        let line = "rail: bar \(Int(b.minX)),\(Int(b.minY)) \(Int(b.width))x\(Int(b.height)) in \(Int(view.bounds.width))x\(Int(view.bounds.height)), edge \(VerticalEdge.of(traitCollection).map { $0 ? "left" : "right" } ?? "none")"
        if line != told { told = line; Backend.shared.addLog(line) }
        if ProcessInfo.processInfo.arguments.contains("-railProbe") { probe() } else { upright() }
    }
    private var probed = false
    private func put<T: UITraitDefinition>(_ t: T.Type, _ n: Int?, on c: UIViewController) -> String {
        guard let n else { if c.traitOverrides.contains(t) { c.traitOverrides.remove(t) }; return "removed" }
        if let v = n as? T.Value { c.traitOverrides[t] = v; return "int" }
        if let v = (n != 0) as? T.Value { c.traitOverrides[t] = v; return "bool" }
        func raw<R: RawRepresentable>(_: R.Type) -> T.Value? {
            if let x = n as? R.RawValue { return R(rawValue: x) as? T.Value }
            if let x = UInt(n) as? R.RawValue { return R(rawValue: x) as? T.Value }
            return nil
        }
        if let R = T.Value.self as? any RawRepresentable.Type, let v = raw(R) { c.traitOverrides[t] = v; return "raw" }
        return "can't"
    }
    private func tell<T: UITraitDefinition>(_ t: T.Type, _ c: UITraitCollection) { print("PROBE trait", T.name, T.identifier, "type", T.Value.self, "now", c[t], "default", T.defaultValue) }
    private func probe() {
        guard #available(iOS 27.1, *), view.window != nil, !probed else { return }; probed = true
        let all = UITraitCollection.systemTraitsAffectingVerticalBarEdge
        for t in all { tell(t, traitCollection) }
        func kind(_ t: UITrait) -> String { let n = "\(t)"; return n.contains("Suppressed") ? "sup" : n.contains("Allowed") ? (n.contains("System") ? "sysAllowed" : "allowed") : n.contains("HorizontalEdge") ? "edge" : "" }
        func say(_ n: String) async {
            bars.view.setNeedsLayout(); bars.view.layoutIfNeeded(); try? await Task.sleep(nanoseconds: 1_200_000_000)
            print("PROBE", n, "| holder edge", traitCollection.verticalBarEdge.rawValue, "| bars edge", bars.traitCollection.verticalBarEdge.rawValue, "| bar", bars.tabBar.convert(bars.tabBar.bounds, to: view)); print("PSHOT \(n.replacingOccurrences(of: " ", with: ""))"); fflush(stdout)
            try? await Task.sleep(nanoseconds: 2_500_000_000)
        }
        Task { @MainActor in
            await say("start")
            // Pretend it's the inner screen upright: the system allows no bar and names no side.
            for off in [0, -1] {
                for t in all where ["sysAllowed", "edge"].contains(kind(t)) { print("PROBE off", kind(t), off, put(t, off, on: self)) }
                await say("off \(off)")
                for on in [1, 2] {
                    for (n, ks) in [("allowed", ["allowed", "edge"]), ("sys", ["sysAllowed", "edge"]), ("both", ["allowed", "sysAllowed", "edge"])] {
                        for t in all where ks.contains(kind(t)) { print("PROBE set", kind(t), put(t, kind(t) == "edge" ? 2 : on, on: bars)) }
                        await say("off \(off) on \(on) \(n)")
                        for t in all where !kind(t).isEmpty { _ = put(t, nil, on: bars) }
                    }
                }
            }
            for t in all where !kind(t).isEmpty { _ = put(t, nil, on: self) }
            await say("back"); print("PROBE END"); fflush(stdout)
        }
    }
    /// The inner screen upright: iOS keeps no side for bars there, so its bar would lie along the bottom. Tries the few size
    /// classes that may stand it up at the side; if none does, UprightRail.works goes false and the hand-made pill comes back.
    private var trying: Task<Void, Never>?, sizeTried = CGSize.zero
    private func upright() {
        guard #available(iOS 27.1, *), let w = view.window else { return }
        if VerticalEdge.of(traitCollection) != nil {        // iOS does it by itself here
            trying?.cancel(); trying = nil; sizeTried = .zero; sizes(nil, nil); bars.view.alpha = 1; return
        }
        guard UprightRail.fits(w.bounds.size), sizeTried != w.bounds.size else { return }
        sizeTried = w.bounds.size; bars.view.alpha = 0; trying?.cancel()
        trying = Task { @MainActor [weak self] in
            let ways: [(String, UIUserInterfaceSizeClass?, UIUserInterfaceSizeClass?)] = [("compact/compact", .compact, .compact), ("compact/regular", .compact, .regular), ("regular/compact", .regular, .compact), ("regular/regular", .regular, .regular)]
            for (n, h, v) in ways {
                guard let self else { return }
                self.sizes(h, v); self.bars.view.setNeedsLayout(); self.bars.view.layoutIfNeeded()
                try? await Task.sleep(nanoseconds: 120_000_000)
                if Task.isCancelled { return }
                let b = self.bars.tabBar.bounds.size
                Backend.shared.addLog("rail: upright, \(n): \(Int(b.width))x\(Int(b.height)), edge \(VerticalEdge.of(self.bars.traitCollection) == nil ? "none" : "yes")")
                if b.height > b.width { self.bars.view.alpha = 1; return }
            }
            guard let self, !Task.isCancelled else { return }
            Backend.shared.addLog("rail: iOS has no side bar upright, using Shir's own"); self.sizes(nil, nil); UprightRail.works = false
        }
    }
    @available(iOS 26.1, *)
    private func sizes(_ h: UIUserInterfaceSizeClass?, _ v: UIUserInterfaceSizeClass?) {
        if let h { bars.traitOverrides.horizontalSizeClass = h } else if bars.traitOverrides.contains(UITraitHorizontalSizeClass.self) { bars.traitOverrides.remove(UITraitHorizontalSizeClass.self) }
        if let v { bars.traitOverrides.verticalSizeClass = v } else if bars.traitOverrides.contains(UITraitVerticalSizeClass.self) { bars.traitOverrides.remove(UITraitVerticalSizeClass.self) }
    }
    fileprivate func isBar(_ hit: UIView) -> Bool {
        if hit === bars.view { return false }
        for c in bars.viewControllers ?? [] where c.isViewLoaded { if hit.isDescendant(of: c.view) || c.view.isDescendant(of: hit) { return false } }
        return hit.bounds.width * hit.bounds.height < view.bounds.width * view.bounds.height * 0.5   // not something that covers the window
    }

    private func tab(_ t: UITab) -> AppTab { t === settings ? .settings : AppTab(rawValue: Int(t.identifier) ?? 0) ?? .home }
    func tabBarController(_ c: UITabBarController, shouldSelectTab t: UITab) -> Bool {
        Haptics.tab()
        if tab(t) == shown { Nav.shared.again(shown.rawValue) }      // the page you're on: back to its start
        return true
    }
    func tabBarController(_ c: UITabBarController, didSelectTab t: UITab, previousTab: UITab?) {
        let x = tab(t); guard x != shown else { return }
        shown = x; pick(x)
    }
    @objc private func held(_ g: UILongPressGestureRecognizer) {
        switch g.state { case .began: RailState.shared.held = true; case .ended, .cancelled, .failed: RailState.shared.held = false; default: break }
    }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith o: UIGestureRecognizer) -> Bool { true }
}

/// The Duo's inner screen held upright, where iOS offers no side for bars by itself.
@MainActor enum UprightRail {
    static var works = true
    /// Only a Duo is a phone this wide while taller than wide.
    static func fits(_ s: CGSize) -> Bool { UIDevice.current.userInterfaceIdiom == .phone && s.width >= 600 && s.height > s.width }
}

/// Which side the system keeps for bars (the outer one, where the clock is on the right half). nil = no such bar here.
@MainActor enum VerticalEdge {
    /// true = left
    static func of(_ t: UITraitCollection) -> Bool? {
        guard #available(iOS 27.1, *) else { return nil }
        let rtl = UIApplication.shared.userInterfaceLayoutDirection == .rightToLeft
        switch t.verticalBarEdge { case .leading: return !rtl; case .trailing: return rtl; default: return nil }
    }
}

/// Spotify's tab icons, outlined and filled, drawn from the recording at the size it shows them.
@MainActor enum SpGlyph {
    static func image(_ t: AppTab, filled: Bool) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { r in
            let c = r.cgContext; UIColor.white.set(); c.setLineWidth(2); c.setLineJoin(.round); c.setLineCap(.round)
            switch t {
            case .home:
                let p = CGMutablePath(), i: CGFloat = filled ? 0.8 : 1
                p.move(to: CGPoint(x: 12, y: 1.4 + i)); p.addLine(to: CGPoint(x: 22 - i, y: 7.4)); p.addLine(to: CGPoint(x: 22 - i, y: 22.4 - i))
                p.addLine(to: CGPoint(x: 15, y: 22.4 - i)); p.addLine(to: CGPoint(x: 15, y: 15.4)); p.addLine(to: CGPoint(x: 9, y: 15.4)); p.addLine(to: CGPoint(x: 9, y: 22.4 - i))
                p.addLine(to: CGPoint(x: 2 + i, y: 22.4 - i)); p.addLine(to: CGPoint(x: 2 + i, y: 7.4)); p.closeSubpath()
                if filled { c.setLineWidth(1.6); c.addPath(p); c.fillPath() }
                c.addPath(p); c.strokePath()
            case .search:
                c.strokeEllipse(in: CGRect(x: 2.6, y: 2.6, width: 16.6, height: 16.6))
                c.setLineCap(.butt); c.move(to: CGPoint(x: 16.8, y: 16.8)); c.addLine(to: CGPoint(x: 22.2, y: 22.2)); c.strokePath()
                if filled { c.fillEllipse(in: CGRect(x: 6.3, y: 6.3, width: 9.2, height: 9.2)) }
            default:
                c.setLineCap(.butt)
                for x in [CGFloat(3.4), 9.4] { c.move(to: CGPoint(x: x, y: 2.2)); c.addLine(to: CGPoint(x: x, y: 21.8)) }
                c.strokePath()
                let p = CGMutablePath(); p.move(to: CGPoint(x: 15, y: 3.2)); p.addLine(to: CGPoint(x: 21.2, y: 6.8)); p.addLine(to: CGPoint(x: 21.2, y: 20.8)); p.addLine(to: CGPoint(x: 15, y: 20.8)); p.closeSubpath()
                if filled { c.addPath(p); c.fillPath() }
                c.addPath(p); c.strokePath()
            }
        }.withRenderingMode(.alwaysOriginal)
    }
}

