import Foundation

/// Everything on this phone that belongs to one person: library, what was played, mixes, searches. When someone signs out it's
/// put away under their account, and comes back only when they sign in here again. Nobody ever gets someone else's.
/// (Until 10.83 it stayed, and the next account that signed in took it over.)
@MainActor enum Accounts {
    private static let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0], support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    private static let files: [URL] = [support.appendingPathComponent("library.json")] + ["playedLists.json", "playHistory.json", "spotifyPlays.json", "playlistHistory.json", "mixes.json", "made.json", "spotifyImport.json"].map { docs.appendingPathComponent($0) }
    private static let keys = ["recentSearchItems", "recentSearches", "lastSession", "mixFrom", "playLogPending"]
    private static func folder(_ who: String) -> URL { support.appendingPathComponent("Accounts", isDirectory: true).appendingPathComponent(who, isDirectory: true) }

    /// Puts this person's things away and leaves the phone empty.
    static func putAway(_ who: String) {
        stop(); Suggestions.shared.forget()
        let f = FileManager.default, to = folder(who), d = UserDefaults.standard
        try? f.removeItem(at: to); try? f.createDirectory(at: to, withIntermediateDirectories: true)
        for x in files where f.fileExists(atPath: x.path) { try? f.moveItem(at: x, to: to.appendingPathComponent(x.lastPathComponent)) }
        for x in files where f.fileExists(atPath: x.path) { try? f.removeItem(at: x) }
        let kept = d.dictionaryWithValues(forKeys: keys).filter { !($0.value is NSNull) }
        if let p = try? PropertyListSerialization.data(fromPropertyList: kept, format: .binary, options: 0) { try? p.write(to: to.appendingPathComponent("settings.plist")) }
        keys.forEach { d.removeObject(forKey: $0) }
        reload()
    }
    /// Brings back what this person had on this phone, if anything.
    static func bringBack(_ who: String) {
        // Music from before anyone signed in is put aside, not thrown away.
        if !Library.shared.liked.isEmpty || !Library.shared.playlists.isEmpty { putAway("before-" + String(Int(Date().timeIntervalSince1970))) }
        stop()
        let f = FileManager.default, from = folder(who), d = UserDefaults.standard
        var history = false
        for x in files {
            let s = from.appendingPathComponent(x.lastPathComponent); try? f.removeItem(at: x)
            if f.fileExists(atPath: s.path), (try? f.copyItem(at: s, to: x)) != nil, x.lastPathComponent == "playHistory.json" { history = true }
        }
        if let p = try? Data(contentsOf: from.appendingPathComponent("settings.plist")), let v = try? PropertyListSerialization.propertyList(from: p, format: nil) as? [String: Any] { for (k, x) in v where keys.contains(k) { d.set(x, forKey: k) } }
        if !history { d.removeObject(forKey: "playHistoryFrom-" + who) }        // read it back from the account
        reload()
    }
    private static func stop() { PlayHistory.shared.stopSaving(); PlaylistHistory.shared.stopSaving() }
    private static func reload() {
        Library.shared.reload(); PlayHistory.shared.reload(); PlaylistHistory.shared.reload(); Mixes.shared.reload(); Made.shared.reload(); RecentSearches.shared.reload(); SpotifyImport.shared.reload(); PlayLog.shared.reload()
    }
    /// Once, for phones where it went wrong before.
    static func tidyUp() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: "accountsApart") else { return }
        d.set(true, forKey: "accountsApart")
        guard let uid = Account.shared.uid else {
            // Signed out with someone's music still here: whose isn't known, so nobody gets it.
            if !Library.shared.liked.isEmpty || !Library.shared.playlists.isEmpty || !Library.shared.recent.isEmpty { putAway("before-" + String(Int(Date().timeIntervalSince1970))) }
            return
        }
        // More than one account has been used here: what was played got mixed up. Start again from this account's own plays.
        let used = d.dictionaryRepresentation().keys.filter { $0.hasPrefix("playHistoryFrom-") }
        guard used.count > 1 else { return }
        for n in ["playHistory.json", "playedLists.json", "mixes.json", "made.json"] { try? FileManager.default.removeItem(at: docs.appendingPathComponent(n)) }
        used.forEach { d.removeObject(forKey: $0) }
        PlayLog.shared.onlyMine(Account.shared.email ?? "")
        stop(); PlayHistory.shared.reload(); Mixes.shared.reload(); Made.shared.reload(); Library.shared.reload()
        Backend.shared.addLog("accounts: \(used.count) used on this phone, history read again for this one (\(uid.prefix(5)))")
        settle()
    }
    /// After signing in: the plays come from the account, then the mixes are made from them.
    static func settle() { Task { await PlayHistory.shared.backfill(); Mixes.shared.refresh(); Made.shared.refreshIfNeeded() } }
}
