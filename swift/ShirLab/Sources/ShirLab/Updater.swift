import SwiftUI

/// Checks shirmusic.web.app for a newer Shir and offers a one-tap install (same as the install page's button).
@MainActor final class Updater: ObservableObject {
    static let shared = Updater()
    @Published var newVersion: String?
    @Published var dismissed: String?
    let manifest = "https://shirmusic.web.app/manifest.plist"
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
        }
    }
    func install() {
        let u = "itms-services://?action=download-manifest&url=" + (manifest.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? manifest)
        guard let url = URL(string: u) else { return }
        UIApplication.shared.open(url) { ok in
            guard ok else { return }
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
    static func newer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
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
