import SwiftUI

/// Checks site.shir.invalid for a newer Shir and offers a one-tap install (same as the install page's button).
@MainActor final class Updater: ObservableObject {
    static let shared = Updater()
    @Published var newVersion: String?
    @Published var dismissed: String?
    let manifest = "https://site.shir.invalid/manifest.plist"
    var mine: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }
    /// Only the web-installed Shir updates this way (the SideStore copy updates through SideStore).
    var applies: Bool { Bundle.main.bundleIdentifier == "com.shirmusic.app" }

    func check() {
        guard applies else { return }
        Task {
            var r = URLRequest(url: URL(string: manifest + "?t=\(Int(Date().timeIntervalSince1970))")!)
            r.cachePolicy = .reloadIgnoringLocalCacheData
            guard let (d, _) = try? await URLSession.shared.data(for: r),
                  let p = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any],
                  let items = p["items"] as? [[String: Any]], let meta = items.first?["metadata"] as? [String: Any],
                  let v = meta["bundle-version"] as? String else { return }
            // The page always holds the latest build, so any different number means an update (works even after renumbering).
            newVersion = v != mine ? v : nil
            await mustUpdate(live: v)
        }
    }

    // MARK: Updates the admin requires (Shir Admin: one phone, or everyone)

    /// The version this phone has to have before Shir can be used. Kept, so having no internet doesn't get around it.
    @Published private(set) var required: String? = {
        let v = UserDefaults.standard.string(forKey: "mustUpdateTo"), m = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        return v.flatMap { Updater.newer($0, than: m) ? $0 : nil }
    }()
    private static let docs = "https://firestore.googleapis.com/v1/projects/shir-project/databases/(default)/documents/"
    /// `minVersion` in a document both the admin and this phone can reach. nil = couldn't ask; "" = nothing required.
    private func minimum(_ path: String, live: String) async -> String? {
        var r = URLRequest(url: URL(string: Self.docs + path + "?mask.fieldPaths=minVersion&mask.fieldPaths=requireNewest")!, timeoutInterval: 12); r.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (d, h) = try? await URLSession.shared.data(for: r) else { return nil }
        let code = (h as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { return "" }
        guard code == 200, let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return nil }
        if ((j["fields"] as? [String: Any])?["requireNewest"] as? [String: Any])?["booleanValue"] as? Bool == true { return live }       // the newest, whichever that is
        return ((j["fields"] as? [String: Any])?["minVersion"] as? [String: Any])?["stringValue"] as? String ?? ""
    }
    private func mustUpdate(live: String) async {
        guard let all = await minimum("shir/rules", live: live), let one = await minimum("commands/update-" + ShirActivity.shared.installId, live: live) else { return }
        let want = Self.newer(one, than: all) ? one : all
        // Only when there is something to install that's new enough: nobody gets locked out with nothing to update to.
        let v = Self.newer(want, than: mine) && !Self.newer(want, than: live) && Self.newer(live, than: mine) ? live : nil
        UserDefaults.standard.set(v, forKey: "mustUpdateTo")
        if required != v { required = v }
        gate()
    }
    private var window: UIWindow?
    /// The update page over everything, players and sheets too. Not while driving: it waits until CarPlay is off.
    func gate() {
        guard let v = required, !Lab.on, !Player.shared.carConnected else { window?.isHidden = true; window = nil; return }
        guard window == nil, UIApplication.shared.applicationState != .background,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState != .background && $0.session.role == .windowApplication }) else { return }
        Player.shared.pause()
        let w = UIWindow(windowScene: scene); w.windowLevel = .alert + 1
        w.rootViewController = UIHostingController(rootView: MustUpdate(version: v)); w.makeKeyAndVisible(); window = w
    }
    func install() {
        let u = "itms-services://?action=download-manifest&url=" + (manifest.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? manifest)
        guard let url = URL(string: u) else { return }
        UIApplication.shared.open(url) { ok in
            guard ok else { return }
            Notices.shared.clearUpdate(installing: true)
            // iOS only replaces the app once it's no longer running: go to the Home Screen, then quit.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                Player.shared.saveSession()
                UIApplication.shared.perform(NSSelectorFromString("suspend"))
                try? await Task.sleep(nanoseconds: 800_000_000)
                exit(0)
            }
        }
    }
    nonisolated static func newer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }
}

/// Shir can't be used until it's updated.
struct MustUpdate: View {
    let version: String
    @State private var started = false
    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "arrow.down.app.fill").font(.system(size: 64)).foregroundStyle(spGreen)
            Text("Update Shir to carry on").font(.system(size: 28, weight: .bold)).multilineTextAlignment(.center)
            Text("This version is too old. Your music, playlists and downloads stay as they are.").multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.horizontal, 34)
            Button { started = true; Updater.shared.install() } label: { Text("Install Shir \(version)").bold().frame(maxWidth: 320).frame(height: 54).background(spGreen, in: Capsule()).foregroundStyle(.black) }.buttonStyle(Press()).padding(.top, 10)
            if started { Text("Tap Install when your iPhone asks, then open Shir again from the Home Screen.").font(.footnote).multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.horizontal, 40) }
            Spacer()
            Button("Already updated? Check again") { Updater.shared.check() }.font(.footnote).foregroundStyle(.secondary).padding(.bottom, 24)
        }
        .foregroundStyle(.white).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(red: 18 / 255, green: 18 / 255, blue: 18 / 255).ignoresSafeArea()).preferredColorScheme(.dark)
    }
}

struct UpdateBanner: View {
    @ObservedObject var u = Updater.shared
    @ObservedObject var th = Theme.shared
    var body: some View {
        if let v = u.newVersion, u.dismissed != v, !Lab.on {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.app.fill").font(.title2).foregroundStyle(th.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Update available").font(.subheadline.weight(.bold))
                    Text("Shir \(v) – tap to install").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { u.dismissed = v } label: { Image(systemName: "xmark").font(.caption.weight(.bold)).padding(6) }.buttonStyle(.plain)
            }
            .padding(12)
            .modifier(Glass(shape: RoundedRectangle(cornerRadius: 18)))
            .contentShape(Rectangle())
            .onTapGesture { u.install() }
            .padding(.horizontal, 14).padding(.top, 6)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}
