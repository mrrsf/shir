import SwiftUI
import WatchKit

/// The Watch's own Home: search (type, dictate or scribble), your synced library, songs on the Watch, and the iPhone.
struct HomePage: View {
    let openPlayer: () -> Void
    @ObservedObject var cloud = Cloud.shared
    @ObservedObject var watch = Watch.shared
    @ObservedObject var phone = Phone.shared
    @State private var query = ""
    @State private var path = NavigationPath()
    var body: some View {
        NavigationStack(path: $path) {
            List {
                if cloud.signedIn {
                    TextField("Search", text: $query)
                        .submitLabel(.search)
                        .onSubmit { let q = query.trimmingCharacters(in: .whitespaces); if !q.isEmpty { path.append(Dest.search(q)); query = "" } }
                }
                if let s = watch.here ? watch.current : phone.state.song {
                    Button(action: openPlayer) {
                        HStack(spacing: 9) {
                            Cover(url: s.art, size: 38)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Now playing").font(.system(size: 11, weight: .semibold)).foregroundStyle(green)
                                Text(s.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                                Text(watch.here ? "On this Watch" : "On your iPhone").font(.system(size: 12)).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section("Your Library") {
                    if cloud.signedIn {
                        row("heart.fill", .pink, "Liked Songs", count(cloud.liked.count)) { path.append(Dest.list("Liked Songs", cloud.liked)) }
                        row("clock.fill", .orange, "Recently played", count(cloud.recent.count)) { path.append(Dest.list("Recently played", cloud.recent)) }
                        ForEach(cloud.playlists, id: \.id) { p in
                            Button { path.append(Dest.list(p.name, p.songs)) } label: {
                                item(AnyView(Cover(url: p.songs.first?.art ?? "", size: 36)), p.name, count(p.songs.count))
                            }
                        }
                        if !cloud.artists.isEmpty {
                            row("music.mic", .purple, "Artists", "\(cloud.artists.count) followed") { path.append(Dest.artists) }
                        }
                    }
                    row("applewatch", green, "On this Watch", watch.downloading.isEmpty ? count(watch.saved.count) + " · " + bytes(watch.savedBytes) : "Downloading \(watch.downloading.count)…") { path.append(Dest.saved) }
                }
                if phone.signedIn == true {
                    Section("iPhone") {
                        row("iphone", .blue, "Control iPhone", phone.reachable ? "Play and pick songs on your iPhone" : "Open Shir on your iPhone") { path.append(Dest.phone) }
                    }
                }
                if !cloud.signedIn {
                    Text("Open Shir on your iPhone once (signed in) to stream, search and download on your Watch without it.")
                        .font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear)
                } else if cloud.offline {
                    Text("Can't reach Shir right now. Songs on this Watch still play.").font(.footnote).foregroundStyle(.orange).listRowBackground(Color.clear)
                }
            }
            .navigationTitle("Shir")
            .navigationDestination(for: Dest.self) { d in
                switch d {
                case let .search(q): SearchResultsPage(query: q, openPlayer: openPlayer)
                case let .list(t, songs): ListPage(title: t, songs: songs, openPlayer: openPlayer)
                case let .album(id, t): AlbumPage(id: id, title: t, openPlayer: openPlayer)
                case let .artist(id, n): ArtistPage(id: id, name: n, openPlayer: openPlayer)
                case .artists: ArtistsPage()
                case .saved: SavedPage(openPlayer: openPlayer)
                case .phone: LibraryPage(openPlayer: openPlayer)
                }
            }
            .refreshable { await cloud.syncLibrary() }
        }
        .task { await cloud.syncLibrary() }
    }
    func row(_ icon: String, _ tint: Color, _ t: String, _ s: String, _ go: @escaping () -> Void) -> some View {
        Button(action: go) {
            item(AnyView(Image(systemName: icon).font(.system(size: 17)).foregroundStyle(.white).frame(width: 36, height: 36).background(tint.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))), t, s)
        }
    }
    func item(_ pic: AnyView, _ t: String, _ s: String) -> some View {
        HStack(spacing: 9) {
            pic
            VStack(alignment: .leading, spacing: 1) { Text(t).font(.system(size: 15, weight: .semibold)).lineLimit(1); Text(s).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1) }
        }
    }
    func count(_ n: Int) -> String { n == 0 ? "No songs yet" : n == 1 ? "1 song" : "\(n) songs" }
    func bytes(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
}

enum Dest: Hashable {
    case search(String), list(String, [Song]), album(String, String), artist(String, String), artists, saved, phone
}

/// Search results: songs, albums and artists, all through the kosher filter.
struct SearchResultsPage: View {
    let query: String; let openPlayer: () -> Void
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
                    Section("Songs") { SongButtons(songs: r.songs.map(\.song), openPlayer: openPlayer) }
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

/// Song rows that play on the Watch (and the rest of the list after them). Swipe for more.
struct SongButtons: View {
    let songs: [Song]; let openPlayer: () -> Void
    @ObservedObject var watch = Watch.shared
    var body: some View {
        ForEach(Array(songs.enumerated()), id: \.element.id) { i, s in
            Button { WKInterfaceDevice.current().play(.click); watch.shuffle = false; watch.play(songs, at: i); openPlayer() } label: {
                HStack(spacing: 6) {
                    SongRow(s: s, on: watch.here && watch.current?.id == s.id)
                    Spacer(minLength: 0)
                    if watch.has(s.id) { Image(systemName: "arrow.down.circle.fill").font(.system(size: 13)).foregroundStyle(green) }
                    else if watch.isDownloading(s.id) { ProgressView().frame(width: 14, height: 14) }
                }
            }
            .swipeActions(edge: .trailing) {
                Button { watch.playNext(s) } label: { Label("Play next", systemImage: "text.insert") }.tint(.blue)
                if !watch.has(s.id) { Button { watch.download([s]) } label: { Label("Download", systemImage: "arrow.down.circle") }.tint(green) }
            }
            .swipeActions(edge: .leading) {
                Button { Task { await Cloud.shared.toggleLike(s) } } label: { Label("Like", systemImage: Cloud.shared.isLiked(s.id) ? "heart.slash" : "heart") }.tint(.pink)
            }
        }
    }
}

/// Play / Shuffle / Download all at the top of a list.
struct ListActions: View {
    let songs: [Song]; let openPlayer: () -> Void
    @ObservedObject var watch = Watch.shared
    var body: some View {
        HStack(spacing: 8) {
            Button { watch.shuffle = false; watch.play(songs, at: 0); openPlayer() } label: { Image(systemName: "play.fill").frame(maxWidth: .infinity) }
                .tint(green)
            Button { watch.shuffle = true; watch.play(songs.shuffled(), at: 0); openPlayer() } label: { Image(systemName: "shuffle").frame(maxWidth: .infinity) }
            let missing = songs.filter { !watch.has($0.id) }
            Button { watch.download(missing) } label: {
                Image(systemName: missing.isEmpty ? "arrow.down.circle.fill" : songs.contains(where: { watch.isDownloading($0.id) }) ? "arrow.down.circle.dotted" : "arrow.down.circle")
                    .foregroundStyle(missing.isEmpty ? green : .white).frame(maxWidth: .infinity)
            }.disabled(missing.isEmpty)
        }
        .buttonStyle(.bordered).font(.system(size: 16, weight: .semibold))
        .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
    }
}

struct ListPage: View {
    let title: String; let songs: [Song]; let openPlayer: () -> Void
    var body: some View {
        List {
            if songs.isEmpty { Text("Nothing here yet").foregroundStyle(.secondary) }
            else { ListActions(songs: songs, openPlayer: openPlayer); SongButtons(songs: songs, openPlayer: openPlayer) }
        }.navigationTitle(title)
    }
}

struct AlbumPage: View {
    let id: String; let title: String; let openPlayer: () -> Void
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
                else { ListActions(songs: songs, openPlayer: openPlayer); SongButtons(songs: songs, openPlayer: openPlayer) }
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
    let id: String; let name: String; let openPlayer: () -> Void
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
                    ListActions(songs: songs, openPlayer: openPlayer)
                    Section("Popular") { SongButtons(songs: Array(songs.prefix(10)), openPlayer: openPlayer) }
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

struct ArtistsPage: View {
    @ObservedObject var cloud = Cloud.shared
    var body: some View {
        List(cloud.artists) { a in
            NavigationLink(value: Dest.artist(a.id, a.name)) { HStack(spacing: 9) { Cover(url: Cloud.art(a.thumb), size: 36, round: true); Text(a.name).font(.system(size: 15, weight: .semibold)).lineLimit(1) } }
        }.navigationTitle("Artists")
    }
}

/// The Watch's queue: tap to jump, swipe to remove.
struct WatchQueuePage: View {
    @ObservedObject var watch = Watch.shared
    var body: some View {
        List {
            ForEach(Array(watch.queue.enumerated()).filter { $0.offset >= watch.index }, id: \.offset) { i, s in
                Button { watch.jump(i) } label: { SongRow(s: s, on: i == watch.index) }
            }
        }.navigationTitle("Up next")
    }
}
