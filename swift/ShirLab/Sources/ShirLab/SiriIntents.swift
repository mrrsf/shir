import AppIntents
import Foundation

/// Siri and the Shortcuts app: "Play Shir", "Next song in Shir", "Play my liked songs in Shir", "Play something in Shir".
/// Everything that plays goes through the kosher check, the same as tapping a song.

struct ShirPlayPause: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play or pause"
    static var description = IntentDescription("Plays or pauses the song in Shir.")
    @MainActor func perform() async throws -> some IntentResult {
        let p = Player.shared
        if p.queue.isEmpty { p.play(Library.shared.recent.filter { Kosher.shared.ok($0) }) } else { p.toggle() }
        return .result()
    }
}

struct ShirNext: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Next song"
    @MainActor func perform() async throws -> some IntentResult { Player.shared.next(); return .result() }
}

struct ShirPrevious: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Previous song"
    @MainActor func perform() async throws -> some IntentResult { Player.shared.previous(); return .result() }
}

enum ShirCollection: String, AppEnum {
    case liked, downloads, recent
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Songs"
    static var caseDisplayRepresentations: [ShirCollection: DisplayRepresentation] = [
        .liked: "Liked songs", .downloads: "Downloaded songs", .recent: "Recently played",
    ]
}

struct ShirPlayCollection: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play my songs"
    static var description = IntentDescription("Plays your liked, downloaded or recently played songs, shuffled.")
    @Parameter(title: "Songs", default: .liked) var which: ShirCollection
    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$which) in Shir") }
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let lib = Library.shared
        let all: [Track] = switch which { case .liked: lib.liked; case .downloads: lib.downloads; case .recent: lib.recent }
        let ok = all.filter { Kosher.shared.ok($0) }
        guard !ok.isEmpty else { return .result(dialog: "There aren't any songs there yet.") }
        Player.shared.play(which == .recent ? ok : ok.shuffled())
        return .result(dialog: "Playing \(which == .liked ? "your liked songs" : which == .downloads ? "your downloads" : "what you played lately").")
    }
}

struct ShirPlaySearch: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play a song or artist"
    static var description = IntentDescription("Searches Shir and plays the best kosher match, with more like it after.")
    @Parameter(title: "Song or artist", requestValueDialog: "What would you like to hear?") var query: String
    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$query) in Shir") }
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return .result(dialog: "Say a song or an artist.") }
        let found = (try? await Backend.shared.search(q, nil).songs) ?? []
        let songs = found.filter { $0.videoType != "video" && Kosher.shared.ok($0) }
        guard let first = songs.first else { return .result(dialog: "Shir couldn't find that.") }
        Player.shared.play(Array(songs.prefix(20)))
        return .result(dialog: "Playing \(first.title).")
    }
}

struct ShirShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ShirPlaySearch(), phrases: ["Play something in \(.applicationName)", "Search \(.applicationName)"],
                    shortTitle: "Play a song", systemImageName: "magnifyingglass")
        AppShortcut(intent: ShirPlayCollection(), phrases: ["Play \(\.$which) in \(.applicationName)", "Shuffle \(\.$which) in \(.applicationName)"],
                    shortTitle: "Play my songs", systemImageName: "heart.fill")
        AppShortcut(intent: ShirPlayPause(), phrases: ["Play \(.applicationName)", "Pause \(.applicationName)", "Resume \(.applicationName)"],
                    shortTitle: "Play or pause", systemImageName: "playpause.fill")
        AppShortcut(intent: ShirNext(), phrases: ["Next song in \(.applicationName)", "Skip in \(.applicationName)"],
                    shortTitle: "Next song", systemImageName: "forward.fill")
        AppShortcut(intent: ShirPrevious(), phrases: ["Previous song in \(.applicationName)", "Go back in \(.applicationName)"],
                    shortTitle: "Previous song", systemImageName: "backward.fill")
    }
}
