#if canImport(MediaIntents)
import AppIntents
import Foundation
import MediaIntents

// iOS 27's own way into the row of covers above the player when nothing is playing (Lock Screen, Control Center): the app
// hands over up to a dozen things as "relevant entities" for .audio(.nowPlaying), and iOS plays a tapped one through playAudio.
// Suggestions.swift decides what they are and plays them; the older way (INPlayMediaIntent) stays next to this one.
// The shapes below (names and types) are set by Apple's .audio schemas.

@available(iOS 27.0, *) @AppEntity(schema: .audio.artist)
struct ShirArtistTile {
    static let defaultQuery = ShirFindArtist()
    let id: String
    var name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
    init(id: String, name: String) { self.id = id; self.name = name }
    struct ShirFindArtist: EntityStringQuery {
        func entities(for ids: [String]) async throws -> [ShirArtistTile] { [] }
        func entities(matching s: String) async throws -> [ShirArtistTile] { [] }
    }
}

@available(iOS 27.0, *) @AppEntity(schema: .audio.song)
struct ShirSongTile {
    static let defaultQuery = ShirFindSong()
    let id: String
    var title: String
    var artistName: String
    var artists: [ShirArtistTile]
    var albumTitle: String?
    var album: ShirAlbumTile?
    var composerName: String?
    var composers: [ShirArtistTile]
    var internationalStandardRecordingCode: String?
    var picture: Data?
    var displayRepresentation: DisplayRepresentation { tile(title, artistName, picture) }
    init(_ p: Suggestions.Pick, _ d: Data?) {
        id = p.id; picture = d; title = p.title; artistName = p.artist; artists = []; composers = []
        albumTitle = p.song?.album?.name; album = nil; composerName = nil; internationalStandardRecordingCode = nil
    }
    struct ShirFindSong: EntityStringQuery {
        func entities(for ids: [String]) async throws -> [ShirSongTile] { await Suggestions.shared.tiles(ids).map { ShirSongTile($0, $1) } }
        func entities(matching s: String) async throws -> [ShirSongTile] { await Suggestions.shared.search(s).filter { $0.song != nil }.map { ShirSongTile($0, nil) } }
    }
}

@available(iOS 27.0, *) @AppEntity(schema: .audio.album)
struct ShirAlbumTile {
    static let defaultQuery = ShirFindAlbum()
    let id: String
    var title: String
    var artistName: String
    var artists: [ShirArtistTile]
    var universalProductCode: String?
    var picture: Data?
    var displayRepresentation: DisplayRepresentation { tile(title, artistName, picture) }
    init(_ p: Suggestions.Pick, _ d: Data?) { id = p.id; picture = d; title = p.title; artistName = p.artist; artists = []; universalProductCode = nil }
    struct ShirFindAlbum: EntityStringQuery {
        func entities(for ids: [String]) async throws -> [ShirAlbumTile] { await Suggestions.shared.tiles(ids).map { ShirAlbumTile($0, $1) } }
        func entities(matching s: String) async throws -> [ShirAlbumTile] { await Suggestions.shared.search(s).filter { $0.album != nil }.map { ShirAlbumTile($0, nil) } }
    }
}

/// Playlists, mixes, stations and Liked Songs.
@available(iOS 27.0, *) @AppEntity(schema: .audio.playlist)
struct ShirListTile {
    static let defaultQuery = ShirFindList()
    let id: String
    var title: String
    var owner: ShirListOwner?
    var createdByMe: Bool?
    var curatedForMe: Bool?
    var picture: Data?
    var displayRepresentation: DisplayRepresentation { tile(title, "", picture) }
    init(_ p: Suggestions.Pick, _ d: Data?) {
        id = p.id; picture = d; title = p.title; owner = nil
        createdByMe = p.list.map { $0.kind == "playlist" || $0.kind == "liked" }; curatedForMe = p.list.map { $0.kind == "mix" || $0.kind == "station" }
    }
    struct ShirFindList: EntityStringQuery {
        func entities(for ids: [String]) async throws -> [ShirListTile] { await Suggestions.shared.tiles(ids).map { ShirListTile($0, $1) } }
        func entities(matching s: String) async throws -> [ShirListTile] { await Suggestions.shared.current().filter { $0.list != nil && $0.title.localizedStandardContains(s) }.map { ShirListTile($0, nil) } }
    }
}

@available(iOS 27.0, *) @UnionValue enum ShirListOwner: Sendable { case curator(String), person(IntentPerson) }

/// The picture itself, never a link: iOS leaves out tiles whose picture it would have to fetch.
@available(iOS 27.0, *) private func tile(_ title: String, _ under: String, _ d: Data?) -> DisplayRepresentation {
    let image = d.map { DisplayRepresentation.Image(data: $0) }
    return under.isEmpty ? DisplayRepresentation(title: "\(title)", image: image) : DisplayRepresentation(title: "\(title)", subtitle: "\(under)", image: image)
}

@available(iOS 27.0, *) @UnionValue enum ShirAudio: Sendable {
    case song(ShirSongTile), album(ShirAlbumTile), playlist(ShirListTile)
    var tileID: String { switch self { case let .song(x): x.id; case let .album(x): x.id; case let .playlist(x): x.id } }
}

@available(iOS 27.0, *) @AppEnum(schema: .audio.playbackAttributes) enum ShirPlayback: String {
    case shuffle, `repeat`
    static let caseDisplayRepresentations: [ShirPlayback: DisplayRepresentation] = [.shuffle: "Shuffle", .repeat: "Repeat"]
}
@available(iOS 27.0, *) @AppEnum(schema: .audio.queueInsertionLocation) enum ShirQueuePlace: String {
    case next, tail
    static let caseDisplayRepresentations: [ShirQueuePlace: DisplayRepresentation] = [.next: "Play Next", .tail: "Play Last"]
}
@available(iOS 27.0, *) @AppEntity(schema: .audio.warmupAudioQueueResult) struct ShirWarmup: TransientAppEntity {
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "Shir") }
}

/// What a tap on a tile runs, and what Siri runs for "Play … in Shir".
@available(iOS 27.0, *) @AppIntent(schema: .audio.playAudio)
struct ShirPlayAudio: AudioPlaybackIntent {
    var audioEntity: ShirAudio
    var playbackAttributes: Set<ShirPlayback>
    var warmupAudioQueueResult: ShirWarmup?
    var queueLocation: ShirQueuePlace?
    @MainActor func perform() async throws -> some IntentResult {
        let ok = await Suggestions.shared.play(tile: audioEntity.tileID, next: queueLocation == .next, last: queueLocation == .tail, shuffled: playbackAttributes.contains(.shuffle))
        guard ok else { throw ShirCantPlay.gone }
        return .result()
    }
}
enum ShirCantPlay: Error, CustomLocalizedStringResourceConvertible {
    case gone
    var localizedStringResource: LocalizedStringResource { "Shir can't play that right now. Open Shir and try again." }
}

/// Siri, looking for something by name.
@available(iOS 27.0, *) struct ShirAudioSearch: IntentValueQuery {
    func values(for input: AudioSearch) async throws -> [ShirAudio] {
        let picks: [Suggestions.Pick]
        switch input.criteria {
        case let .searchQuery(q): picks = await Suggestions.shared.search(q)
        case .unspecified: picks = await Suggestions.shared.current()
        default: picks = []
        }
        return picks.map { $0.audio(nil) }
    }
}

@available(iOS 27.0, *) extension Suggestions.Pick {
    func audio(_ d: Data?) -> ShirAudio { song != nil ? .song(ShirSongTile(self, d)) : album != nil ? .album(ShirAlbumTile(self, d)) : .playlist(ShirListTile(self, d)) }
    func entity(_ d: Data?) -> any AppEntity { if song != nil { ShirSongTile(self, d) } else if album != nil { ShirAlbumTile(self, d) } else { ShirListTile(self, d) } }
}

@available(iOS 27.0, *) enum AudioTiles {
    /// Replaces the ones given before. iOS shows the row only when it has at least four things for it, from all apps together.
    static func give(_ l: [any AppEntity]) async throws { try await RelevantEntities.shared.updateEntities(l, for: .audio(.nowPlaying)) }
    static func clear() async { try? await RelevantEntities.shared.removeAllEntities(for: .audio(.nowPlaying)) }
}
#endif
