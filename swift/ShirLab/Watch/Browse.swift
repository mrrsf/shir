import SwiftUI
import WatchKit

/// Home: search, what you played last, your music. One screen, the same words as on the iPhone.
struct HomePage: View {
    @ObservedObject var cloud = Cloud.shared
    @ObservedObject var watch = Watch.shared
    @ObservedObject var phone = Phone.shared
    @ObservedObject var nav = Nav.shared
    @State private var query = ""
    var body: some View {
        List {
            if cloud.signedIn {
                TextField("Search", text: $query).submitLabel(.search)
                    .onSubmit { let q = query.trimmingCharacters(in: .whitespaces); if !q.isEmpty { nav.path.append(.search(q)); query = "" } }
                if cloud.offline { Text("No connection. Your downloads still play.").font(.footnote).foregroundStyle(.orange).listRowBackground(Color.clear) }
                if cloud.recent.count >= 4 {
                    Section("Play again") { again.listRowBackground(Color.clear).listRowInsets(EdgeInsets()) }
                }
            }
            Section("Your music") {
                if cloud.signedIn {
                    go(.list("Liked Songs", cloud.liked)) { Line(icon: "heart.fill", tint: .pink, title: "Liked Songs", sub: count(cloud.liked.count)) }
                    go(.playlists) { Line(icon: "music.note.list", tint: .blue, title: "Playlists", sub: cloud.playlists.count == 1 ? "1 playlist" : "\(cloud.playlists.count) playlists") }
                    go(.artists) { Line(icon: "music.mic", tint: .purple, title: "Artists", sub: "\(cloud.artists.count) followed") }
                    go(.list("Recently played", cloud.recent)) { Line(icon: "clock.fill", tint: .orange, title: "Recently played", sub: count(cloud.recent.count)) }
                }
                go(.saved) { Line(icon: "arrow.down", tint: green, title: "Downloads", sub: watch.downloading.isEmpty ? count(watch.saved.count) : "Downloading \(watch.downloading.count)…") }
            }
            if phone.signedIn == true { Section { go(.phone) { Line(icon: "iphone", tint: .gray, title: "Play on iPhone", sub: phone.reachable ? "Connected" : "Not connected") } } }
            if !cloud.signedIn { Text("Open Shir on your iPhone once, signed in, to search and stream here.").font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear) }
        }
        .navigationTitle("Shir").playerButton()
        .refreshable { await cloud.syncLibrary() }
        .task { await cloud.syncLibrary() }
    }
    func go(_ d: Dest, @ViewBuilder _ l: () -> Line) -> some View { NavigationLink(value: d, label: l) }
    var again: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
            ForEach(Array(cloud.recent.prefix(4).enumerated()), id: \.element.id) { i, s in
                Button { WKInterfaceDevice.current().play(.click); watch.shuffle = false; watch.play(cloud.recent, at: i); nav.player = true } label: {
                    HStack(spacing: 5) {
                        Cover(url: s.art, size: 28)
                        Text(s.title).font(.system(size: 11, weight: .semibold)).lineLimit(2).minimumScaleFactor(0.75).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }.padding(3).background(.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }.buttonStyle(.plain)
            }
        }
    }
}

/// Search results: songs, albums and artists, all through the kosher filter.
struct SearchResultsPage: View {
    let query: String
    @State private var r: WSearch?
    @State private var failed = false
    var body: some View {
        List {
            if let r {
                if r.songs.isEmpty && r.albums.isEmpty && r.artists.isEmpty { Text("Nothing kosher found").foregroundStyle(.secondary) }
                if !r.artists.isEmpty {
                    Section("Artists") {
                        ForEach(r.artists.prefix(4)) { a in
                            NavigationLink(value: Dest.artist(a.id, a.name)) { HStack(spacing: 9) { Cover(url: Cloud.art(a.thumb), size: 36, round: true); Text(a.name).font(.system(size: 15, weight: .semibold)).lineLimit(1) } }
                        }
                    }
                }
                if !r.songs.isEmpty {
                    Section("Songs") { SongButtons(songs: r.songs.map(\.song)) }
                }
                if !r.albums.isEmpty {
                    Section("Albums") { ForEach(r.albums.prefix(10)) { a in AlbumRow(a: a) } }
                }
            } else if failed {
                VStack(spacing: 8) { Text("Couldn't search").foregroundStyle(.secondary); Button("Try again") { Task { await load() } } }.listRowBackground(Color.clear)
            } else { ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear) }
        }
        .navigationTitle(query)
        .task { if r == nil { await load() } }
    }
    func load() async { failed = false; do { r = try await Cloud.shared.search(query) } catch { failed = true } }
}

struct AlbumRow: View {
    let a: WAlbum
    var body: some View {
        NavigationLink(value: Dest.album(a.id, a.title)) {
            HStack(spacing: 9) {
                Cover(url: Cloud.art(a.thumb), size: 38)
                VStack(alignment: .leading, spacing: 1) {
                    Text(a.title).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                    Text([a.artists.map(\.name).joined(separator: ", "), a.year ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }
}

/// Song rows, the same everywhere: tap to play it (and the rest of the list after it), the dots for everything else.
struct SongButtons: View {
    let songs: [Song]
    @ObservedObject var watch = Watch.shared
    var body: some View {
        ForEach(Array(songs.enumerated()), id: \.element.id) { i, s in
            HStack(spacing: 4) {
                Button { WKInterfaceDevice.current().play(.click); watch.shuffle = false; watch.play(songs, at: i); Nav.shared.player = true } label: {
                    HStack(spacing: 4) {
                        SongRow(s: s, on: watch.here && watch.current?.id == s.id)
                        Spacer(minLength: 0)
                        if watch.has(s.id) { Image(systemName: "arrow.down.circle.fill").font(.system(size: 11)).foregroundStyle(green).accessibilityLabel("Downloaded") }
                        else if watch.isDownloading(s.id) { ProgressView().frame(width: 13, height: 13) }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                Button { Nav.shared.actions = s } label: { Image(systemName: "ellipsis").font(.system(size: 15, weight: .bold)).foregroundStyle(.secondary).frame(width: 24, height: 40).contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityLabel("More for \(s.title)")
            }
        }
    }
}

/// Play, Shuffle and Download at the top of a list, with their names.
struct ListActions: View {
    let songs: [Song]
    @ObservedObject var watch = Watch.shared
    var body: some View {
        HStack(spacing: 6) {
            one("play.fill", "Play", .black, green) { watch.shuffle = false; watch.play(songs, at: 0); Nav.shared.player = true }
            one("shuffle", "Shuffle", .white, .white.opacity(0.16)) { watch.shuffle = true; watch.play(songs.shuffled(), at: 0); Nav.shared.player = true }
            let missing = songs.filter { !watch.has($0.id) }, busy = songs.filter { watch.isDownloading($0.id) }.count
            if Cloud.shared.signedIn {
                one(missing.isEmpty ? "checkmark" : "arrow.down", missing.isEmpty ? "Saved" : busy > 0 ? "\(busy) left" : "Save", missing.isEmpty ? green : .white, .white.opacity(0.16)) { watch.download(missing) }.disabled(missing.isEmpty || busy > 0)
            }
        }.listRowBackground(Color.clear).listRowInsets(EdgeInsets())
    }
    func one(_ icon: String, _ name: String, _ ink: Color, _ back: Color, _ go: @escaping () -> Void) -> some View {
        Button { WKInterfaceDevice.current().play(.click); go() } label: {
            VStack(spacing: 2) { Image(systemName: icon).font(.system(size: 15, weight: .bold)).frame(height: 17); Text(name).font(.system(size: 11, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8) }
                .foregroundStyle(ink).frame(maxWidth: .infinity, minHeight: 44).background(back, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }.buttonStyle(.plain)
    }
}

struct ListPage: View {
    let title: String; let songs: [Song]
    var body: some View {
        List {
            if songs.isEmpty { Text("Nothing here yet").foregroundStyle(.secondary) }
            else { ListActions(songs: songs); SongButtons(songs: songs) }
        }.navigationTitle(title)
    }
}

struct AlbumPage: View {
    let id: String; let title: String
    @State private var p: WAlbumPage?
    @State private var failed = false
    var body: some View {
        List {
            if let p {
                VStack(spacing: 4) {
                    Cover(url: Cloud.art(p.thumb, 400), size: 110)
                    Text(p.title).font(.system(size: 15, weight: .bold)).multilineTextAlignment(.center).lineLimit(3)
                    Text([p.artists.map(\.name).joined(separator: ", "), p.year].filter { !$0.isEmpty }.joined(separator: " · ")).font(.system(size: 12)).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity).listRowBackground(Color.clear)
                let songs = p.songs.map(\.song)
                if songs.isEmpty { Text("No kosher songs on this album").foregroundStyle(.secondary) }
                else { ListActions(songs: songs); SongButtons(songs: songs) }
                if let a = p.artists.first, let aid = a.id, !aid.isEmpty {
                    NavigationLink(value: Dest.artist(aid, a.name)) { Label("Go to \(a.name)", systemImage: "person") }
                }
            } else if failed { Button("Try again") { Task { await load() } } }
            else { ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear) }
        }
        .navigationTitle(title)
        .task { if p == nil { await load() } }
    }
    func load() async { failed = false; do { p = try await Cloud.shared.album(id) } catch { failed = true } }
}

struct ArtistPage: View {
    let id: String; let name: String
    @State private var p: WArtistPage?
    @State private var failed = false
    var body: some View {
        List {
            if let p {
                VStack(spacing: 4) {
                    Cover(url: Cloud.art(p.thumb, 400), size: 96, round: true)
                    Text(p.name).font(.system(size: 17, weight: .bold)).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity).listRowBackground(Color.clear)
                let songs = p.songs.map(\.song)
                if !songs.isEmpty {
                    ListActions(songs: songs)
                    Section("Popular") { SongButtons(songs: Array(songs.prefix(10))) }
                }
                if !p.albums.isEmpty { Section("Albums") { ForEach(p.albums) { AlbumRow(a: $0) } } }
            } else if failed { Button("Try again") { Task { await load() } } }
            else { ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear) }
        }
        .navigationTitle(name)
        .task { if p == nil { await load() } }
    }
    func load() async { failed = false; do { p = try await Cloud.shared.artist(id) } catch { failed = true } }
}

struct PlaylistsPage: View {
    @ObservedObject var cloud = Cloud.shared
    var body: some View {
        List {
            if cloud.playlists.isEmpty { Text("Playlists you make on your iPhone show here.").font(.footnote).foregroundStyle(.secondary) }
            ForEach(cloud.playlists, id: \.id) { p in NavigationLink(value: Dest.list(p.name, p.songs)) { Line(art: p.songs.first?.art ?? "", title: p.name, sub: count(p.songs.count)) } }
        }.navigationTitle("Playlists")
    }
}
struct ArtistsPage: View {
    @ObservedObject var cloud = Cloud.shared
    var body: some View {
        List {
            if cloud.artists.isEmpty { Text("Artists you follow on your iPhone show here.").font(.footnote).foregroundStyle(.secondary) }
            ForEach(cloud.artists) { a in NavigationLink(value: Dest.artist(a.id, a.name)) { Line(art: Cloud.art(a.thumb), title: a.name, round: true) } }
        }.navigationTitle("Artists")
    }
}
/// Songs kept on the Watch: play anywhere, with no connection.
struct SavedPage: View {
    @ObservedObject var watch = Watch.shared
    @State private var sure = false
    var body: some View {
        List {
            if !watch.downloading.isEmpty { HStack { ProgressView().frame(width: 18, height: 18); Text("Downloading \(watch.downloading.count)…") }.font(.footnote).listRowBackground(Color.clear) }
            if watch.saved.isEmpty { Text("Tap Save on any list, or the dots next to a song. Saved songs play with no connection.").font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear) }
            else {
                ListActions(songs: watch.saved); SongButtons(songs: watch.saved)
                Section {
                    Text(ByteCountFormatter.string(fromByteCount: watch.savedBytes, countStyle: .file) + " used").font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear)
                    Button("Remove all", role: .destructive) { sure = true }
                }
            }
        }
        .navigationTitle("Downloads")
        .confirmationDialog("Remove all downloads from this Watch?", isPresented: $sure) { Button("Remove all", role: .destructive) { watch.removeAll() } }
    }
}
