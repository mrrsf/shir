import Foundation
import AppIntents
import Security

// Shared by the app and the widget extension (ShirWidgets): what's playing, and the widget buttons.
// The widget only reads; the app writes, into a keychain group both are in (an app group would need setting up on
// Apple's developer site; the keychain group is already covered by the team's provisioning profiles).

struct ShirNowState: Codable, Equatable {
    var songId = ""
    var title = ""
    var artist = ""
    var playing = false
    var liked = false
    var artId = ""          // the song the saved picture belongs to
    var signedIn = true
}

enum ShirShared {
    static let nowKind = "ShirNowPlaying"
    static let quickKind = "ShirQuickPlay"
    /// "<team>.com.shirmusic.shared", filled in by Xcode in both Info.plists.
    private static var group: String? {
        guard let g = Bundle.main.object(forInfoDictionaryKey: "ShirKeychainGroup") as? String, !g.hasPrefix("$"), !g.hasPrefix(".") else { return nil }
        return g
    }
    private static func query(_ key: String) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.shirmusic.widget", kSecAttrAccount as String: key]
        if let g = group { q[kSecAttrAccessGroup as String] = g }
        return q
    }
    private static func load(_ key: String) -> Data? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }
    private static func store(_ key: String, _ d: Data) {
        let q = query(key)
        // Readable while the phone is locked, so the Lock Screen widget works.
        let attrs: [String: Any] = [kSecValueData as String: d, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        if SecItemUpdate(q as CFDictionary, attrs as CFDictionary) == errSecItemNotFound {
            SecItemAdd(q.merging(attrs) { $1 } as CFDictionary, nil)
        }
    }
    static func read() -> ShirNowState {
        guard let d = load("now"), let s = try? JSONDecoder().decode(ShirNowState.self, from: d) else { return ShirNowState() }
        return s
    }
    static func write(_ s: ShirNowState) { if let d = try? JSONEncoder().encode(s) { store("now", d) } }
    /// The cover of the song playing, a small JPEG.
    static func art() -> Data? { load("art") }
    static func saveArt(_ d: Data) { store("art", d) }
}

enum ShirWidgetAction: String {
    case toggle, next, previous, like, liked, shuffleLiked, downloads, recent
}

/// Set by the app at launch. Widget buttons run in the app (they're audio playback intents), so this is always there
/// when one is pressed; in the widget's own process it's nil and nothing happens.
enum ShirWidgetBridge {
    @MainActor static var handler: ((ShirWidgetAction) async -> Void)?
    @MainActor static func run(_ a: ShirWidgetAction) async { await handler?(a) }
}

/// The buttons on the widgets and in Control Center.
struct ShirWidgetIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Shir Widget Button"
    static let isDiscoverable = false
    @Parameter(title: "Action") var action: String
    init() {}
    init(_ a: ShirWidgetAction) { action = a.rawValue }
    func perform() async throws -> some IntentResult {
        if let a = ShirWidgetAction(rawValue: action) { await ShirWidgetBridge.run(a) }
        return .result()
    }
}
