import Foundation
import AppIntents
import Combine
import UIKit
import WidgetKit

// Siri and the Shortcuts app: everything you can do with the player and your library, by voice or in a shortcut.
// Every song played this way goes through the kosher filter, like anything you tap in the app.

struct ShirSiriError: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    init(_ m: String) { message = m }
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

// MARK: - Things Siri can name

struct SongEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Song"
    static let defaultQuery = SongQuery()
    var id: String
    var track: Track
    init(_ t: Track) { id = t.id; track = t }
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(track.title)", subtitle: "\(track.artistLine)")
    }
}

struct SongQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [SongEntity] { await ShirSiri.songs(ids: identifiers).map(SongEntity.init) }
    func entities(matching string: String) async throws -> [SongEntity] { try await ShirSiri.findSongs(string).map(SongEntity.init) }
    func suggestedEntities() async throws -> [SongEntity] { await ShirSiri.suggestedSongs().map(SongEntity.init) }
}

struct ArtistEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Artist"
    static let defaultQuery = ArtistQuery()
    var id: String
    var name: String
    var thumb: String
    init(_ a: ArtistItem) { id = a.id; name = a.name; thumb = a.thumb }
    var item: ArtistItem { ArtistItem(id: id, name: name, thumb: thumb) }
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct ArtistQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [ArtistEntity] { await ShirSiri.artists(ids: identifiers).map(ArtistEntity.init) }
    func entities(matching string: String) async throws -> [ArtistEntity] { try await ShirSiri.findArtists(string).map(ArtistEntity.init) }
    func suggestedEntities() async throws -> [ArtistEntity] { await ShirSiri.followedArtists().map(ArtistEntity.init) }
}

struct AlbumEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Album"
    static let defaultQuery = AlbumQuery()
    var id: String
    var album: AlbumItem
    init(_ a: AlbumItem) { id = a.id; album = a }
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(album.title)", subtitle: "\(album.artists.map(\.name).joined(separator: ", "))")
    }
}

struct AlbumQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [AlbumEntity] { await ShirSiri.albums(ids: identifiers).map(AlbumEntity.init) }
    func entities(matching string: String) async throws -> [AlbumEntity] { try await ShirSiri.findAlbums(string).map(AlbumEntity.init) }
    func suggestedEntities() async throws -> [AlbumEntity] { await ShirSiri.savedAlbums().map(AlbumEntity.init) }
}

/// Anything in Your Library that's a list of songs: Liked Songs, Downloaded, Recently played, your playlists and the mixes.
struct PlaylistEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Playlist"
    static let defaultQuery = PlaylistQuery()
    var id: String          // "liked", "downloads", "recent", "p:<playlist id>", "x:<personal mix id>" or "m:<home mix title>"
    var name: String
    var detail: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", subtitle: "\(detail)") }
}

struct PlaylistQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [PlaylistEntity] { await ShirSiri.collections().filter { identifiers.contains($0.id) } }
    func entities(matching string: String) async throws -> [PlaylistEntity] {
        let all = await ShirSiri.collections(), q = ShirSiri.norm(string)
        let hit = all.filter { ShirSiri.norm($0.name).contains(q) || q.contains(ShirSiri.norm($0.name)) }
        return hit.isEmpty ? all : hit
    }
    func suggestedEntities() async throws -> [PlaylistEntity] { await ShirSiri.collections() }
}

enum RepeatChoice: String, AppEnum {
    case off, all, one
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Repeat"
    static let caseDisplayRepresentations: [RepeatChoice: DisplayRepresentation] = [.off: "Off", .all: "All songs", .one: "This song"]
}

// MARK: - Playing

struct PlaySearchIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Anything"
    static let description = IntentDescription("Finds a song, artist, album or one of your playlists by name and plays it.")
    @Parameter(title: "Name", requestValueDialog: "What should I play?") var query: String
    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$query)") }
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let m = try await ShirSiri.playSearch(query)
        return .result(dialog: "\(m)")
    }
}

struct PlaySongIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Song"
    static let description = IntentDescription("Plays a song, then more like it.")
    @Parameter(title: "Song") var song: SongEntity
    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$song)") }
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let m = try await ShirSiri.play([song.track], what: song.track.title)
        return .result(dialog: "\(m)")
    }
}

struct PlayArtistIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Artist"
    static let description = IntentDescription("Plays an artist's top songs.")
    @Parameter(title: "Artist") var artist: ArtistEntity
    @Parameter(title: "Shuffle", default: false) var shuffle: Bool
    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$artist)") { \.$shuffle } }
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let m = try await ShirSiri.playArtist(artist.item, shuffle: shuffle)
        return .result(dialog: "\(m)")
    }
}

struct PlayAlbumIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Album"
    static let description = IntentDescription("Plays an album from the start.")
    @Parameter(title: "Album") var album: AlbumEntity
    @Parameter(title: "Shuffle", default: false) var shuffle: Bool
    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$album)") { \.$shuffle } }
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let m = try await ShirSiri.playAlbum(album.album, shuffle: shuffle)
        return .result(dialog: "\(m)")
    }
}

struct PlayPlaylistIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Playlist"
    static let description = IntentDescription("Plays Liked Songs, your downloads, Recently played, one of your playlists or a mix.")
    @Parameter(title: "Playlist") var playlist: PlaylistEntity
    @Parameter(title: "Shuffle", default: false) var shuffle: Bool
    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$playlist)") { \.$shuffle } }
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let m = try await ShirSiri.playCollection(playlist.id, shuffle: shuffle)
        return .result(dialog: "\(m)")
    }
}

struct PlayLikedIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Liked Songs"
    static let description = IntentDescription("Plays the songs you've liked.")
    @Parameter(title: "Shuffle", default: false) var shuffle: Bool
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let m = try await ShirSiri.playCollection("liked", shuffle: shuffle)
        return .result(dialog: "\(m)")
    }
}

struct ShuffleLikedIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Shuffle Liked Songs"
    static let description = IntentDescription("Shuffles the songs you've liked.")
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let m = try await ShirSiri.playCollection("liked", shuffle: true)
        return .result(dialog: "\(m)")
    }
}

struct PlayDownloadsIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Downloads"
    static let description = IntentDescription("Plays the songs downloaded to this phone, even without internet.")
    @Parameter(title: "Shuffle", default: false) var shuffle: Bool
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let m = try await ShirSiri.playCollection("downloads", shuffle: shuffle)
        return .result(dialog: "\(m)")
    }
}

struct StartRadioIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Start Song Radio"
    static let description = IntentDescription("Replaces what's coming up with kosher songs like the one playing.")
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let m = try await ShirSiri.radio()
        return .result(dialog: "\(m)")
    }
}

// MARK: - Player controls

struct PauseIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Pause"
    static let description = IntentDescription("Pauses Shir.")
    func perform() async throws -> some IntentResult {
        try await ShirSiri.control { $0.pause() }
        return .result()
    }
}

struct ResumeIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Resume"
    static let description = IntentDescription("Carries on playing where you left off.")
    func perform() async throws -> some IntentResult {
        try await ShirSiri.resume()
        return .result()
    }
}

struct TogglePlayIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play or Pause"
    static let description = IntentDescription("Pauses if Shir is playing, otherwise plays.")
    func perform() async throws -> some IntentResult {
        if await Player.shared.isPlaying { try await ShirSiri.control { $0.pause() } } else { try await ShirSiri.resume() }
        return .result()
    }
}

struct NextSongIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Next Song"
    static let description = IntentDescription("Skips to the next song.")
    func perform() async throws -> some IntentResult {
        try await ShirSiri.control { $0.next() }
        return .result()
    }
}

struct PreviousSongIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Previous Song"
    static let description = IntentDescription("Goes back to the song before (or the start of this one).")
    func perform() async throws -> some IntentResult {
        try await ShirSiri.control { $0.previous() }
        return .result()
    }
}

struct SkipTimeIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Skip Ahead or Back"
    static let description = IntentDescription("Moves the song forward by some seconds, or back with a minus number.")
    @Parameter(title: "Seconds", default: 15) var seconds: Int
    static var parameterSummary: some ParameterSummary { Summary("Skip \(\.$seconds) seconds") }
    func perform() async throws -> some IntentResult {
        try await ShirSiri.control { p in p.seek(max(0, p.time + Double(seconds))) }
        return .result()
    }
}

struct RestartSongIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Song Again"
    static let description = IntentDescription("Starts the song that's playing from the beginning.")
    func perform() async throws -> some IntentResult {
        try await ShirSiri.control { $0.seek(0) }
        return .result()
    }
}

struct SetShuffleIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Turn Shuffle On or Off"
    static let description = IntentDescription("Turns shuffle on or off.")
    @Parameter(title: "Shuffle", default: true) var on: Bool
    static var parameterSummary: some ParameterSummary { Summary("Shuffle \(\.$on)") }
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await ShirSiri.control { $0.shuffle = on }
        let m = on ? "Shuffle is on." : "Shuffle is off."
        return .result(dialog: "\(m)")
    }
}

struct SetRepeatIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Set Repeat"
    static let description = IntentDescription("Repeat nothing, the whole queue or just this song.")
    @Parameter(title: "Repeat", default: .all) var mode: RepeatChoice
    static var parameterSummary: some ParameterSummary { Summary("Repeat \(\.$mode)") }
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await ShirSiri.control { p in p.repeatOne = mode == .one; p.repeatAll = mode == .all }
        switch mode {
        case .off: return .result(dialog: "Repeat is off.")
        case .all: return .result(dialog: "Repeating the queue.")
        case .one: return .result(dialog: "Repeating this song.")
        }
    }
}

struct SleepTimerIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Sleep Timer"
    static let description = IntentDescription("Pauses Shir after some minutes. 0 turns the timer off.")
    @Parameter(title: "Minutes", default: 30) var minutes: Int
    static var parameterSummary: some ParameterSummary { Summary("Pause in \(\.$minutes) minutes") }
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await ShirSiri.control { $0.setSleep(minutes: minutes > 0 ? minutes : nil) }
        let m = minutes > 0 ? "Shir will pause in \(minutes) minutes." : "The sleep timer is off."
        return .result(dialog: "\(m)")
    }
}

struct StopAfterSongIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Stop After This Song"
    static let description = IntentDescription("Pauses when the song that's playing ends.")
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await ShirSiri.control { $0.setSleepAtSongEnd() }
        return .result(dialog: "Shir will stop after this song.")
    }
}

// MARK: - The queue

struct PlayNextIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Next"
    static let description = IntentDescription("Puts a song right after the one playing.")
    @Parameter(title: "Song") var song: SongEntity
    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$song) next") }
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let t = try await ShirSiri.checked(song.track)
        try await ShirSiri.control { $0.playNext(t) }
        return .result(dialog: "\(t.title) plays next.")
    }
}

struct AddToQueueIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Add to Queue"
    static let description = IntentDescription("Adds a song to the end of the queue.")
    @Parameter(title: "Song") var song: SongEntity
    static var parameterSummary: some ParameterSummary { Summary("Add \(\.$song) to the queue") }
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let t = try await ShirSiri.checked(song.track)
        try await ShirSiri.control { $0.addToQueue(t) }
        return .result(dialog: "Added \(t.title) to the queue.")
    }
}

struct ClearQueueIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Clear Queue"
    static let description = IntentDescription("Removes everything after the song that's playing.")
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await ShirSiri.control { $0.clearQueue() }
        return .result(dialog: "The queue is clear.")
    }
}

// MARK: - The song playing

struct WhatsPlayingIntent: AppIntent {
    static let title: LocalizedStringResource = "What's Playing"
    static let description = IntentDescription("Says which song is playing, and gives it to the next step of a shortcut.")
    func perform() async throws -> some IntentResult & ReturnsValue<SongEntity> & ProvidesDialog {
        let t = try await ShirSiri.playing()
        return .result(value: SongEntity(t), dialog: "This is \(t.title) by \(t.artistLine).")
    }
}

struct LikeSongIntent: AppIntent {
    static let title: LocalizedStringResource = "Like This Song"
    static let description = IntentDescription("Adds the song playing to Liked Songs.")
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let m = try await ShirSiri.like(true)
        return .result(dialog: "\(m)")
    }
}

struct UnlikeSongIntent: AppIntent {
    static let title: LocalizedStringResource = "Remove from Liked Songs"
    static let description = IntentDescription("Takes the song playing out of Liked Songs.")
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let m = try await ShirSiri.like(false)
        return .result(dialog: "\(m)")
    }
}

struct DownloadSongIntent: AppIntent {
    static let title: LocalizedStringResource = "Download This Song"
    static let description = IntentDescription("Saves the song playing to this phone, for when there's no internet.")
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let m = try await ShirSiri.download()
        return .result(dialog: "\(m)")
    }
}

struct AddToPlaylistIntent: AppIntent {
    static let title: LocalizedStringResource = "Add to Playlist"
    static let description = IntentDescription("Adds the song playing to one of your playlists.")
    @Parameter(title: "Playlist") var playlist: PlaylistEntity
    static var parameterSummary: some ParameterSummary { Summary("Add this song to \(\.$playlist)") }
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let m = try await ShirSiri.addPlaying(to: playlist.id)
        return .result(dialog: "\(m)")
    }
}

struct NewPlaylistIntent: AppIntent {
    static let title: LocalizedStringResource = "New Playlist"
    static let description = IntentDescription("Makes a playlist, with the song playing in it if you like.")
    @Parameter(title: "Name", requestValueDialog: "What should it be called?") var name: String
    @Parameter(title: "Add the song playing", default: true) var addPlaying: Bool
    static var parameterSummary: some ParameterSummary { Summary("New playlist \(\.$name)") { \.$addPlaying } }
    func perform() async throws -> some IntentResult & ReturnsValue<PlaylistEntity> & ProvidesDialog {
        let p = try await ShirSiri.newPlaylist(name, addPlaying: addPlaying)
        return .result(value: p, dialog: "Made the playlist \(p.name).")
    }
}

struct FollowArtistIntent: AppIntent {
    static let title: LocalizedStringResource = "Follow Artist"
    static let description = IntentDescription("Follows an artist, or the one singing now.")
    @Parameter(title: "Artist") var artist: ArtistEntity?
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let m = try await ShirSiri.follow(artist?.item)
        return .result(dialog: "\(m)")
    }
}

// MARK: - Opening the app

struct OpenPlayerIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Player"
    static let description = IntentDescription("Opens Shir on the player.")
    static let openAppWhenRun = true
    func perform() async throws -> some IntentResult {
        await ShirSiri.openPlayer()
        return .result()
    }
}

struct OpenArtistIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Artist"
    static let description = IntentDescription("Opens an artist's page in Shir.")
    static let openAppWhenRun = true
    @Parameter(title: "Artist") var artist: ArtistEntity
    func perform() async throws -> some IntentResult {
        await ShirSiri.open(.artist(artist.id, artist.name))
        return .result()
    }
}

struct OpenAlbumIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Album"
    static let description = IntentDescription("Opens an album in Shir.")
    static let openAppWhenRun = true
    @Parameter(title: "Album") var album: AlbumEntity
    func perform() async throws -> some IntentResult {
        await ShirSiri.open(.album(album.id))
        return .result()
    }
}

// MARK: - Siri phrases (Siri knows these without setting anything up)

struct ShirShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PlaySearchIntent(), phrases: [
            "Play something in \(.applicationName)", "Play a song in \(.applicationName)", "Search \(.applicationName)",
        ], shortTitle: "Play Anything", systemImageName: "magnifyingglass")
        AppShortcut(intent: PlayPlaylistIntent(), phrases: [
            "Play \(\.$playlist) in \(.applicationName)", "Play \(\.$playlist) on \(.applicationName)", "Play my playlist in \(.applicationName)",
        ], shortTitle: "Play Playlist", systemImageName: "music.note.list")
        AppShortcut(intent: PlayArtistIntent(), phrases: [
            "Play \(\.$artist) in \(.applicationName)", "Play \(\.$artist) on \(.applicationName)", "Play an artist in \(.applicationName)",
        ], shortTitle: "Play Artist", systemImageName: "music.mic")
        AppShortcut(intent: PlayLikedIntent(), phrases: [
            "Play my liked songs in \(.applicationName)", "Play my favorites in \(.applicationName)", "Play my music in \(.applicationName)",
        ], shortTitle: "Liked Songs", systemImageName: "heart.fill")
        AppShortcut(intent: ShuffleLikedIntent(), phrases: [
            "Shuffle my liked songs in \(.applicationName)", "Shuffle \(.applicationName)", "Shuffle my music in \(.applicationName)",
        ], shortTitle: "Shuffle Liked Songs", systemImageName: "shuffle")
        AppShortcut(intent: TogglePlayIntent(), phrases: [
            "Pause \(.applicationName)", "Resume \(.applicationName)", "Play \(.applicationName)", "Start \(.applicationName)",
        ], shortTitle: "Play or Pause", systemImageName: "playpause.fill")
        AppShortcut(intent: NextSongIntent(), phrases: [
            "Next song in \(.applicationName)", "Skip this song in \(.applicationName)", "\(.applicationName) next",
        ], shortTitle: "Next Song", systemImageName: "forward.fill")
        AppShortcut(intent: LikeSongIntent(), phrases: [
            "Like this song in \(.applicationName)", "Add this song to my liked songs in \(.applicationName)", "\(.applicationName) like this",
        ], shortTitle: "Like This Song", systemImageName: "heart")
        AppShortcut(intent: WhatsPlayingIntent(), phrases: [
            "What's playing in \(.applicationName)", "What song is this in \(.applicationName)", "Who sings this in \(.applicationName)",
        ], shortTitle: "What's Playing", systemImageName: "waveform")
        AppShortcut(intent: SleepTimerIntent(), phrases: [
            "Set a sleep timer in \(.applicationName)", "Stop \(.applicationName) in a while", "\(.applicationName) sleep timer",
        ], shortTitle: "Sleep Timer", systemImageName: "moon.zzz")
    }
}

// MARK: - The work (on the main actor, with the app's own player and library)

@MainActor enum ShirSiri {
    private static var songCache: [String: Track] = [:]
    private static var artistCache: [String: ArtistItem] = [:]
    private static var albumCache: [String: AlbumItem] = [:]

    static func norm(_ s: String) -> String {
        String(String.UnicodeScalarView(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
    }

    /// Like CarPlay and the Watch: only for a signed-in account with a verified email.
    static func ready() throws {
        guard Account.shared.signedIn else { throw ShirSiriError("Open Shir and sign in first.") }
        guard Account.shared.emailVerified else { throw ShirSiriError("Verify your email in Shir first.") }
    }

    static func checked(_ t: Track) throws -> Track {
        try ready()
        guard Kosher.shared.ok(t) else { throw ShirSiriError("\(t.title) didn't pass the kosher filter.") }
        return t
    }

    // Looking things up
    private static var librarySongs: [Track] {
        let l = Library.shared
        return l.liked + l.downloads + l.recent + l.playlists.flatMap(\.tracks) + Player.shared.queue
    }
    static func songs(ids: [String]) async -> [Track] {
        var out: [Track] = []
        for id in ids {
            if let t = librarySongs.first(where: { $0.id == id }) ?? songCache[id] { out.append(t); continue }
            if let t = try? await Backend.shared.upNext(id).first(where: { $0.id == id }) { songCache[id] = t; out.append(t) }
        }
        return out
    }
    static func findSongs(_ q: String) async throws -> [Track] {
        let r = try await Backend.shared.search(q, "song")
        let l = Array(r.songs.filter { Kosher.shared.ok($0) }.prefix(15))
        l.forEach { songCache[$0.id] = $0 }
        return l
    }
    static func suggestedSongs() -> [Track] {
        var seen = Set<String>()
        return (Library.shared.liked + Library.shared.recent).filter { seen.insert($0.id).inserted }.prefix(30).map { $0 }
    }

    static func artists(ids: [String]) async -> [ArtistItem] {
        var out: [ArtistItem] = []
        for id in ids {
            if let a = Library.shared.followed.first(where: { $0.id == id }) ?? artistCache[id] { out.append(a); continue }
            if let p = try? await Backend.shared.artist(id) { let a = ArtistItem(id: id, name: p.name, thumb: p.thumb); artistCache[id] = a; out.append(a) }
        }
        return out
    }
    static func findArtists(_ q: String) async throws -> [ArtistItem] {
        let r = try await Backend.shared.search(q, "artist")
        let l = Array(r.artists.filter { Kosher.shared.ok($0) }.prefix(10))
        l.forEach { artistCache[$0.id] = $0 }
        return l
    }
    static func followedArtists() -> [ArtistItem] { Library.shared.followed }

    static func albums(ids: [String]) async -> [AlbumItem] {
        var out: [AlbumItem] = []
        for id in ids {
            if let a = Library.shared.albums.first(where: { $0.id == id }) ?? albumCache[id] { out.append(a); continue }
            if let p = try? await Backend.shared.album(id) {
                let a = AlbumItem(id: id, title: p.title, artists: p.artists, year: p.year, thumb: p.thumb); albumCache[id] = a; out.append(a)
            }
        }
        return out
    }
    static func findAlbums(_ q: String) async throws -> [AlbumItem] {
        let r = try await Backend.shared.search(q, "album")
        let l = Array(r.albums.filter { Kosher.shared.ok($0) }.prefix(10))
        l.forEach { albumCache[$0.id] = $0 }
        return l
    }
    static func savedAlbums() -> [AlbumItem] { Library.shared.albums + Library.shared.partAlbums.map(\.album) }

    static func collections() -> [PlaylistEntity] {
        let l = Library.shared
        func n(_ c: Int) -> String { c == 1 ? "1 song" : "\(c) songs" }
        var out = [
            PlaylistEntity(id: "liked", name: "Liked Songs", detail: n(l.liked.count)),
            PlaylistEntity(id: "downloads", name: "Downloaded", detail: n(l.downloads.filter { l.isDownloaded($0) }.count)),
            PlaylistEntity(id: "recent", name: "Recently Played", detail: n(l.recent.count)),
        ]
        out += l.playlists.map { PlaylistEntity(id: "p:" + $0.id, name: $0.name, detail: "Playlist • " + n($0.tracks.count)) }
        out += Mixes.shared.shown.map { PlaylistEntity(id: "x:" + $0.id, name: $0.title, detail: $0.subtitle.isEmpty ? "Made for you" : $0.subtitle) }
        out += (Kosher.shared.home?.mixes ?? []).map { PlaylistEntity(id: "m:" + $0.title, name: $0.title, detail: "Mix") }
        return out
    }
    private static func songs(in id: String) -> (name: String, songs: [Track])? {
        let l = Library.shared
        switch id {
        case "liked": return ("your liked songs", l.liked)
        case "downloads": return ("your downloads", l.downloads.filter { l.isDownloaded($0) })
        case "recent": return ("what you played lately", l.recent)
        default:
            if id.hasPrefix("p:"), let p = l.playlists.first(where: { $0.id == id.dropFirst(2) }) { return (p.name, p.tracks) }
            if id.hasPrefix("x:"), let m = Mixes.shared.mix(String(id.dropFirst(2))) { return (m.title, m.songs) }
            if id.hasPrefix("m:"), let m = Kosher.shared.home?.mixes.first(where: { $0.title == id.dropFirst(2) }) {
                return (m.title, m.songs.filter { Kosher.shared.okSong($0) }.map { Kosher.track($0) })
            }
            return nil
        }
    }

    // Playing
    @discardableResult
    static func play(_ list: [Track], shuffle: Bool = false, what: String) throws -> String {
        try ready()
        let ok = list.filter { Kosher.shared.ok($0) }
        guard !ok.isEmpty else { throw ShirSiriError(list.isEmpty ? "There's nothing in \(what) yet." : "Nothing in \(what) passes the kosher filter.") }
        Player.shared.play(shuffle ? ok.shuffled() : ok)
        WidgetSync.shared.push()
        return ok.count == 1 ? "Playing \(ok[0].title) by \(ok[0].artistLine)." : (shuffle ? "Shuffling \(what)." : "Playing \(what).")
    }
    static func playCollection(_ id: String, shuffle: Bool) throws -> String {
        try ready()
        guard let c = songs(in: id) else { throw ShirSiriError("I couldn't find that playlist.") }
        return try play(c.songs, shuffle: shuffle, what: c.name)
    }
    static func playArtist(_ a: ArtistItem, shuffle: Bool) async throws -> String {
        try ready()
        guard Kosher.shared.ok(a) else { throw ShirSiriError("\(a.name) didn't pass the kosher filter.") }
        let page = try await Backend.shared.artist(a.id)
        return try play(page.songs, shuffle: shuffle, what: page.name.isEmpty ? a.name : page.name)
    }
    static func playAlbum(_ a: AlbumItem, shuffle: Bool) async throws -> String {
        try ready()
        guard Kosher.shared.ok(a) else { throw ShirSiriError("\(a.title) didn't pass the kosher filter.") }
        let page = try await Backend.shared.album(a.id)
        return try play(page.songs, shuffle: shuffle, what: page.title)
    }
    /// "Play …": your own playlists first, then an artist or album with exactly that name, then the best song.
    static func playSearch(_ q: String) async throws -> String {
        try ready()
        let n = norm(q)
        guard !n.isEmpty else { throw ShirSiriError("What should I play?") }
        if let c = collections().first(where: { norm($0.name) == n }) { return try playCollection(c.id, shuffle: false) }
        let r = try await Backend.shared.search(q, nil)
        if let a = r.artists.first(where: { norm($0.name) == n && Kosher.shared.ok($0) }) { return try await playArtist(a, shuffle: false) }
        if let a = r.albums.first(where: { norm($0.title) == n && Kosher.shared.ok($0) }) { return try await playAlbum(a, shuffle: false) }
        var song = r.songs.first { Kosher.shared.ok($0) }
        if song == nil { song = try await Backend.shared.search(q, "song").songs.first { Kosher.shared.ok($0) } }
        if let s = song { return try play([s], what: s.title) }
        if let a = r.artists.first(where: { Kosher.shared.ok($0) }) { return try await playArtist(a, shuffle: false) }
        throw ShirSiriError("I couldn't find anything kosher called \(q).")
    }
    static func radio() async throws -> String {
        let t = try playing()
        Player.shared.startSongRadio()
        return "Starting a radio from \(t.title)."
    }

    // Controls
    static func control(_ f: (Player) -> Void) throws {
        try ready()
        f(Player.shared)
        WidgetSync.shared.push()
    }
    static func resume() throws {
        try ready()
        if Player.shared.current == nil {
            guard !Library.shared.liked.isEmpty else { throw ShirSiriError("Nothing is playing. Say what to play.") }
            try play(Library.shared.liked, shuffle: true, what: "your liked songs")
        } else { Player.shared.resume() }
        WidgetSync.shared.push()
    }
    static func playing() throws -> Track {
        try ready()
        guard let t = Player.shared.current else { throw ShirSiriError("Nothing is playing in Shir.") }
        return t
    }

    // The song playing
    static func like(_ on: Bool) throws -> String {
        let t = try playing(), l = Library.shared
        if l.isLiked(t) == on { return on ? "\(t.title) is already in your liked songs." : "\(t.title) isn't in your liked songs." }
        l.toggleLike(t)
        WidgetSync.shared.push()
        return on ? "Added \(t.title) to your liked songs." : "Removed \(t.title) from your liked songs."
    }
    static func download() throws -> String {
        let t = try playing(), l = Library.shared
        if l.isDownloaded(t) { return "\(t.title) is already downloaded." }
        l.download(t)
        return "Downloading \(t.title)."
    }
    static func addPlaying(to id: String) throws -> String {
        let t = try playing(), l = Library.shared
        guard id.hasPrefix("p:"), let p = l.playlists.first(where: { $0.id == id.dropFirst(2) }) else {
            if id == "liked" { return try like(true) }
            throw ShirSiriError("You can only add songs to your own playlists.")
        }
        if p.tracks.contains(where: { $0.id == t.id }) { return "\(t.title) is already in \(p.name)." }
        l.add(t, to: p)
        return "Added \(t.title) to \(p.name)."
    }
    static func newPlaylist(_ name: String, addPlaying: Bool) throws -> PlaylistEntity {
        try ready()
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw ShirSiriError("The playlist needs a name.") }
        let p = Library.shared.newPlaylist(clean)
        if addPlaying, let t = Player.shared.current { Library.shared.add(t, to: p) }
        ShirShortcuts.updateAppShortcutParameters()
        return PlaylistEntity(id: "p:" + p.id, name: p.name, detail: "Playlist")
    }
    static func follow(_ a: ArtistItem?) throws -> String {
        try ready()
        var artist = a
        if artist == nil, let r = Player.shared.current?.artists.first(where: { !$0.id.isEmpty }) { artist = ArtistItem(id: r.id, name: r.name, thumb: "") }
        guard let x = artist else { throw ShirSiriError("Which artist?") }
        if Library.shared.isFollowing(x.id) { return "You already follow \(x.name)." }
        Library.shared.toggleFollow(x)
        ShirShortcuts.updateAppShortcutParameters()
        return "You're following \(x.name)."
    }

    // Opening
    static func openPlayer() { NotificationCenter.default.post(name: .init("shirOpenPlayer"), object: nil) }
    static func open(_ r: Route) {
        NotificationCenter.default.post(name: .init("shirClosePlayer"), object: nil)
        Nav.shared.open(r)
    }

    /// The widget and Control Center buttons.
    static func widget(_ a: ShirWidgetAction) async {
        guard (try? ready()) != nil else { return }
        let p = Player.shared
        switch a {
        case .toggle: if p.current == nil { try? resume() } else { p.toggle() }
        case .next: p.next()
        case .previous: p.previous()
        case .like: if let t = p.current { Library.shared.toggleLike(t) }
        case .liked: _ = try? playCollection("liked", shuffle: false)
        case .shuffleLiked: _ = try? playCollection("liked", shuffle: true)
        case .downloads: _ = try? playCollection("downloads", shuffle: false)
        case .recent: _ = try? playCollection("recent", shuffle: false)
        }
        WidgetSync.shared.push()
    }
}

// MARK: - Keeping the widgets up to date

@MainActor final class WidgetSync {
    static let shared = WidgetSync()
    private var subs = Set<AnyCancellable>()
    private var last: ShirNowState?
    private var namesKey = ""

    func start() {
        ShirWidgetBridge.handler = { a in await ShirSiri.widget(a) }
        Player.shared.objectWillChange.map { _ in () }
            .merge(with: Library.shared.objectWillChange.map { _ in () }, Account.shared.objectWillChange.map { _ in () }, Mixes.shared.objectWillChange.map { _ in () })
            .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
            .sink { [weak self] in self?.push() }
            .store(in: &subs)
        push()
    }

    func push() {
        let p = Player.shared, acct = Account.shared
        var s = ShirNowState()
        s.signedIn = acct.signedIn && acct.emailVerified
        if s.signedIn, let t = p.current {
            s.songId = t.id; s.title = t.title; s.artist = t.artistLine
            s.liked = Library.shared.isLiked(t); s.playing = p.isPlaying || p.loading
            s.artId = last?.artId ?? ""
        }
        // Siri learns the names of your playlists and the artists you follow, so "Play <name> in Shir" works.
        let names = (Library.shared.playlists.map(\.name) + Library.shared.followed.map(\.id) + Mixes.shared.all.map(\.title)).joined(separator: "|")
        if names != namesKey { namesKey = names; ShirShortcuts.updateAppShortcutParameters() }
        guard s != last else { return }
        let newSong = s.songId != last?.songId
        last = s
        ShirShared.write(s)
        WidgetCenter.shared.reloadAllTimelines()
        if newSong, let t = p.current, s.artId != t.id { saveArt(t) }
    }

    /// A small copy of the cover for the widget (it can't load pictures from the internet itself).
    private func saveArt(_ t: Track) {
        guard let file = ShirShared.artURL, let u = artURL(t.art, 300) else { return }
        Task {
            guard let img = await ImageStore.shared.load(u) else { return }
            let side: CGFloat = 300, w = img.size.width, h = img.size.height
            guard w > 0, h > 0 else { return }
            let scale = max(side / w, side / h)
            let f = UIGraphicsImageRendererFormat(); f.scale = 1
            let square = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: f).image { _ in
                img.draw(in: CGRect(x: (side - w * scale) / 2, y: (side - h * scale) / 2, width: w * scale, height: h * scale))
            }
            guard Player.shared.current?.id == t.id, let d = square.jpegData(compressionQuality: 0.8) else { return }
            try? d.write(to: file, options: .atomic)
            guard var s = last, s.songId == t.id else { return }
            s.artId = t.id; last = s
            ShirShared.write(s)
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
}
