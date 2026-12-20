import Foundation
import AppIntents

// Shared by the app and the widget extension (ShirWidgets): what's playing, and the widget buttons.
// The widget only reads; the app writes, through the app group both are in.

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
    static let group = "group.com.shirmusic.app"
    static let nowKind = "ShirNowPlaying"
    static let quickKind = "ShirQuickPlay"
    static var defaults: UserDefaults { UserDefaults(suiteName: group) ?? .standard }
    static var artURL: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?.appendingPathComponent("now.jpg") }
    static func read() -> ShirNowState {
        guard let d = defaults.data(forKey: "now"), let s = try? JSONDecoder().decode(ShirNowState.self, from: d) else { return ShirNowState() }
        return s
    }
    static func write(_ s: ShirNowState) {
        if let d = try? JSONEncoder().encode(s) { defaults.set(d, forKey: "now") }
    }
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
