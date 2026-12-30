import Foundation

/// Rules the admin controls from the Shir admin page (Firebase, project "shir-project"). Downloaded about once an
/// hour; the last good copy is kept, so if the page can't be reached nothing changes. Port of KosherRemoteRules.kt.
public final class KosherRemoteRules: @unchecked Sendable {
    public static let firebaseProjectId = "shir-project"
    public static let rulesURL = URL(string:
        "https://firestore.googleapis.com/v1/projects/\(firebaseProjectId)/databases/(default)/documents/shir/rules")!
    static let refreshIntervalMs: Int64 = 60 * 60 * 1000
    static let retryMs: Int64 = 5 * 60_000
    static let pinSalt = "shir-project:"
    static let pinRounds = 20_000

    public struct Rules: Equatable, Sendable {
        /// A song featuring any of these is allowed even if a co-artist is not on the kosher list.
        public var trusted: [String]
        /// Never allowed, whatever else says so. Beats the trusted list and the store list.
        public var blocked: [String]
        /// Extra kosher artists that aren't sold by Mostly Music.
        public var extraArtists: [String]
        /// Extra female vocalists (hidden while Female Music is off).
        public var extraFemale: [String]
        /// Hash of the admin password (see `hashPassword`); empty = no password set yet.
        public var adminPasswordHash: String
        /// Single songs/videos (YouTube video IDs) that are never shown, e.g. a duet credited only to a male singer.
        /// Swift-only addition (not in the Kotlin app); kept out of the cache text when empty so it matches Kotlin.
        public var blockedSongs: [String]

        public init(trusted: [String], blocked: [String], extraArtists: [String], extraFemale: [String], adminPasswordHash: String, blockedSongs: [String] = []) {
            self.trusted = trusted; self.blocked = blocked; self.extraArtists = extraArtists
            self.extraFemale = extraFemale; self.adminPasswordHash = adminPasswordHash; self.blockedSongs = blockedSongs
        }
    }

    public static let defaults = Rules(
        trusted: [
            "Nissim Black", "Ishay Ribo", "Avraham Fried", "Mordechai Ben David", "Yaakov Shwekey",
            "Benny Friedman", "Mordechai Shapiro", "Motty Steinmetz", "Shulem Lemmer", "8th Day",
            "Eitan Katz", "Baruch Levine",
        ],
        blocked: ["Lior Narkis"],
        extraArtists: [],
        extraFemale: [],
        adminPasswordHash: ""
    )

    private let settings: KosherSettings
    private let http: KosherHTTPGet
    private let lock = NSLock()
    private var refreshing = false
    private var lastAttemptAt: Int64 = 0
    private var cached: Rules?
    private var unlocked = false
    /// Called after new rules were downloaded (the whitelist rebuilds its lists).
    var onRulesChanged: (() -> Void)?

    public init(settings: KosherSettings, http: @escaping KosherHTTPGet = KosherHTTP.urlSession) {
        self.settings = settings
        self.http = http
    }

    /// The rules in force now: last downloaded copy, or the built-in defaults.
    public func current() -> Rules {
        lock.lock(); defer { lock.unlock() }
        if let cached { return cached }
        let text = settings.kosherRemoteRulesCache
        let fromCache = text.isEmpty || KotlinString.trim(text).isEmpty ? nil : Self.parseCache(text)
        let r = fromCache ?? Self.defaults
        cached = r
        return r
    }

    /// Starts a background download if the last one is more than an hour old. Never blocks.
    public func refreshIfDue() {
        let now = nowMillis()
        lock.lock()
        if refreshing || now - settings.kosherRemoteRulesUpdatedAt < Self.refreshIntervalMs || now - lastAttemptAt < Self.retryMs {
            lock.unlock(); return
        }
        refreshing = true
        lastAttemptAt = now
        lock.unlock()
        Task { await self.refresh(now: now) }
    }

    /// Downloads the rules now. Keeps the current ones when the page can't be reached or reads badly.
    public func refresh(now: Int64 = nowMillis()) async {
        defer { lock.lock(); refreshing = false; lock.unlock() }
        do {
            let (status, data) = try await http(Self.rulesURL)
            guard (200 ..< 300).contains(status) else { return }
            guard let rules = try Self.parseFirestore(String(decoding: data, as: UTF8.self)) else { return }
            lock.lock()
            settings.kosherRemoteRulesCache = Self.toCache(rules)
            settings.kosherRemoteRulesUpdatedAt = now
            cached = rules
            lock.unlock()
            onRulesChanged?()
        } catch {
            // keep what we have
        }
    }

    // MARK: Admin password

    /// True once the admin password was entered on this device (until the app restarts).
    public var isAdminUnlocked: Bool { lock.lock(); defer { lock.unlock() }; return unlocked }

    /// Checks `password` against the hash set on the admin page. Returns true and unlocks if it matches.
    @discardableResult
    public func tryUnlock(_ password: String) -> Bool {
        let expected = KotlinString.lowercase(KotlinString.trim(current().adminPasswordHash))
        if expected.isEmpty || password.isEmpty { return false }
        let ok = Self.hashPassword(password) == expected
        lock.lock(); unlocked = ok; lock.unlock()
        return ok
    }

    public func lockAdmin() { lock.lock(); unlocked = false; lock.unlock() }

    /// sha256("shir-project:" + password), then sha256 repeated 20,000 times, as lowercase hex. Same as the admin page.
    public static func hashPassword(_ password: String) -> String {
        var bytes = SHA256.hash(Array((pinSalt + password).utf8))
        for _ in 0 ..< pinRounds { bytes = SHA256.hash(bytes) }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Parsing (same behaviour as the Kotlin, including which malformed inputs throw)

    /// Firestore REST document -> rules. Returns nil when there is no "fields" object; throws on malformed JSON.
    public static func parseFirestore(_ text: String) throws -> Rules? {
        guard let root = try KJson.object(try KJson.parse(text)) else { return nil }
        guard let fields = try KJson.object(root["fields"]) else { return nil }
        func list(_ key: String) throws -> [String]? {
            if let values = try KJson.array(try KJson.object(try KJson.object(fields[key])?["arrayValue"])?["values"]) {
                return try values.compactMap { v -> String? in
                    guard let o = try KJson.object(v) else { return nil }
                    return try KJson.contentOrNull(o["stringValue"]).map(KotlinString.trim)
                }.filter { !$0.isEmpty }
            }
            return fields[key] != nil ? [] : nil // field present but empty array
        }
        func string(_ key: String) throws -> String? {
            try KJson.contentOrNull(try KJson.object(fields[key])?["stringValue"])
        }
        return Rules(
            trusted: try list("trusted") ?? defaults.trusted,
            blocked: try list("blocked") ?? defaults.blocked,
            extraArtists: try list("extraArtists") ?? [],
            extraFemale: try list("extraFemale") ?? [],
            adminPasswordHash: try string("adminPasswordHash") ?? "",
            blockedSongs: try list("blockedSongs") ?? []
        )
    }

    public static func toCache(_ r: Rules) -> String {
        "{\"trusted\":" + KJson.stringArray(r.trusted) +
            ",\"blocked\":" + KJson.stringArray(r.blocked) +
            ",\"extraArtists\":" + KJson.stringArray(r.extraArtists) +
            ",\"extraFemale\":" + KJson.stringArray(r.extraFemale) +
            ",\"adminPasswordHash\":" + KJson.quote(r.adminPasswordHash) +
            (r.blockedSongs.isEmpty ? "" : ",\"blockedSongs\":" + KJson.stringArray(r.blockedSongs)) + "}"
    }

    public static func parseCache(_ text: String) -> Rules? {
        do {
            guard let o = try KJson.object(try KJson.parse(text)) else { return nil }
            func list(_ key: String) throws -> [String] {
                try (KJson.array(o[key]) ?? []).compactMap { try KJson.contentOrNull($0) }
            }
            return Rules(
                trusted: try list("trusted"),
                blocked: try list("blocked"),
                extraArtists: try list("extraArtists"),
                extraFemale: try list("extraFemale"),
                adminPasswordHash: try KJson.contentOrNull(o["adminPasswordHash"]) ?? "",
                blockedSongs: try list("blockedSongs")
            )
        } catch {
            return nil
        }
    }
}
