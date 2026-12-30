import AppIntents
import Foundation
import WidgetKit

/// Shared by the Shir app and its Home Screen widget (both targets compile this file).
/// The app writes what's playing into the App Group; the widget reads it. The widget's buttons run in the app.
enum ShirShared {
    static let group = "group.com.shirmusic.app"
    static var folder: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) }
    static var infoURL: URL? { folder?.appendingPathComponent("nowplaying.json") }
    static var artURL: URL? { folder?.appendingPathComponent("nowplaying.jpg") }

    struct NowPlaying: Codable { var id: String; var title: String; var artist: String; var playing: Bool }
    static func read() -> NowPlaying? { infoURL.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(NowPlaying.self, from: $0) } }
}

/// Filled in by the app at launch; the widget's buttons call these (iOS runs audio intents in the app).
@MainActor enum ShirWidgetBridge {
    static var toggle: (() -> Void)?
    static var next: (() -> Void)?
    static var previous: (() -> Void)?
}

struct ShirWidgetToggle: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play or pause Shir"
    static var isDiscoverable = false
    @MainActor func perform() async throws -> some IntentResult { ShirWidgetBridge.toggle?(); return .result() }
}
struct ShirWidgetNext: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Next song in Shir"
    static var isDiscoverable = false
    @MainActor func perform() async throws -> some IntentResult { ShirWidgetBridge.next?(); return .result() }
}
struct ShirWidgetPrevious: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Previous song in Shir"
    static var isDiscoverable = false
    @MainActor func perform() async throws -> some IntentResult { ShirWidgetBridge.previous?(); return .result() }
}
