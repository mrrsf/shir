import AVFoundation
import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

/// Your own song files, for music YouTube Music doesn't have. They become ordinary downloads: the sound stays on this
/// phone and is never uploaded. Names come from the file's own details, and the kosher filter judges them like any song.
/// IDs: "own-<album>-<track number>-<title>"; album "MPREown-<album>", so the app treats it as a real album.
@MainActor final class OwnSongs: ObservableObject {
    static let shared = OwnSongs()
    @Published private(set) var working = false
    @Published private(set) var note: String?
    @Published private(set) var refused: [String] = []

    nonisolated static func isOwn(_ songId: String) -> Bool { songId.hasPrefix("own-") }
    nonisolated static func isOwn(album id: String) -> Bool { id.hasPrefix("MPREown-") }
    nonisolated private static let covers: URL = {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("OwnCovers", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    /// Covers are saved by name, because the app's folder moves with every update.
    nonisolated static func cover(_ url: URL) -> URL? { url.scheme == "shirown" ? url.host.map { covers.appendingPathComponent($0) } : nil }

    /// The albums these songs make, for search and the singers' pages.
    var albums: [Uploads.Album] {
        var order: [String] = [], by: [String: [Track]] = [:]
        for t in Library.shared.downloads where Self.isOwn(t.id) { if let a = t.album { if by[a.id] == nil { order.append(a.id) }; by[a.id, default: []].append(t) } }
        return order.map { id in
            let l = by[id]!.sorted { $0.id < $1.id }, a = Library.shared.albums.first { $0.id == id }
            // The album's singer: known, else whoever is on every song.
            let who = l[0].artists.filter { x in l.allSatisfy { $0.artists.contains { $0.name == x.name } } }
            return Uploads.Album(id: id, title: l[0].album?.name ?? "", artists: a?.artists ?? (who.isEmpty ? Array(l[0].artists.prefix(1)) : who), year: a?.year ?? "",
                                 kind: l.count <= 3 ? "Single" : l.count <= 6 ? "EP" : "Album", thumb: l[0].thumb,
                                 songs: l.map { Uploads.Song(id: $0.id, title: $0.title, artists: $0.artists, duration: $0.duration, size: 0) })
        }
    }
    /// The album's page, from the songs on this phone.
    func page(_ id: String) -> AlbumPage? {
        let l = Library.shared.downloads.filter { $0.album?.id == id }.sorted { $0.id < $1.id }
        guard let t = l.first else { return nil }
        let a = Library.shared.albums.first { $0.id == id }
        return AlbumPage(title: t.album?.name ?? "", artists: a?.artists ?? Array(t.artists.prefix(1)), year: a?.year ?? "", thumb: t.thumb, songs: l)
    }

    func add(_ files: [URL]) {
        guard !working else { return }
        working = true; refused = []; note = nil
        Task {
            var added = 0
            for (i, f) in files.enumerated() {
                note = "Adding song \(i + 1) of \(files.count)…"
                do { try await one(f); added += 1 } catch {
                    let why = (error as? Problem)?.why ?? "couldn't be read"
                    refused.append(f.deletingPathExtension().lastPathComponent + ": " + why)
                    Backend.shared.addLog("own songs: \(why)")
                }
            }
            note = added == 0 ? "No songs were added." : added == 1 ? "1 song is in Your Library." : "\(added) songs are in Your Library."
            working = false
            if added > 0 { Kosher.shared.uploadsChanged() }
        }
    }

    private struct Problem: Error { var why: String }
    struct Info { var title = "", artist = "", albumArtist = "", album = "", year = "", track = 0, seconds = 0, art: Data? }

    private func one(_ url: URL) async throws {
        let open = url.startAccessingSecurityScopedResource(); defer { if open { url.stopAccessingSecurityScopedResource() } }
        // A copy first: a file in iCloud or OneDrive can go away while it's being read.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(url.pathExtension)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try await Task.detached {
            var err: NSError?, failed: Error?
            NSFileCoordinator().coordinate(readingItemAt: url, error: &err) { u in do { try FileManager.default.copyItem(at: u, to: tmp) } catch { failed = error } }
            if let e = err ?? failed { throw e }
        }.value
        let asset = AVURLAsset(url: tmp), m = try await Self.info(asset)
        guard !m.title.isEmpty, !m.artist.isEmpty else { throw Problem(why: "the file doesn't say its title and singer") }
        let singers = Self.names(m.artist, title: m.title).map { ArtistRef(name: $0, id: "") }
        let albumName = m.album.isEmpty ? m.title : m.album, lead = m.albumArtist.isEmpty ? singers[0].name : m.albumArtist
        let key = Self.hash(lead + "|" + albumName), albumId = "MPREown-" + key
        let id = "own-\(key)-\(String(format: "%04d", m.track))-\(Self.hash(m.title))"
        var t = Track(id: id, title: m.title, artists: singers, album: AlbumRef(id: albumId, name: albumName), thumb: "", duration: m.seconds, videoType: "song")
        guard Kosher.shared.ok(t) else { throw Problem(why: "a singer on it isn't on Shir's kosher list, or it has no singing") }
        if let art = m.art { let n = key + ".jpg"; try? art.write(to: Self.covers.appendingPathComponent(n), options: .atomic); t.thumb = "shirown://" + n }
        let lib = Library.shared, dest = lib.fileURL(id)
        if !lib.hasAudio(id) {
            // Every song in Shir is an m4a file, so everything else (Sing, the Watch) works with these too.
            guard let x = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else { throw Problem(why: "this kind of file can't be used") }
            let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
            x.outputURL = out; x.outputFileType = .m4a
            await x.export()
            guard x.status == .completed else { try? FileManager.default.removeItem(at: out); throw Problem(why: "this kind of file can't be used") }
            try FileManager.default.moveItem(at: out, to: dest)
        }
        lib.downloads.removeAll { $0.id == id }; lib.downloads.insert(t, at: 0)
        if !lib.albums.contains(where: { $0.id == albumId }) {
            lib.albums.insert(AlbumItem(id: albumId, title: albumName, artists: [ArtistRef(name: lead, id: "")], year: m.year.isEmpty ? nil : m.year, thumb: t.thumb), at: 0)
        }
    }

    private static func info(_ a: AVURLAsset) async throws -> Info {
        var m = Info()
        guard !(try await a.loadTracks(withMediaType: .audio)).isEmpty else { throw Problem(why: "there's no sound in it") }
        m.seconds = Int(CMTimeGetSeconds(try await a.load(.duration)).rounded())
        for f in try await a.load(.availableMetadataFormats) {
            for i in try await a.loadMetadata(for: f) {
                let s = ((try? await i.load(.stringValue)) ?? nil)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                switch i.commonKey {
                case .commonKeyTitle: if m.title.isEmpty { m.title = s }
                case .commonKeyArtist: if m.artist.isEmpty { m.artist = s }
                case .commonKeyAlbumName: if m.album.isEmpty { m.album = s }
                case .commonKeyArtwork: if m.art == nil { m.art = (try? await i.load(.dataValue)) ?? nil }
                default: break
                }
                switch i.identifier {
                case .id3MetadataBand, .iTunesMetadataAlbumArtist: m.albumArtist = s
                case .id3MetadataTrackNumber: m.track = Int(s.prefix { $0.isNumber }) ?? 0
                case .iTunesMetadataTrackNumber: if let d = (try? await i.load(.dataValue)) ?? nil, d.count >= 4 { m.track = Int(d[d.startIndex + 2]) << 8 + Int(d[d.startIndex + 3]) }
                case .id3MetadataRecordingTime, .id3MetadataYear, .iTunesMetadataReleaseDate: if s.count >= 4 { m.year = String(s.prefix(4)) }
                default: break
                }
            }
        }
        return m
    }
    /// Everyone credited, guests in the title included, so the filter sees every singer.
    private static func names(_ artist: String, title: String) -> [String] {
        func split(_ s: String) -> [String] {
            let w = Kosher.shared.whitelist
            return s.components(separatedBy: ";").flatMap { p -> [String] in
                let p = p.trimmingCharacters(in: .whitespaces)
                if w.artistsAllowed([p]) { return [p] }
                return p.replacingOccurrences(of: " & ", with: ",").components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            }.filter { !$0.isEmpty }
        }
        var l = split(artist)
        if let r = title.range(of: #"[\(\[](feat\.?|ft\.?|with)\s+[^\)\]]+"#, options: [.regularExpression, .caseInsensitive]) {
            let guests = title[r].dropFirst().split(separator: " ", maxSplits: 1).last.map(String.init) ?? ""
            for g in split(guests) where !l.contains(where: { $0.lowercased() == g.lowercased() }) { l.append(g) }
        }
        return l
    }
    private static func hash(_ s: String) -> String { SHA256.hash(data: Data(s.lowercased().utf8)).prefix(6).map { String(format: "%02x", $0) }.joined() }
}

struct OwnSongsView: View {
    @ObservedObject private var own = OwnSongs.shared
    @LabState private var picking = false
    @Environment(\.openURL) private var openURL
    var body: some View {
        Form {
            Section(footer: Text("Opens Shir Admin, where you upload it. It then shows in search and on the singer's page on every phone with Shir.")) {
                Button { openURL(URL(string: "shiradmin://music")!) { ok in if !ok { openURL(URL(string: "https://admin.shir.invalid/app.html")!) } } } label: { Label("Add for Everyone", systemImage: "person.2.fill") }
            }
            Section(footer: Text("Nobody else gets these. They show in search, on the singer's page, in Your Library and in playlists from Spotify on this phone. Pick all the songs of an album together. Removing the download removes the song.")) {
                Button { picking = true } label: { Label("Add Only on This Phone", systemImage: "iphone") }.disabled(own.working)
            }
            if let n = own.note { Section { HStack(spacing: 10) { if own.working { ProgressView() }; Text(n) } } }
            if !own.refused.isEmpty { Section(header: Text("Not added")) { ForEach(own.refused, id: \.self) { Text($0).font(.subheadline) } } }
        }
        .scrollContentBackground(.hidden).background(Theme.shared.surface)
        .contentMargins(.bottom, 110, for: .scrollContent)
        .navigationTitle("Add Songs")
        .fileImporter(isPresented: $picking, allowedContentTypes: [.audio], allowsMultipleSelection: true) { r in if case let .success(u) = r { own.add(u) } }
    }
}
