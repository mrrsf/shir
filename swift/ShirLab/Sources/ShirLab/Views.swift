import SwiftUI
import ShirKosher

let gold = Color(red: 0.88, green: 0.75, blue: 0.53)

enum Route: Hashable { case artist(String, String), album(String), playlist(String), liked, downloads, recent }

// MARK: - Shared bits

struct Artwork: View {
    let url: String; var size: CGFloat = 48; var round = false
    var body: some View {
        AsyncImage(url: artURL(url, size > 100 ? 544 : 226)) { $0.resizable().scaledToFill() } placeholder: { Color.white.opacity(0.08) }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: round ? size / 2 : max(6, size / 12)))
    }
}

struct TrackMenu: View {
    let t: Track
    @ObservedObject var lib = Library.shared
    var body: some View {
        Button { Player.shared.playNext(t) } label: { Label("Play next", systemImage: "text.insert") }
        Button { Player.shared.addToQueue(t) } label: { Label("Add to queue", systemImage: "text.append") }
        Button { lib.toggleLike(t) } label: { Label(lib.isLiked(t) ? "Unlike" : "Like", systemImage: lib.isLiked(t) ? "heart.slash" : "heart") }
        Button { lib.isDownloaded(t) ? lib.removeDownload(t) : lib.download(t) } label: {
            Label(lib.isDownloaded(t) ? "Remove download" : "Download", systemImage: lib.isDownloaded(t) ? "trash" : "arrow.down.circle") }
        Menu("Add to playlist") {
            ForEach(lib.playlists) { p in Button(p.name) { lib.add(t, to: p) } }
            Button("New playlist…") { lib.add(t, to: lib.newPlaylist("Playlist \(lib.playlists.count + 1)")) }
        }
    }
}

struct TrackRow: View {
    let t: Track; let list: [Track]; let i: Int
    @ObservedObject var player = Player.shared
    @ObservedObject var lib = Library.shared
    var body: some View {
        Button { player.play(list, at: list.firstIndex { $0.id == t.id } ?? i) } label: {
            HStack(spacing: 12) {
                Artwork(url: t.thumb, size: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.title).lineLimit(1).foregroundStyle(player.current?.id == t.id ? Theme.shared.accent : .primary)
                    Text(t.artistLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if lib.isDownloaded(t) { Image(systemName: "arrow.down.circle.fill").font(.caption).foregroundStyle(.secondary) }
                Menu { TrackMenu(t: t) } label: { Image(systemName: "ellipsis").padding(8) }.foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .contextMenu { TrackMenu(t: t) }
    }
}

struct AlbumCard: View {
    let a: AlbumItem
    var body: some View {
        NavigationLink(value: Route.album(a.id)) {
            VStack(alignment: .leading, spacing: 4) {
                Artwork(url: a.thumb, size: 140)
                Text(a.title).font(.subheadline).lineLimit(1)
                Text([a.artists.map(\.name).joined(separator: ", "), a.year ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }.frame(width: 140)
        }.buttonStyle(.plain)
    }
}

struct ArtistCard: View {
    let a: ArtistItem
    var body: some View {
        NavigationLink(value: Route.artist(a.id, a.name)) {
            VStack(spacing: 6) {
                Artwork(url: a.thumb, size: 110, round: true)
                Text(a.name).font(.subheadline).lineLimit(1)
            }.frame(width: 110)
        }.buttonStyle(.plain)
    }
}

struct Shelf<Content: View>: View {
    let title: String; @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title3.bold()).padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) { LazyHStack(alignment: .top, spacing: 14) { content }.padding(.horizontal) }
        }
    }
}

struct SongCard: View {
    let t: Track; let list: [Track]; let i: Int
    var body: some View {
        Button { Player.shared.play(list, at: list.firstIndex { $0.id == t.id } ?? i) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Artwork(url: t.thumb, size: 140)
                Text(t.title).font(.subheadline).lineLimit(1)
                Text(t.artistLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }.frame(width: 140)
        }.buttonStyle(.plain).contextMenu { TrackMenu(t: t) }
    }
}

@MainActor func destination(_ r: Route) -> some View {
    Group {
        switch r {
        case let .artist(id, name): ArtistView(id: id, name: name)
        case let .album(id): AlbumView(id: id)
        case let .playlist(id): PlaylistView(id: id)
        case .liked: TrackListView(title: "Liked songs") { Library.shared.liked }
        case .downloads: TrackListView(title: "Downloads") { Library.shared.downloads }
        case .recent: TrackListView(title: "Recently played") { Library.shared.recent }
        }
    }
}

// MARK: - Root

struct RootView: View {
    @ObservedObject var player = Player.shared
    @ObservedObject var th = Theme.shared
    @LabState private var showPlayer = false
    var body: some View {
        TabView {
            NavigationStack { HomeView().navigationDestination(for: Route.self, destination: destination) }
                .tabItem { Label("Home", systemImage: "house.fill") }
            NavigationStack { SearchView().navigationDestination(for: Route.self, destination: destination) }
                .tabItem { Label("Search", systemImage: "magnifyingglass") }
            NavigationStack { LibraryView().navigationDestination(for: Route.self, destination: destination) }
                .tabItem { Label("Library", systemImage: "music.note.list") }
            NavigationStack { SettingsView() }
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .tint(th.accent)
        .onChange(of: player.current?.id) { _, _ in th.update(for: player.current) }
        .safeAreaInset(edge: .bottom) {
            if player.current != nil { MiniPlayer { showPlayer = true }.padding(.bottom, 52) }
        }
        .sheet(isPresented: $showPlayer) { PlayerView() }
        .background(HiddenWeb().frame(width: 1, height: 1).opacity(0.01))
        .preferredColorScheme(.dark)
    }
}

struct HiddenWeb: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView { Backend.shared.webView }
    func updateUIView(_ v: UIView, context: Context) {}
}

// MARK: - Home

struct HomeView: View {
    @ObservedObject var k = Kosher.shared
    @ObservedObject var th = Theme.shared
    @ObservedObject var lib = Library.shared
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if k.pendingHome != nil {
                    Button { withAnimation { k.applyPending() } } label: { Label("New picks ready", systemImage: "sparkles") }
                        .buttonStyle(.borderedProminent).frame(maxWidth: .infinity)
                }
                if let h = k.home {
                    if !h.quickPicks.isEmpty {
                        let list = h.quickPicks.map(Kosher.track)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Quick picks").font(.title3.bold()).padding(.horizontal)
                            ForEach(Array(list.prefix(8).enumerated()), id: \.offset) { i, t in TrackRow(t: t, list: list, i: i).id(t.id).padding(.horizontal) }
                        }
                    }
                    if !h.speedDial.isEmpty {
                        Shelf(title: "Featured artists") {
                            ForEach(h.speedDial, id: \.id) { item in
                                switch item {
                                case let .artist(a): ArtistCard(a: ArtistItem(id: a.id, name: a.title, thumb: a.thumbnail ?? ""))
                                case let .album(a): AlbumCard(a: Kosher.album(a))
                                case let .song(s): SongCard(t: Kosher.track(s), list: [Kosher.track(s)], i: 0)
                                }
                            }
                        }
                    }
                    if !h.latestReleases.isEmpty { Shelf(title: "New releases") { ForEach(h.latestReleases.map(Kosher.album)) { AlbumCard(a: $0) } } }
                    if !h.topSongs.isEmpty {
                        let list = h.topSongs.map(Kosher.track)
                        Shelf(title: "Top songs") { ForEach(Array(list.enumerated()), id: \.offset) { i, t in SongCard(t: t, list: list, i: i).id(t.id) } }
                    }
                    if !h.featuredAlbums.isEmpty { Shelf(title: "Featured albums") { ForEach(h.featuredAlbums.map(Kosher.album)) { AlbumCard(a: $0) } } }
                    ForEach(Array(h.mixes.enumerated()), id: \.offset) { _, m in
                        let list = m.songs.map(Kosher.track)
                        Shelf(title: m.title) { ForEach(Array(list.enumerated()), id: \.offset) { i, t in SongCard(t: t, list: list, i: i).id(t.id) } }
                    }
                    ForEach(Array(h.sections.enumerated()), id: \.offset) { _, s in
                        Shelf(title: s.title) {
                            let songs = s.items.compactMap { if case let .song(x) = $0 { return Kosher.track(x) } else { return nil } }
                            ForEach(s.items, id: \.id) { item in
                                switch item {
                                case let .artist(a): ArtistCard(a: ArtistItem(id: a.id, name: a.title, thumb: a.thumbnail ?? ""))
                                case let .album(a): AlbumCard(a: Kosher.album(a))
                                case let .song(x): SongCard(t: Kosher.track(x), list: songs, i: songs.firstIndex { $0.id == x.id } ?? 0)
                                }
                            }
                        }
                    }
                } else {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Building your kosher home page…").foregroundStyle(.secondary)
                        Text("This takes a minute the first time.").font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity).padding(.top, 80)
                }
                if !lib.recent.isEmpty {
                    let list = Array(lib.recent.prefix(15))
                    Shelf(title: "Recently played") { ForEach(Array(list.enumerated()), id: \.offset) { i, t in SongCard(t: t, list: list, i: i).id(t.id) } }
                }
            }.padding(.vertical).padding(.bottom, 70)
        }
        .background(LinearGradient(colors: [Theme.shared.container.opacity(0.9), .black], startPoint: .top, endPoint: .center).ignoresSafeArea())
        .navigationTitle("Shir")
        .refreshable { await k.refreshNow() }
        .onAppear { if k.home == nil { k.loadHome() } }
    }
}

// MARK: - Search

struct SearchView: View {
    @ObservedObject var k = Kosher.shared
    @LabState private var q = ""
    @LabState private var results = SearchResults()
    @LabState private var searching = false
    @LabState private var searched = ""
    var body: some View {
        List {
            if searched.isEmpty || q != searched {
                ForEach(k.suggestions(q), id: \.self) { s in
                    Button { q = s; run() } label: { Label(s, systemImage: "magnifyingglass") }
                }
            }
            if searching { HStack { Spacer(); ProgressView(); Spacer() } }
            if !results.artists.isEmpty {
                Section("Artists") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) { ForEach(results.artists) { ArtistCard(a: $0) } }
                    }
                }
            }
            if !results.songs.isEmpty {
                Section("Songs") { ForEach(Array(results.songs.enumerated()), id: \.offset) { i, t in TrackRow(t: t, list: results.songs, i: i) } }
            }
            if !results.albums.isEmpty {
                Section("Albums") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) { ForEach(results.albums) { AlbumCard(a: $0) } }
                    }
                }
            }
            if !searching && !searched.isEmpty && results.songs.isEmpty && results.albums.isEmpty && results.artists.isEmpty {
                Text("No kosher results for \"\(searched)\"").foregroundStyle(.secondary)
            }
        }
        .listStyle(.plain)
        .safeAreaPadding(.bottom, 70)
        .navigationTitle("Search")
        .searchable(text: $q, placement: .navigationBarDrawer(displayMode: .always), prompt: "Songs, artists, albums")
        .onSubmit(of: .search) { run() }
    }
    func run() {
        let query = q.trimmingCharacters(in: .whitespaces); guard !query.isEmpty else { return }
        searching = true; searched = query; results = SearchResults()
        Task {
            async let all = try? Backend.shared.search(query, nil)
            async let songs = try? Backend.shared.search(query, "song")
            var r = await all ?? SearchResults()
            let s = await songs ?? SearchResults()
            let ids = Set(r.songs.map(\.id)); r.songs += s.songs.filter { !ids.contains($0.id) }
            if searched == query { results = k.filter(r); searching = false }
        }
    }
}

// MARK: - Artist / Album

struct ArtistView: View {
    let id: String; let name: String
    @ObservedObject var k = Kosher.shared
    @LabState private var page: ArtistPage?
    @LabState private var failed = false
    var body: some View {
        ScrollView {
            if let p = page {
                let songs = p.songs.filter(k.ok)
                let albums = p.albums.filter(k.ok)
                VStack(alignment: .leading, spacing: 20) {
                    HStack(spacing: 16) {
                        Artwork(url: p.thumb, size: 110, round: true)
                        VStack(alignment: .leading, spacing: 10) {
                            Text(p.name.isEmpty ? name : p.name).font(.title2.bold())
                            HStack {
                                Button { Player.shared.play(songs) } label: { Label("Play", systemImage: "play.fill") }.buttonStyle(.borderedProminent)
                                Button { Player.shared.shuffle = true; Player.shared.play(songs.shuffled()) } label: { Image(systemName: "shuffle") }.buttonStyle(.bordered)
                            }.disabled(songs.isEmpty)
                        }
                    }.padding(.horizontal)
                    if !albums.isEmpty { Shelf(title: "Albums") { ForEach(albums) { AlbumCard(a: $0) } } }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Songs").font(.title3.bold())
                        ForEach(Array(songs.enumerated()), id: \.offset) { i, t in TrackRow(t: t, list: songs, i: i) }
                        if songs.isEmpty { Text("No kosher songs found for this artist.").foregroundStyle(.secondary) }
                    }.padding(.horizontal)
                }.padding(.vertical).padding(.bottom, 70)
            } else if failed {
                Text("Couldn't load this artist.").foregroundStyle(.secondary).padding(.top, 80)
            } else { ProgressView().padding(.top, 80) }
        }
        .navigationTitle(name).navigationBarTitleDisplayMode(.inline)
        .task { if page == nil { do { page = try await Backend.shared.artist(id) } catch { failed = true } } }
    }
}

struct AlbumView: View {
    let id: String
    @ObservedObject var k = Kosher.shared
    @LabState private var page: AlbumPage?
    @LabState private var failed = false
    var body: some View {
        ScrollView {
            if let p = page {
                let item = AlbumItem(id: id, title: p.title, artists: p.artists, year: p.year, thumb: p.thumb)
                let songs = k.ok(item) ? p.songs.filter(k.ok) : []
                VStack(spacing: 14) {
                    Artwork(url: p.thumb, size: 220)
                    Text(p.title).font(.title2.bold()).multilineTextAlignment(.center)
                    if let a = p.artists.first, !a.id.isEmpty {
                        NavigationLink(value: Route.artist(a.id, a.name)) { Text(p.artists.map(\.name).joined(separator: ", ")).foregroundStyle(gold) }
                    } else { Text(p.artists.map(\.name).joined(separator: ", ")).foregroundStyle(.secondary) }
                    if !p.year.isEmpty { Text(p.year).font(.caption).foregroundStyle(.secondary) }
                    HStack {
                        Button { Player.shared.play(songs) } label: { Label("Play", systemImage: "play.fill") }.buttonStyle(.borderedProminent)
                        Button { Player.shared.play(songs.shuffled()) } label: { Image(systemName: "shuffle") }.buttonStyle(.bordered)
                        Button { songs.forEach { Library.shared.download($0) } } label: { Image(systemName: "arrow.down.circle") }.buttonStyle(.bordered)
                    }.disabled(songs.isEmpty)
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(songs.enumerated()), id: \.offset) { i, t in TrackRow(t: t, list: songs, i: i) }
                        if songs.isEmpty { Text("This album isn't available with the kosher filter.").foregroundStyle(.secondary) }
                    }.padding(.horizontal)
                }.padding(.vertical).padding(.bottom, 70)
            } else if failed {
                Text("Couldn't load this album.").foregroundStyle(.secondary).padding(.top, 80)
            } else { ProgressView().padding(.top, 80) }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task { if page == nil { do { page = try await Backend.shared.album(id) } catch { failed = true } } }
    }
}

// MARK: - Library

struct LibraryView: View {
    @ObservedObject var lib = Library.shared
    @LabState private var newName = ""
    @LabState private var askName = false
    var body: some View {
        List {
            Section {
                NavigationLink(value: Route.liked) { Label("Liked songs (\(lib.liked.count))", systemImage: "heart.fill") }
                NavigationLink(value: Route.downloads) { Label("Downloads (\(lib.downloads.count))", systemImage: "arrow.down.circle.fill") }
                NavigationLink(value: Route.recent) { Label("Recently played", systemImage: "clock.fill") }
            }
            Section("Playlists") {
                ForEach(lib.playlists) { p in
                    NavigationLink(value: Route.playlist(p.id)) { Label("\(p.name) (\(p.tracks.count))", systemImage: "music.note.list") }
                }
                .onDelete { idx in idx.map { lib.playlists[$0] }.forEach(lib.deletePlaylist) }
                Button { newName = ""; askName = true } label: { Label("New playlist", systemImage: "plus") }
            }
        }
        .safeAreaPadding(.bottom, 70)
        .navigationTitle("Library")
        .alert("New playlist", isPresented: $askName) {
            TextField("Name", text: $newName)
            Button("Create") { if !newName.isEmpty { _ = lib.newPlaylist(newName) } }
            Button("Cancel", role: .cancel) {}
        }
    }
}

struct TrackListView: View {
    let title: String; let tracks: @MainActor () -> [Track]
    @ObservedObject var lib = Library.shared
    var body: some View {
        let list = tracks()
        List {
            if !list.isEmpty {
                HStack {
                    Button { Player.shared.play(list) } label: { Label("Play", systemImage: "play.fill") }.buttonStyle(.borderedProminent)
                    Button { Player.shared.play(list.shuffled()) } label: { Image(systemName: "shuffle") }.buttonStyle(.bordered)
                }
            }
            ForEach(Array(list.enumerated()), id: \.offset) { i, t in TrackRow(t: t, list: list, i: i).id(t.id) }
            if list.isEmpty { Text("Nothing here yet.").foregroundStyle(.secondary) }
        }
        .listStyle(.plain).safeAreaPadding(.bottom, 70).navigationTitle(title)
    }
}

struct PlaylistView: View {
    let id: String
    @ObservedObject var lib = Library.shared
    var body: some View {
        if let p = lib.playlists.first(where: { $0.id == id }) {
            List {
                if !p.tracks.isEmpty {
                    HStack {
                        Button { Player.shared.play(p.tracks) } label: { Label("Play", systemImage: "play.fill") }.buttonStyle(.borderedProminent)
                        Button { Player.shared.play(p.tracks.shuffled()) } label: { Image(systemName: "shuffle") }.buttonStyle(.bordered)
                        Button { p.tracks.forEach(lib.download) } label: { Image(systemName: "arrow.down.circle") }.buttonStyle(.bordered)
                    }
                }
                ForEach(Array(p.tracks.enumerated()), id: \.offset) { i, t in TrackRow(t: t, list: p.tracks, i: i) }
                    .onDelete { idx in idx.map { p.tracks[$0] }.forEach { lib.remove($0, from: p) } }
                if p.tracks.isEmpty { Text("Add songs with the … menu on any song.").foregroundStyle(.secondary) }
                }.listStyle(.plain).safeAreaPadding(.bottom, 70).navigationTitle(p.name)
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @ObservedObject var k = Kosher.shared
    @ObservedObject var p = Player.shared
    @ObservedObject var lib = Library.shared
    @LabState private var pw = ""
    @LabState private var pwWrong = false
    var version: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] as? String ?? "?") (\(i?["CFBundleVersion"] as? String ?? "?"))"
    }
    var body: some View {
        Form {
            Section(footer: Text("Off by default. When on, songs by female vocalists are shown too.")) {
                Toggle("Female Music", isOn: $k.femaleMusic)
            }
            Section(footer: Text("When the queue ends, keep playing similar kosher songs.")) {
                Toggle("Autoplay similar songs", isOn: $p.radio)
            }
            Section("Admin") {
                if k.adminUnlocked {
                    Toggle("Kosher filter", isOn: $k.filterEnabled)
                    Button("Lock admin") { k.lock() }
                } else {
                    SecureField("Admin password", text: $pw)
                    Button("Unlock") { pwWrong = !k.unlock(pw); pw = "" }
                    if pwWrong { Text("Wrong password").foregroundStyle(.red) }
                }
            }
            Section("Storage") {
                Text("\(lib.downloads.count) downloaded songs")
                Button("Clear cached songs (keeps downloads)") { lib.trimCache(limit: 0) }
            }
            Section("About") {
                LabeledContent("Version", value: "Shir \(version)")
                Text("All-Swift Shir, built on a Raspberry Pi 400.").font(.caption).foregroundStyle(.secondary)
                NavigationLink("Diagnostics log") { LogView() }
            }
        }
        .navigationTitle("Settings")
    }
}

struct LogView: View {
    @ObservedObject var b = Backend.shared
    var body: some View {
        ScrollView { Text(b.log.joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled).padding() }
            .navigationTitle("Log")
    }
}

// MARK: - Mini + full player (Material You, like the original Shir)

struct MiniPlayer: View {
    @ObservedObject var p = Player.shared
    @ObservedObject var th = Theme.shared
    let open: () -> Void
    var body: some View {
        if let t = p.current {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Artwork(url: t.thumb, size: 44)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(t.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(p.loading ? "Loading…" : (p.error ?? t.artistLine)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if p.loading { ProgressView().frame(width: 40) } else {
                        TonalButton(icon: p.isPlaying ? "pause.fill" : "play.fill", size: 40, active: true) { p.toggle() }
                    }
                    TonalButton(icon: "forward.fill", size: 40) { p.next() }
                }
                .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 6)
                GeometryReader { g in
                    Capsule().fill(th.accent).frame(width: g.size.width * CGFloat(p.duration > 0 ? min(1, p.time / p.duration) : 0), height: 3)
                }.frame(height: 3).padding(.horizontal, 14).padding(.bottom, 6)
            }
            .background(th.container, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
        }
    }
}

struct PlayerView: View {
    @ObservedObject var p = Player.shared
    @ObservedObject var lib = Library.shared
    @ObservedObject var th = Theme.shared
    @LabState private var showQueue = false
    func fmt(_ s: Double) -> String { let s = Int(max(0, s)); return String(format: "%d:%02d", s / 60, s % 60) }
    var body: some View {
        GeometryReader { g in
            let art = min(g.size.width - 48, g.size.height * 0.42)
            VStack(spacing: 20) {
                Capsule().fill(.white.opacity(0.3)).frame(width: 40, height: 5).padding(.top, 8)
                if showQueue {
                    queueList
                } else if let t = p.current {
                    Spacer(minLength: 0)
                    Artwork(url: t.thumb, size: art).shadow(color: .black.opacity(0.5), radius: 24, y: 10)
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(t.title).font(.title2.bold()).lineLimit(1)
                            Text(t.artistLine).font(.title3).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        ShareLink(item: URL(string: "https://music.youtube.com/watch?v=\(t.id)")!) {
                            Image(systemName: "square.and.arrow.up").font(.system(size: 20, weight: .semibold))
                                .frame(width: 52, height: 52).background(th.container, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .foregroundStyle(th.accent)
                        }
                        TonalButton(icon: lib.isLiked(t) ? "heart.fill" : "heart", size: 52) { lib.toggleLike(t) }
                    }
                    if let e = p.error { Text(e).font(.caption).foregroundStyle(.red) }
                    VStack(spacing: 6) {
                        SeekBar(value: p.time, total: max(1, p.duration)) { p.seek($0) }
                        HStack { Text(fmt(p.time)); Spacer(); Text(fmt(p.duration)) }
                            .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 14) {
                        TonalButton(icon: "backward.end.fill", size: 72) { p.previous() }
                        Button { p.toggle() } label: {
                            HStack(spacing: 10) {
                                if p.loading { ProgressView().tint(th.onAccent) } else {
                                    Image(systemName: p.isPlaying ? "pause.fill" : "play.fill")
                                }
                                Text(p.loading ? "Loading" : (p.isPlaying ? "Pause" : "Play"))
                            }
                            .font(.title2.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 72)
                            .background(th.accent, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                            .foregroundStyle(th.onAccent)
                        }.buttonStyle(.plain)
                        TonalButton(icon: "forward.end.fill", size: 72) { p.next() }
                    }
                    HStack(spacing: 8) {
                        TonalButton(icon: "list.bullet", size: 48) { withAnimation { showQueue = true } }
                        TonalButton(icon: "shuffle", size: 48, active: p.shuffle) { p.shuffle.toggle() }
                        TonalButton(icon: "repeat.1", size: 48, active: p.repeatOne) { p.repeatOne.toggle() }
                        TonalButton(icon: "dot.radiowaves.left.and.right", size: 48, active: p.radio) { p.radio.toggle() }
                        Spacer()
                        TonalButton(icon: lib.isDownloaded(t) ? "arrow.down.circle.fill" : "arrow.down.circle", size: 48, active: lib.isDownloaded(t)) {
                            lib.isDownloaded(t) ? lib.removeDownload(t) : lib.download(t)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .background(LinearGradient(colors: [th.container, th.surface], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        .preferredColorScheme(.dark)
    }

    var queueList: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Up next").font(.title2.bold())
                Spacer()
                TonalButton(icon: "chevron.down", size: 44) { withAnimation { showQueue = false } }
            }
            ScrollViewReader { proxy in
                List {
                    ForEach(Array(p.queue.enumerated()), id: \.offset) { i, t in
                        Button { p.jump(to: i) } label: {
                            HStack(spacing: 12) {
                                Artwork(url: t.thumb, size: 46)
                                VStack(alignment: .leading) {
                                    Text(t.title).lineLimit(1).foregroundStyle(i == p.index ? th.accent : .primary)
                                    Text(t.artistLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                if i == p.index { Image(systemName: "speaker.wave.2.fill").foregroundStyle(th.accent) }
                            }
                        }.buttonStyle(.plain).listRowBackground(Color.clear).id(i)
                    }.onDelete { idx in idx.sorted(by: >).forEach(p.removeFromQueue) }
                }
                .listStyle(.plain).scrollContentBackground(.hidden)
                .onAppear { proxy.scrollTo(p.index, anchor: .center) }
            }
        }
    }
}
