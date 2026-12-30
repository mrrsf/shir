import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Where the filter keeps its switches and caches. Same keys as the Kotlin app's `Settings`.
public protocol KosherSettings: AnyObject {
    var kosherFilterEnabled: Bool { get set } // default true
    var kosherFemaleMusic: Bool { get set } // default false ("Female Music" switch)
    var kosherWhitelistCache: String { get set }
    var kosherWhitelistUpdatedAt: Int64 { get set }
    var kosherRemoteRulesCache: String { get set }
    var kosherRemoteRulesUpdatedAt: Int64 { get set }
    var kosherHomeFeedCache: String { get set }
    var kosherHomeFeedUpdatedAt: Int64 { get set }
}

public enum KosherSettingsKeys {
    public static let filterEnabled = "kosherFilterEnabled"
    public static let femaleMusic = "kosherFemaleMusic"
    public static let whitelistCache = "kosherWhitelistCache"
    public static let whitelistUpdatedAt = "kosherWhitelistUpdatedAt"
    public static let remoteRulesCache = "kosherRemoteRulesCache"
    public static let remoteRulesUpdatedAt = "kosherRemoteRulesUpdatedAt"
    /// The Kotlin app's current home-feed cache key (bumped from V2 when the feed's shape changed).
    public static let homeFeedCache = "kosherHomeFeedCacheV3"
    public static let homeFeedUpdatedAt = "kosherHomeFeedUpdatedAt"
}

/// UserDefaults-backed settings (works on Apple platforms and Linux).
public final class UserDefaultsKosherSettings: KosherSettings, @unchecked Sendable {
    private let d: UserDefaults
    public init(_ defaults: UserDefaults = .standard) { d = defaults }
    private func bool(_ k: String, _ def: Bool) -> Bool { d.object(forKey: k) == nil ? def : d.bool(forKey: k) }
    private func long(_ k: String) -> Int64 { (d.object(forKey: k) as? NSNumber)?.int64Value ?? 0 }
    public var kosherFilterEnabled: Bool { get { bool(KosherSettingsKeys.filterEnabled, true) } set { d.set(newValue, forKey: KosherSettingsKeys.filterEnabled) } }
    public var kosherFemaleMusic: Bool { get { bool(KosherSettingsKeys.femaleMusic, false) } set { d.set(newValue, forKey: KosherSettingsKeys.femaleMusic) } }
    public var kosherWhitelistCache: String { get { d.string(forKey: KosherSettingsKeys.whitelistCache) ?? "" } set { d.set(newValue, forKey: KosherSettingsKeys.whitelistCache) } }
    public var kosherWhitelistUpdatedAt: Int64 { get { long(KosherSettingsKeys.whitelistUpdatedAt) } set { d.set(NSNumber(value: newValue), forKey: KosherSettingsKeys.whitelistUpdatedAt) } }
    public var kosherRemoteRulesCache: String { get { d.string(forKey: KosherSettingsKeys.remoteRulesCache) ?? "" } set { d.set(newValue, forKey: KosherSettingsKeys.remoteRulesCache) } }
    public var kosherRemoteRulesUpdatedAt: Int64 { get { long(KosherSettingsKeys.remoteRulesUpdatedAt) } set { d.set(NSNumber(value: newValue), forKey: KosherSettingsKeys.remoteRulesUpdatedAt) } }
    public var kosherHomeFeedCache: String { get { d.string(forKey: KosherSettingsKeys.homeFeedCache) ?? "" } set { d.set(newValue, forKey: KosherSettingsKeys.homeFeedCache) } }
    public var kosherHomeFeedUpdatedAt: Int64 { get { long(KosherSettingsKeys.homeFeedUpdatedAt) } set { d.set(NSNumber(value: newValue), forKey: KosherSettingsKeys.homeFeedUpdatedAt) } }
}

/// In-memory settings (tests, previews).
public final class InMemoryKosherSettings: KosherSettings, @unchecked Sendable {
    public var kosherFilterEnabled = true
    public var kosherFemaleMusic = false
    public var kosherWhitelistCache = ""
    public var kosherWhitelistUpdatedAt: Int64 = 0
    public var kosherRemoteRulesCache = ""
    public var kosherRemoteRulesUpdatedAt: Int64 = 0
    public var kosherHomeFeedCache = ""
    public var kosherHomeFeedUpdatedAt: Int64 = 0
    public init() {}
}

/// HTTP GET used for the store catalog and the admin rules. Returns (status code, body).
public typealias KosherHTTPGet = @Sendable (URL) async throws -> (Int, Data)

public enum KosherHTTP {
    public static let urlSession: KosherHTTPGet = { url in
        let (data, response) = try await URLSession.shared.data(from: url)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }
}

public func nowMillis() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
