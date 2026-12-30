import Combine
import SwiftUI
import UserNotifications

/// Notifications: a new song or album by a singer you follow, and a new version of Shir. Shir's own server (worker shir-push)
/// watches for them and sends them through Apple; this tells it who this phone follows, and opens what's tapped.
@MainActor final class Notices: NSObject, ObservableObject {
    static let shared = Notices()
    private static let server = "https://push.shir.invalid/"
    @Published var songs = UserDefaults.standard.object(forKey: "noticeSongs") as? Bool ?? true { didSet { UserDefaults.standard.set(songs, forKey: "noticeSongs"); changed(ask: songs) } }
    @Published var updates = UserDefaults.standard.object(forKey: "noticeUpdates") as? Bool ?? true { didSet { UserDefaults.standard.set(updates, forKey: "noticeUpdates"); changed(ask: updates) } }
    /// Turned off for Shir in the iPhone's own Settings.
    @Published private(set) var refused = false
    private var token: String?, told = "", telling: Task<Void, Never>?, subs = Set<AnyCancellable>()

    func start() {
        guard !Lab.on else { return }
        UNUserNotificationCenter.current().delegate = self
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification).sink { _ in Task { @MainActor in await Notices.shared.look() } }.store(in: &subs)
        Library.shared.$followed.dropFirst().debounce(for: .seconds(4), scheduler: DispatchQueue.main).sink { _ in Notices.shared.tell() }.store(in: &subs)
        Account.shared.$uid.dropFirst().removeDuplicates().sink { id in
            Task { @MainActor in if id == nil { Notices.shared.off() } else { try? await Task.sleep(nanoseconds: 8_000_000_000); await Notices.shared.look() } }
        }.store(in: &subs)
        clearUpdate()
        Task { try? await Task.sleep(nanoseconds: 6_000_000_000); await look() }
    }

    private var ready: Bool { Account.shared.signedIn && Account.shared.emailVerified && Prefs.shared.onboarded && Updater.shared.required == nil && Updater.shared.applies }
    /// iOS asks once, when Shir is on screen and set up.
    private func look() async {
        clearUpdate()
        guard ready, songs || updates else { return }
        let c = UNUserNotificationCenter.current(), s = await c.notificationSettings().authorizationStatus
        refused = s == .denied
        if s == .notDetermined {
            guard UIApplication.shared.applicationState == .active, !Player.shared.carConnected else { return }
            guard (try? await c.requestAuthorization(options: [.alert, .sound])) == true else { refused = true; return }
        } else if s == .denied { return }
        UIApplication.shared.registerForRemoteNotifications()      // the address comes back in got(_:)
    }
    /// The "Shir has an update" notification goes once this phone has that version, or once installing it has started.
    func clearUpdate(installing: Bool = false) {
        let mine = Updater.shared.mine, c = UNUserNotificationCenter.current()
        c.getDeliveredNotifications { all in
            let old = all.filter { n in (n.request.content.userInfo["update"] as? String).map { installing || !Updater.newer($0, than: mine) } ?? false }.map(\.request.identifier)
            if !old.isEmpty { c.removeDeliveredNotifications(withIdentifiers: old) }
        }
    }
    private func changed(ask: Bool) { Task { if ask { await look() }; tell() } }

    func got(_ d: Data) { token = d.map { String(format: "%02x", $0) }.joined(); tell() }

    /// Tells the server what this phone wants to hear about, when that's changed (and once a day, so it knows the phone is still there).
    private func tell() {
        guard ready, let token else { return }
        telling?.cancel()
        telling = Task {
            let k = Kosher.shared
            let follow = Library.shared.followed.filter { $0.id.hasPrefix("UC") && k.ok($0) }.prefix(300).map { ["id": $0.id, "name": $0.name] }
            let now = [Account.shared.uid ?? "", token, Updater.shared.mine, "\(songs)\(updates)", "\(Int(Date().timeIntervalSince1970) / 86400)"].joined(separator: "|") + follow.map { $0["id"]! }.joined()
            guard now != told, let t = try? await Account.shared.token(), !Task.isCancelled else { return }
            #if DEBUG
            let dev = true
            #else
            let dev = false
            #endif
            let ok = await Self.post("register", ["token": token, "version": Updater.shared.mine, "songs": songs, "updates": updates, "dev": dev, "follow": follow], t)
            if ok { told = now }
            Backend.shared.addLog("notifications: \(ok ? "on, \(follow.count) singers" : "server didn't answer")")
        }
    }
    /// Signed out: nothing more for the one who was here.
    private func off() {
        telling?.cancel(); told = ""
        if let token { Task { _ = await Self.post("off", ["token": token], nil) } }
    }
    private static func post(_ path: String, _ body: [String: Any], _ auth: String?) async -> Bool {
        var r = URLRequest(url: URL(string: server + path)!, timeoutInterval: 20); r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let auth { r.setValue("Bearer " + auth, forHTTPHeaderField: "Authorization") }
        r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (_, h) = try? await URLSession.shared.data(for: r) else { return false }
        return (h as? HTTPURLResponse)?.statusCode == 200
    }

    fileprivate func open(album: String?, title: String, update: Bool) {
        if update { Updater.shared.check(); Updater.shared.install(); return }
        guard let album, album.hasPrefix("MPRE"), Account.shared.signedIn else { return }
        NotificationCenter.default.post(name: .init("shirClosePlayer"), object: nil)
        if case let .album(id)? = Nav.shared.paths[Nav.shared.tab]?.last, id == album { return }
        Nav.shared.open(.album(album))
    }
}

extension Notices: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions {
        // With Shir open, an update shows as Shir's own banner.
        if n.request.content.userInfo["update"] != nil { await MainActor.run { Updater.shared.check() }; return [] }
        return [.banner, .list, .sound]
    }
    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        let i = r.notification.request.content.userInfo, album = i["album"] as? String, title = i["title"] as? String ?? "", update = i["update"] != nil
        await MainActor.run { Notices.shared.open(album: album, title: title, update: update) }
    }
}

struct NoticeSettings: View {
    @ObservedObject var n = Notices.shared
    var body: some View {
        Section(header: Text("Notifications"), footer: Text(n.refused ? "Notifications are turned off for Shir on this iPhone." : "New songs and albums by the singers you follow, usually within a few hours of coming out.")) {
            Toggle("New songs from singers you follow", isOn: $n.songs)
            Toggle("Shir updates", isOn: $n.updates)
            if n.refused { Button("Turn on in iPhone Settings") { if let u = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(u) } } }
        }
    }
}
