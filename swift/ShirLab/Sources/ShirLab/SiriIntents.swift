import AppIntents
import Foundation
import UIKit
import WidgetKit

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
        if which == .recent { Player.shared.play(ok) } else { Player.shared.playShuffled(ok) }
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

/// Keeps the Home Screen widget up to date: writes what's playing (and a small cover) into the App Group.
@MainActor enum ShirWidgetStore {
    private static var lastArt: String?
    private static var last: ShirShared.NowPlaying?
    static func start() {
        ShirWidgetBridge.toggle = {
            let p = Player.shared
            if p.queue.isEmpty { p.play(Library.shared.recent.filter { Kosher.shared.ok($0) }) } else { p.toggle() }
        }
        ShirWidgetBridge.next = { Player.shared.next() }
        ShirWidgetBridge.previous = { Player.shared.previous() }
        save()
    }
    static func save() {
        guard let infoURL = ShirShared.infoURL else { return }
        let p = Player.shared
        guard let t = p.current else { return }
        let now = ShirShared.NowPlaying(id: t.id, title: t.title, artist: t.artistLine, playing: p.isPlaying || p.loading)
        guard now.id != last?.id || now.playing != last?.playing || now.title != last?.title else { return }
        last = now
        if let d = try? JSONEncoder().encode(now) { try? d.write(to: infoURL, options: .atomic) }
        WidgetCenter.shared.reloadAllTimelines()
        let art = t.art
        guard art != lastArt, let url = artURL(art, 300), let dest = ShirShared.artURL else { return }
        lastArt = art
        Task {
            guard let img = await ImageStore.shared.load(url) else { lastArt = nil; return }
            let size = CGSize(width: 300, height: 300)
            let small = UIGraphicsImageRenderer(size: size).image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
            guard lastArt == art, let jpg = small.jpegData(compressionQuality: 0.8) else { return }
            try? jpg.write(to: dest, options: .atomic)
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
}
