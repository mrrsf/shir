import Foundation

/// Every song you listen to (once it has played 30 seconds, like Spotify counts a play), saved to your own account:
/// users/{uid}/plays in Firestore, which only you can read. It's what a year-end "Shir Rewind" is made from.
/// Plays made offline or before signing in wait on the phone and are sent later.
@MainActor final class PlayLog {
    static let shared = PlayLog()
    private var counted: String?             // the play already logged (song id + start time)
    private var playKey = ""
    private var pending: [[String: Any]] = (UserDefaults.standard.array(forKey: "playLogPending") as? [[String: Any]]) ?? []
    private var sending = false
    private var last: (t: Track, time: Double)?   // the song playing and how far it got, to notice skips

    func reload() { pending = (UserDefaults.standard.array(forKey: "playLogPending") as? [[String: Any]]) ?? []; last = nil; playKey = ""; counted = nil }
    func onlyMine(_ email: String) { pending.removeAll { ($0["email"] as? String ?? "") != email }; save() }
    /// A new play has started (a new song, or the same one again with repeat).
    func newPlay(_ t: Track) {
        // The one before was turned off after a few seconds, before it counted: a skip (it helps the mixes leave it out).
        if let l = last, counted != playKey, playKey.hasPrefix(l.t.id + "@"), l.time >= 3 { PlayHistory.shared.add(l.t, skip: true) }
        last = nil
        playKey = t.id + "@" + String(Int(Date().timeIntervalSince1970))
    }

    /// Called as the song plays.
    func tick(_ t: Track, time: Double, length: Double, video: Bool) {
        guard !playKey.isEmpty, playKey.hasPrefix(t.id + "@"), counted != playKey else { return }
        last = (t, time)
        let need = length > 0 ? min(30, length * 0.5) : 30
        guard time >= need else { return }
        counted = playKey
        PlayHistory.shared.add(t, skip: false)
        Suggestions.shared.played(t)
        let iso = ISO8601DateFormatter().string(from: Date())
        let e: [String: Any] = [
            "songId": t.id, "title": t.title, "artists": t.artists.map(\.name), "artistIds": t.artists.map(\.id),
            "album": t.album?.name ?? "", "albumId": t.album?.id ?? "", "art": t.art,
            "length": Int(length.rounded()), "video": video, "at": iso,
            "user": Account.shared.name ?? "", "email": Account.shared.email ?? "",
            "device": UserDefaults.standard.string(forKey: "shirInstallId") ?? "",   // so the admin page can name each phone after its owner
        ]
        pending.append(e)
        if pending.count > 2000 { pending.removeFirst(pending.count - 2000) }
        save()
        Task { await send() }
    }

    private func save() { UserDefaults.standard.set(pending, forKey: "playLogPending") }

    private func send() async {
        guard !sending, !pending.isEmpty, let uid = Account.shared.uid, let token = try? await Account.shared.token() else { return }
        sending = true; defer { sending = false }
        let url = URL(string: "https://firestore.googleapis.com/v1/projects/shir-project/databases/(default)/documents/users/\(uid)/plays")!
        while let e = pending.first {
            var fields: [String: Any] = [:]
            for (k, v) in e {
                if k == "at", let s = v as? String { fields[k] = ["timestampValue": s] }
                else if k == "video" { fields[k] = ["booleanValue": (v as? Bool) ?? false] }
                else if k == "length" { fields[k] = ["integerValue": String((v as? Int) ?? 0)] }
                else if let a = v as? [String] { fields[k] = ["arrayValue": ["values": a.map { ["stringValue": $0] }]] }
                else if let s = v as? String { fields[k] = ["stringValue": s] }
            }
            var r = URLRequest(url: url); r.httpMethod = "POST"
            r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try? JSONSerialization.data(withJSONObject: ["fields": fields])
            guard let (_, resp) = try? await URLSession.shared.data(for: r), let code = (resp as? HTTPURLResponse)?.statusCode else { return }
            if code >= 300 {
                Backend.shared.addLog("play log: HTTP \(code)")
                if code >= 500 || code == 401 || code == 429 { return }   // try again later
            }
            pending.removeFirst(); save()
        }
    }
}
