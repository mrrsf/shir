import Foundation
import UIKit

/// Listening activity.
///
/// When the admin turns it on from the Shir admin page, each copy of Shir reports what it is playing to Firestore
/// and accepts playback commands (pause / play / skip / play a track). It is OFF by default, and the app asks the
/// server whether it is on when it launches and whenever it comes back to the foreground — so when it is off the
/// app does nothing here and there is no battery cost at all.
///
/// Low battery by design:
///  - The on/off switch is just a field in the same `shir/rules` document the app already downloads, so learning it
///    is free (no extra polling).
///  - A playing song is reported only when it changes or is paused/resumed/seeked — not every second. The admin page
///    works out the live position itself from the last report, so a song playing straight through needs no writes.
///  - Commands are polled only while the app is open or actually playing, every `pollSec` seconds.
@MainActor
final class ShirActivity: ObservableObject {
    static let shared = ShirActivity()

    private let project = "shir-project"
    // Public Firebase web key (not a secret; the database rules decide what is allowed).
    private let apiKey = "shir-web-key"
    private var base: String { "https://firestore.googleapis.com/v1/projects/\(project)/databases/(default)/documents" }
    private var rulesURL: URL { URL(string: base + "/shir/rules")! }
    private var activityURL: URL { URL(string: "\(base)/activity/\(installId)")! }
    private var commandURL: URL { URL(string: "\(base)/commands/\(installId)")! }

    /// A stable random id for this install — never a name or anything personal. The admin can label it on their side.
    let installId: String
    /// Device model + iOS version, so the admin can tell the phones apart.
    let model: String

    /// Drives the line shown in Settings. Off by default.
    @Published private(set) var enabled = false

    private var pollSec = 10
    private var lastNonce = UserDefaults.standard.double(forKey: "shirCmdNonce")
    private var polling = false
    private var lastReportAt = Date.distantPast
    private var recent: [[String: Any]] = []   // last plays: {id,title,artist,at}

    private init() {
        // Kept in the Keychain, which survives deleting and reinstalling the app, so one phone stays one entry on
        // the admin page. An id from before (in UserDefaults) is moved over so existing phones keep theirs.
        if let v = Keychain.get("shirInstallId") {
            installId = v
        } else {
            let v = UserDefaults.standard.string(forKey: "shirInstallId") ?? UUID().uuidString
            Keychain.set(v, "shirInstallId")
            installId = v
        }
        UserDefaults.standard.set(installId, forKey: "shirInstallId")   // PlayLog reads it from here
        var info = utsname(); uname(&info)
        let machine = Mirror(reflecting: info.machine).children.reduce(into: "") { acc, el in
            if let c = el.value as? Int8, c != 0 { acc.append(Character(UnicodeScalar(UInt8(c)))) }
        }
        model = "\(machine) · iOS \(UIDevice.current.systemVersion)"
    }

    func start() {
        Task { await refreshFlag() }
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { Task { await self?.refreshFlag() } }
        }
    }

    // MARK: Is it on? (asked on launch and on foreground)

    func refreshFlag() async {
        #if targetEnvironment(simulator)
        return   // the automatic tests on GitHub run in simulators: they must never show up as phones
        #endif
        guard let data = try? await get(rulesURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let fields = obj["fields"] as? [String: Any] else { return }
        let on = (fields["activity"] as? [String: Any])?["booleanValue"] as? Bool ?? false
        if let s = (fields["activityPollSec"] as? [String: Any])?["integerValue"] as? String, let n = Int(s), n >= 3 { pollSec = n }
        let was = enabled
        enabled = on
        if on {
            report(force: true)
            if !polling { startPolling() }
        } else if was {
            // Turned off: clear the "now playing" so the admin page doesn't keep showing an old song, then stop.
            Task { await clearNow() }
        }
    }

    // MARK: Reporting (called by the player on events)

    func onTrackChanged(_ t: Track?) {
        ShirWidgetStore.save()
        guard enabled else { return }
        if let t {
            recent.insert(["id": t.id, "title": t.title, "artist": t.artistLine, "at": Int64(Date().timeIntervalSince1970 * 1000)], at: 0)
            if recent.count > 50 { recent.removeLast(recent.count - 50) }
        }
        report(force: true, includeRecent: true)
    }

    func onPlayback() { ShirWidgetStore.save(); if Player.shared.away == nil { report(force: false) }; Connect.shared.playbackChanged(); Jam.shared.changed(); WatchLink.shared.changed() }

    private func report(force: Bool, includeRecent: Bool = false) {
        guard enabled else { return }
        if !force && Date().timeIntervalSince(lastReportAt) < 2 { return }   // coalesce bursts (e.g. scrubbing)
        lastReportAt = Date()
        let p = Player.shared
        let lengthMs = Int64((p.duration > 0 ? p.duration : Double(p.current?.duration ?? 0)) * 1000)
        var fields: [String: Any] = [
            "nowId": sv(p.current?.id ?? ""),
            "title": sv(p.current?.title ?? ""),
            "artist": sv(p.current?.artistLine ?? ""),
            "art": sv(p.current?.art ?? ""),
            "lengthMs": iv(lengthMs),
            "positionMs": iv(Int64(p.time * 1000)),
            "isPlaying": ["booleanValue": p.isPlaying],
            "updatedAt": iv(Int64(Date().timeIntervalSince1970 * 1000)),
            "appVersion": sv(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""),
            "model": sv(model),
            "user": sv(String((Account.shared.name ?? "").prefix(100))), "email": sv(String((Account.shared.email ?? "").prefix(200))),
        ]
        var mask = ["nowId", "title", "artist", "art", "lengthMs", "positionMs", "isPlaying", "updatedAt", "appVersion", "model", "user", "email"]
        if includeRecent {
            fields["recent"] = ["arrayValue": ["values": recent.map { r in
                ["mapValue": ["fields": [
                    "id": sv(r["id"] as? String ?? ""),
                    "title": sv(r["title"] as? String ?? ""),
                    "artist": sv(r["artist"] as? String ?? ""),
                    "at": iv(r["at"] as? Int64 ?? 0),
                ]]]
            }]]
            mask.append("recent")
        }
        Task { await patch(activityURL, fields: fields, mask: mask) }
    }

    /// Tells the admin page what happened to their last "play this" (played, or blocked by the kosher check).
    func result(_ text: String) {
        guard enabled else { return }
        Task { await patch(activityURL, fields: ["cmdResult": sv(String(text.prefix(300))), "cmdResultAt": iv(Int64(Date().timeIntervalSince1970 * 1000))],
                           mask: ["cmdResult", "cmdResultAt"]) }
    }

    private func clearNow() async {
        await patch(activityURL, fields: [
            "isPlaying": ["booleanValue": false],
            "nowId": sv(""),
            "updatedAt": iv(Int64(Date().timeIntervalSince1970 * 1000)),
        ], mask: ["isPlaying", "nowId", "updatedAt"])
    }

    // MARK: Commands (polled only while open or playing)

    private func startPolling() {
        polling = true
        Task { @MainActor in
            while enabled {
                let active = UIApplication.shared.applicationState != .background
                if active || Player.shared.isPlaying { await pollCommand() }
                try? await Task.sleep(nanoseconds: UInt64(max(3, pollSec)) * 1_000_000_000)
            }
            polling = false
        }
    }

    private func pollCommand() async {
        guard let data = try? await get(commandURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let fields = obj["fields"] as? [String: Any],
              let ns = (fields["nonce"] as? [String: Any])?["integerValue"] as? String,
              let nonce = Double(ns), nonce > lastNonce else { return }
        lastNonce = nonce
        UserDefaults.standard.set(nonce, forKey: "shirCmdNonce")
        let str: (String) -> String = { (fields[$0] as? [String: Any])?["stringValue"] as? String ?? "" }
        let posStr = (fields["posSec"] as? [String: Any])?["integerValue"] as? String
        Player.shared.remote(action: str("action"), trackId: str("trackId"), query: str("query"), title: str("title"),
                             artist: str("artist"), posSec: posStr.flatMap { Double($0) })
        report(force: true)   // reflect the change on the admin page right away
    }

    // MARK: Firestore REST helpers

    private func sv(_ s: String) -> [String: Any] { ["stringValue": s] }
    private func iv(_ n: Int64) -> [String: Any] { ["integerValue": String(n)] }

    private func get(_ url: URL) async throws -> Data? {
        let (d, r) = try await URLSession.shared.data(from: url)
        return (200 ..< 300).contains((r as? HTTPURLResponse)?.statusCode ?? 0) ? d : nil
    }

    private func patch(_ url: URL, fields: [String: Any], mask: [String]) async {
        var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "key", value: apiKey)] + mask.map { URLQueryItem(name: "updateMask.fieldPaths", value: $0) }
        guard let u = comps.url else { return }
        var req = URLRequest(url: u)
        req.httpMethod = "PATCH"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["fields": fields])
        _ = try? await URLSession.shared.data(for: req)
    }
}
