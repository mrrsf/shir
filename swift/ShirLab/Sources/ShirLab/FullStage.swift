import SwiftUI

/// Full-screen video and lyrics. They live in a window of their own above the app: turning the phone or unfolding the
/// Duo rebuilds the player underneath, and anything the player itself had opened would close with it. The screen stays
/// on while one is open.
@MainActor final class FullStage: ObservableObject {
    enum Kind { case video, lyrics }
    static let shared = FullStage()
    @Published private(set) var kind: Kind?
    private var window: UIWindow?

    func open(_ k: Kind) {
        guard window == nil, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        let host = UIHostingController(rootView: AnyView(Group { if k == .video { VideoFull() } else { LyricsFull() } }.tint(.white)))
        host.view.backgroundColor = .clear
        let w = UIWindow(windowScene: scene)
        w.windowLevel = .normal + 1
        w.overrideUserInterfaceStyle = .dark
        w.rootViewController = host
        w.alpha = 0; w.isHidden = false
        window = w; kind = k
        UIApplication.shared.isIdleTimerDisabled = true
        UIView.animate(withDuration: 0.25) { w.alpha = 1 }
    }
    func close() {
        guard let w = window else { return }
        window = nil; kind = nil
        UIApplication.shared.isIdleTimerDisabled = false
        UIView.animate(withDuration: 0.25, animations: { w.alpha = 0 }) { _ in w.isHidden = true; w.rootViewController = nil }
    }
}
