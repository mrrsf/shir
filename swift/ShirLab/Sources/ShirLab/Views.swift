import SwiftUI
import ShirKosher

let gold = Color(red: 0.88, green: 0.75, blue: 0.53)

enum Route: Hashable { case artist(String, String), album(String), playlist(String), liked, downloads, recent, theme(String, String), discography(String, [AlbumItem]), allSongs(String, [Track]) }

/// One navigation path per tab, so anything (player, mini player) can open an artist page.
@MainActor final class Nav: ObservableObject {
    static let shared = Nav()
    @Published var paths: [Int: [Route]] = [:]
    @Published var tab = 0
    func open(_ r: Route) { paths[tab, default: []].append(r) }
    func openArtist(of t: Track) {
        guard let a = t.artists.first(where: { !$0.id.isEmpty }) else { return }
        // Already on that artist's page: don't stack a second copy of it
        if case let .artist(id, _)? = paths[tab]?.last, id == a.id { NotificationCenter.default.post(name: .init("shirClosePlayer"), object: nil); return }
        NotificationCenter.default.post(name: .init("shirClosePlayer"), object: nil)
        open(.artist(a.id, a.name))
    }
}

// MARK: - Shared bits

struct Artwork: View {
    let url: String; var size: CGFloat = 48; var round = false
    var body: some View {
        RemoteImage(url: artURL(url, size > 100 ? 544 : 226)) { $0.resizable().scaledToFill() } placeholder: { Color.white.opacity(0.08) }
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
        if t.artists.contains(where: { !$0.id.isEmpty }) {
            Button { Nav.shared.openArtist(of: t) } label: { Label("Go to artist", systemImage: "person.circle") }
        }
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
    @ObservedObject var now = NowID.shared
    let player = Player.shared
    @ObservedObject var lib = Library.shared
    var body: some View {
        Button { player.play(list, at: list.firstIndex { $0.id == t.id } ?? i) } label: {
            HStack(spacing: 12) {
                Artwork(url: t.art, size: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.title).lineLimit(1).foregroundStyle(now.id == t.id ? Theme.shared.accent : .primary)
                    Text(t.artistLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if lib.isDownloaded(t) { Image(systemName: "arrow.down.circle.fill").font(.caption).foregroundStyle(.secondary) }
                Menu { TrackMenu(t: t) } label: { Image(systemName: "ellipsis").padding(8) }.foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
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
            Text(title).font(.title2.weight(.semibold)).foregroundStyle(Theme.shared.accent).padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) { LazyHStack(alignment: .top, spacing: 14) { content }.padding(.horizontal) }
        }
    }
}

struct SongCard: View {
    let t: Track; let list: [Track]; let i: Int
    var body: some View {
        Button { Player.shared.play(list, at: list.firstIndex { $0.id == t.id } ?? i) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Artwork(url: t.art, size: 140)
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
        case let .discography(name, albums): DiscographyView(name: name, albums: albums)
        case let .allSongs(name, songs): AllSongsView(name: name, songs: songs)
        case let .playlist(id): if Theme.shared.style == .spotify { SpotifyPlaylistPage(id: id) } else { PlaylistView(id: id) }
        case .liked: if Theme.shared.style == .spotify { SpotifyListPage(kind: .liked) } else { TrackListView(title: "Liked songs") { Library.shared.liked } }
        case .downloads: if Theme.shared.style == .spotify { SpotifyListPage(kind: .downloads) } else { TrackListView(title: "Downloads") { Library.shared.downloads } }
        case .recent: if Theme.shared.style == .spotify { SpotifyListPage(kind: .recent) } else { TrackListView(title: "Recently played") { Library.shared.recent } }
        case let .theme(title, q): if Theme.shared.style == .spotify { SpotifyThemePage(title: title, query: q) } else { ThemeView(title: title, query: q) }
        }
    }
}

// MARK: - Search

struct SearchView: View {
    @ObservedObject var k = Kosher.shared
    @ObservedObject var th = Theme.shared
    @LabState private var q = ""
    @LabState private var results = SearchResults()
    @LabState private var extra: [(String, [Track])] = []
    @LabState private var searching = false
    @LabState private var searched = ""
    @LabState private var typing: Task<Void, Never>?
    @FocusState private var focused: Bool
    @LabState private var searchMode = false
    var active: Bool { searchMode || focused || !q.isEmpty }
    func cancelSearch() {
        typing?.cancel()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) { q = ""; searched = ""; results = SearchResults(); extra = []; focused = false; searchMode = false }
    }
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if th.style == .spotify {
                    if !active {
                        HStack(spacing: 12) { SpProfileDot(); Text("Search").font(.system(size: 28, weight: .bold)) }.padding(.horizontal, 16).padding(.top, 14)
                            .transition(.opacity)
                    }
                    // Tapping the box switches the page to search mode, like Spotify: a dark field with Cancel,
                    // and your recent searches with pictures instead of the browse tiles.
                    HStack(spacing: 10) {
                        HStack(spacing: 10) {
                            Image(systemName: "magnifyingglass").font(.title3.weight(.semibold))
                            TextField("", text: $q, prompt: Text("What do you want to listen to?").foregroundStyle(active ? Color.white.opacity(0.55) : Color.black.opacity(0.6)))
                                .focused($focused)
                                .submitLabel(.search).onSubmit { typing?.cancel(); RecentSearches.shared.add(q); run() }
                                .autocorrectionDisabled()
                            if !q.isEmpty { Button { q = ""; searched = ""; results = SearchResults(); extra = [] } label: { Image(systemName: "xmark") } }
                        }
                        .font(.system(size: 16)).foregroundStyle(active ? .white : .black)
                        .padding(.horizontal, 14).frame(height: 48)
                        .background(active ? Color(white: 0.17) : .white, in: RoundedRectangle(cornerRadius: active ? 24 : 8, style: .continuous))
                        .contentShape(Rectangle())
                        .onTapGesture { focused = true }
                        if active {
                            Button("Cancel") { cancelSearch() }
                                .font(.system(size: 16, weight: .medium)).foregroundStyle(.white)
                                .padding(.horizontal, 16).frame(height: 44)
                                .modifier(Glass(shape: Capsule()))
                                .buttonStyle(.plain)
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                    .padding(.horizontal, 16).padding(.top, active ? 12 : 0)
                    if q.isEmpty { if active { recentList } else { SpotifyBrowse() } }
                } else if q.isEmpty { recentList }
                if searched.isEmpty || q != searched {
                    ForEach(k.suggestions(q), id: \.self) { s in
                        Button { q = s; RecentSearches.shared.add(s); run() } label: {
                            Label(s, systemImage: "magnifyingglass").font(.body).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                        }.buttonStyle(.plain).padding(.horizontal)
                    }
                }
                if let top = results.artists.first, KosherWhitelist.normalize(top.name) == KosherWhitelist.normalize(searched) {
                    NavigationLink(value: Route.artist(top.id, top.name)) {
                        HStack(spacing: 16) {
                            Artwork(url: top.thumb, size: 96, round: true)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(top.name).font(.title2.bold())
                                Text("Artist").foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(th.accent)
                        }
                        .padding(14).background(th.container, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    }.buttonStyle(.plain).padding(.horizontal)
                    .simultaneousGesture(TapGesture().onEnded { recent.add(.artist(top.id, top.name, top.thumb)) })
                }
                ForEach(Array(extra.enumerated()), id: \.offset) { _, sec in
                    section(sec.0) { ForEach(Array(sec.1.enumerated()), id: \.offset) { i, t in TrackRow(t: t, list: sec.1, i: i).id(t.id).simultaneousGesture(TapGesture().onEnded { recent.add(.song(t)) }) } }
                }
                if !results.albums.isEmpty {
                    Shelf(title: "Albums") { ForEach(results.albums) { a in AlbumCard(a: a).simultaneousGesture(TapGesture().onEnded { recent.add(.album(a)) }) } }
                }
                if !results.songs.isEmpty {
                    section("Songs") { ForEach(Array(results.songs.enumerated()), id: \.offset) { i, t in TrackRow(t: t, list: results.songs, i: i).id(t.id).simultaneousGesture(TapGesture().onEnded { recent.add(.song(t)) }) } }
                }
                if !results.artists.isEmpty {
                    Shelf(title: "Artists") { ForEach(results.artists) { a in ArtistCard(a: a).simultaneousGesture(TapGesture().onEnded { recent.add(.artist(a.id, a.name, a.thumb)) }) } }
                }
                if searching { HStack { Spacer(); ProgressView(); Spacer() }.padding(.top, 30) }
                if !searching && !searched.isEmpty && results.songs.isEmpty && results.albums.isEmpty && results.artists.isEmpty && extra.isEmpty {
                    Text("No kosher results for \"\(searched)\"").foregroundStyle(.secondary).padding()
                }
            }.padding(.vertical).padding(.bottom, 80)
        }
        // Keeps clear of the Duo's system column (clock) like Spotify's search page.
        .scrollDismissesKeyboard(.immediately)
        .background(th.surface)
        .navigationTitle("Search")
        .animation(.spring(response: 0.35, dampingFraction: 0.9), value: active)
        .onChange(of: focused) { _, f in if f { searchMode = true } }
        .modifier(SystemSearch(on: th.style != .spotify, q: $q) { typing?.cancel(); RecentSearches.shared.add(q); run() })
        // Search while typing (short pause so every keystroke doesn't fire a search)
        .onChange(of: q) { _, v in
            typing?.cancel()
            let t = v.trimmingCharacters(in: .whitespaces)
            guard t.count >= 2, t != searched else { return }
            typing = Task { @MainActor in try? await Task.sleep(nanoseconds: 350_000_000); if !Task.isCancelled { run() } }
        }
    }
    @ObservedObject var recent = RecentSearches.shared
    @ObservedObject var lib = Library.shared
    @ViewBuilder var recentList: some View {
        if !recent.items.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Recent searches").font(.system(size: 22, weight: .bold)).padding(.bottom, 10)
                ForEach(recent.items) { r in
                    HStack(spacing: 14) {
                        Group {
                            if r.kind == .query { Image(systemName: "magnifyingglass").font(.system(size: 20)).foregroundStyle(.secondary).frame(width: 56, height: 56) }
                            else { Artwork(url: r.thumb, size: 56, round: r.kind == .artist) }
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(r.title).font(.system(size: 16)).lineLimit(1)
                            if !r.subtitle.isEmpty { Text(r.subtitle).font(.system(size: 14)).foregroundStyle(.secondary).lineLimit(1) }
                        }
                        Spacer(minLength: 8)
                        if r.kind == .song, let t = r.track {
                            Button { lib.toggleLike(t) } label: {
                                Image(systemName: lib.isLiked(t) ? "checkmark.circle.fill" : "plus.circle").font(.system(size: 22))
                                    .foregroundStyle(lib.isLiked(t) ? spGreen : .secondary).frame(width: 40, height: 40)
                            }.buttonStyle(.plain)
                        }
                        Button { withAnimation { recent.remove(r) } } label: { Image(systemName: "xmark").font(.system(size: 17)).foregroundStyle(.secondary).frame(width: 40, height: 40) }.buttonStyle(.plain)
                    }
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                    .onTapGesture { openRecent(r) }
                }
                Button("Clear recent searches") { withAnimation { recent.clear() } }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 18).frame(height: 38).overlay(Capsule().stroke(.secondary, lineWidth: 1))
                    .buttonStyle(.plain).frame(maxWidth: .infinity).padding(.top, 14)
            }.padding(.horizontal, 16)
        }
    }
    func openRecent(_ r: RecentItem) {
        recent.add(r)
        switch r.kind {
        case .song: if let t = r.track { Player.shared.play(t) }
        case .artist: focused = false; Nav.shared.open(.artist(r.id, r.title))
        case .album: focused = false; Nav.shared.open(.album(r.id))
        case .query: q = r.title; typing?.cancel(); run()
        }
    }
    func section<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title2.weight(.semibold)).foregroundStyle(th.accent)
            c()
        }.padding(.horizontal)
    }
    func run() {
        let query = q.trimmingCharacters(in: .whitespaces); guard !query.isEmpty else { return }
        searching = true; searched = query   // keep showing the last results until the new ones arrive
        Task {
            async let all = try? Backend.shared.search(query, nil)
            async let songs = try? Backend.shared.search(query, "song")
            var r = await all ?? SearchResults()
            let s = await songs ?? SearchResults()
            let ids = Set(r.songs.map(\.id)); r.songs += s.songs.filter { !ids.contains($0.id) }
            guard searched == query else { return }
            var kept = k.filter(r)
            let qn0 = KosherWhitelist.normalize(query)
            kept.artists.sort { (KosherWhitelist.normalize($0.name) == qn0 ? 0 : 1) < (KosherWhitelist.normalize($1.name) == qn0 ? 0 : 1) }
            results = kept
            Backend.shared.prepare(kept.songs)
            // Kosher versions of hidden songs (covers), like the Kotlin app's KosherSearch.enrich.
            let unfiltered = [KosherSearchSection(title: "Songs", songs: r.songs.map(Kosher.ks))]
            let filtered = kept.songs.isEmpty ? [] : [KosherSearchSection(title: "Songs", songs: kept.songs.map(Kosher.ks))]
            let qn = KosherWhitelist.normalize(query)
            let searchedHiddenArtist = r.songs.contains { t in t.artists.contains { KosherWhitelist.normalize($0.name) == qn } } && kept.songs.isEmpty
            let secs = searchedHiddenArtist ? [] : await KosherSearch.enrich(query: query, unfiltered: unfiltered, filtered: filtered, whitelist: k.whitelist,
                                                 quickPicks: k.home?.quickPicks ?? []) { v in
                try await Backend.shared.search(v, "song").songs.map(Kosher.ks)
            }
            guard searched == query else { return }
            extra = secs.filter { $0.title != "Songs" }.map { ($0.title, $0.songs.map(Kosher.track)) }
            searching = false
        }
    }
}

// MARK: - Artist / Album

struct AlbumView: View {
    let id: String
    @ObservedObject var k = Kosher.shared
    @ObservedObject var th = Theme.shared
    @LabState private var page: AlbumPage?
    @LabState private var failed = false
    var body: some View {
        if th.style == .spotify { SpotifyAlbum(id: id) } else { classic }
    }
    var classic: some View {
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
                        Button { Player.shared.play(songs) } label: { Label("Play", systemImage: "play.fill").labelStyle(.titleAndIcon).padding(.horizontal, 6) }.buttonStyle(.borderedProminent)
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
        .background(Theme.shared.surface)
        .navigationBarTitleDisplayMode(.inline)
        .task { if page == nil { do { page = try await Backend.shared.album(id); Backend.shared.prepare(page?.songs ?? []) } catch { failed = true } } }
    }
}

// MARK: - Library

struct LibraryView: View {
    @ObservedObject var lib = Library.shared
    @ObservedObject var th = Theme.shared
    @LabState private var newName = ""
    @LabState private var askName = false
    var body: some View {
        if th.style == .spotify { SpotifyLibrary() } else { classic }
    }
    var classic: some View {
        List {
            Section {
                NavigationLink(value: Route.liked) { Label("Liked songs (\(lib.liked.count))", systemImage: "heart.fill") }
                NavigationLink(value: Route.downloads) { Label("Downloads (\(lib.downloads.count))", systemImage: "arrow.down.circle.fill") }
                NavigationLink(value: Route.recent) { Label("Recently played", systemImage: "clock.fill") }
            }
            if !lib.followed.isEmpty {
                Section("Artists") {
                    ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 14) { ForEach(lib.followed) { ArtistCard(a: $0) } } }
                }
            }
            Section("Playlists") {
                ForEach(lib.playlists) { p in
                    NavigationLink(value: Route.playlist(p.id)) { Label("\(p.name) (\(p.tracks.count))", systemImage: "music.note.list") }
                }
                .onDelete { idx in idx.map { lib.playlists[$0] }.forEach(lib.deletePlaylist) }
                Button { newName = ""; askName = true } label: { Label("New playlist", systemImage: "plus") }
            }
        }
        .scrollContentBackground(.hidden).background(Theme.shared.surface)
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
                    Button { Player.shared.play(list) } label: { Label("Play", systemImage: "play.fill").labelStyle(.titleAndIcon).padding(.horizontal, 6) }.buttonStyle(.borderedProminent)
                    Button { Player.shared.play(list.shuffled()) } label: { Image(systemName: "shuffle") }.buttonStyle(.bordered)
                }
            }
            ForEach(Array(list.enumerated()), id: \.offset) { i, t in TrackRow(t: t, list: list, i: i).id(t.id) }
            if list.isEmpty { Text("Nothing here yet.").foregroundStyle(.secondary) }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).background(Theme.shared.surface).safeAreaPadding(.bottom, 70).navigationTitle(title)
    }
}

struct PlaylistView: View {
    let id: String
    @ObservedObject var lib = Library.shared
    @LabState private var adding = false
    var body: some View {
        if let p = lib.playlists.first(where: { $0.id == id }) {
            List {
                Button { adding = true } label: { Label("Add songs", systemImage: "plus.circle.fill").font(.headline) }
                    .foregroundStyle(Theme.shared.accent)
                if !p.tracks.isEmpty {
                    HStack {
                        Button { Player.shared.play(p.tracks) } label: { Label("Play", systemImage: "play.fill").labelStyle(.titleAndIcon).padding(.horizontal, 6) }.buttonStyle(.borderedProminent)
                        Button { Player.shared.play(p.tracks.shuffled()) } label: { Image(systemName: "shuffle") }.buttonStyle(.bordered)
                        Button { p.tracks.forEach(lib.download) } label: { Image(systemName: "arrow.down.circle") }.buttonStyle(.bordered)
                    }
                }
                ForEach(Array(p.tracks.enumerated()), id: \.offset) { i, t in TrackRow(t: t, list: p.tracks, i: i) }
                    .onDelete { idx in idx.map { p.tracks[$0] }.forEach { lib.remove($0, from: p) } }
                if p.tracks.isEmpty { Text("Add songs with the button above or the … menu on any song.").foregroundStyle(.secondary) }
                }.listStyle(.plain).scrollContentBackground(.hidden).background(Theme.shared.surface).safeAreaPadding(.bottom, 70).navigationTitle(p.name)
                .sheet(isPresented: $adding) { AddSongsSheet(playlistId: p.id) }
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @ObservedObject var prefs = Prefs.shared
    @ObservedObject var k = Kosher.shared
    @ObservedObject var p = Player.shared
    @ObservedObject var lib = Library.shared
    @ObservedObject var act = ShirActivity.shared
    @LabState private var pw = ""
    @LabState private var pwWrong = false
    var version: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] as? String ?? "?") (\(i?["CFBundleVersion"] as? String ?? "?"))"
    }
    var body: some View {
        Form {
            Section(header: Text("Theme"), footer: Text("Material You takes its colours from the song that's playing.")) {
                Picker("Theme", selection: Binding(get: { Theme.shared.style }, set: { Theme.shared.setStyle($0) })) {
                    ForEach(Theme.Style.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            }
            Section(footer: Text("Off by default. When on, songs by female vocalists are shown too.")) {
                Toggle("Female Music", isOn: $k.femaleMusic)
            }
            Section(footer: Text("When off, music videos are hidden from search, artist pages and radio – only audio songs show.")) {
                Toggle("Music videos", isOn: $prefs.musicVideos)
            }
            Section(footer: Text("When the queue ends, keep playing similar kosher songs.")) {
                Toggle("Autoplay similar songs", isOn: $p.radio)
            }
            Section(footer: Text(act.enabled
                ? "On. The app admin can see what you're playing and can control playback (pause, skip, change the song) from their side."
                : "Off. When the admin turns this on, they can see what you're playing and control playback from their side.")) {
                LabeledContent("Listening activity", value: act.enabled ? "On" : "Off")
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
        .scrollContentBackground(.hidden).background(Theme.shared.surface)
        .contentMargins(.bottom, 110, for: .scrollContent)
        .navigationTitle("Settings")
    }
}

struct LogView: View {
    @ObservedObject var b = Backend.shared
    var body: some View {
        ScrollView { Text(b.log.joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled).padding() }
            .contentMargins(.bottom, 110, for: .scrollContent)
            .navigationTitle("Log")
    }
}

// MARK: - Mini + full player (Material You, like the original Shir)

struct PlayerView: View {
    var onClose: (() -> Void)? = nil
    @ObservedObject var p = Player.shared
    @ObservedObject var lib = Library.shared
    @ObservedObject var th = Theme.shared
    @LabState private var showQueue = false
    @LabState private var showLyrics = false
    func fmt(_ s: Double) -> String { let s = Int(max(0, s)); return String(format: "%d:%02d", s / 60, s % 60) }
    var body: some View {
        GeometryReader { g in
            let art = min(g.size.width - 48, g.size.height * 0.42)
            let c = g.size.width < 430          // narrow side panel on the open phone
            let big: CGFloat = c ? 56 : 72, small: CGFloat = c ? 40 : 48
            VStack(spacing: 20) {
                if let onClose {
                    HStack { TonalButton(icon: "chevron.down", size: 40) { onClose() }; Spacer() }.padding(.top, 8)
                } else {
                    Capsule().fill(.white.opacity(0.3)).frame(width: 40, height: 5).padding(.top, 8)
                }
                if showLyrics {
                    LyricsView { showLyrics = false }
                } else if showQueue {
                    queueList
                } else if let t = p.current {
                    Spacer(minLength: 0)
                    Artwork(url: t.art, size: art).shadow(color: .black.opacity(0.5), radius: 24, y: 10)
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(t.title).font(.title2.bold()).lineLimit(1)
                            Text(t.artistLine).font(.title3).foregroundStyle(.secondary).lineLimit(1)
                                .onTapGesture { Nav.shared.openArtist(of: t) }
                        }
                        Spacer()
                        ShareLink(item: URL(string: "https://music.youtube.com/watch?v=\(t.id)")!) {
                            Image(systemName: "square.and.arrow.up").font(.system(size: 20, weight: .semibold))
                                .frame(width: c ? 44 : 52, height: c ? 44 : 52).background(th.container, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .foregroundStyle(th.accent)
                        }
                        TonalButton(icon: lib.isLiked(t) ? "heart.fill" : "heart", size: c ? 44 : 52) { lib.toggleLike(t) }
                    }
                    if let e = p.error { Text(e).font(.caption).foregroundStyle(.red) }
                    VStack(spacing: 6) {
                        SeekBar(value: p.time, total: max(1, p.duration)) { p.seek($0) }
                        HStack { Text(fmt(p.time)); Spacer(); Text(fmt(p.duration)) }
                            .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    HStack(spacing: c ? 8 : 14) {
                        TonalButton(icon: "backward.end.fill", size: big) { p.previous() }
                        Button { p.toggle() } label: {
                            HStack(spacing: 10) {
                                if p.loading { ProgressView().tint(th.onAccent) } else {
                                    Image(systemName: p.isPlaying ? "pause.fill" : "play.fill")
                                }
                                Text(p.loading ? "Loading" : (p.isPlaying ? "Pause" : "Play"))
                            }
                            .font(.title2.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: big)
                            .background(th.accent, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                            .foregroundStyle(th.onAccent)
                        }.buttonStyle(.plain)
                        TonalButton(icon: "forward.end.fill", size: big) { p.next() }
                    }
                    HStack(spacing: c ? 4 : 8) {
                        TonalButton(icon: "quote.bubble", size: small) { withAnimation { showLyrics = true } }
                        TonalButton(icon: "list.bullet", size: small) { withAnimation { showQueue = true } }
                        TonalButton(icon: "shuffle", size: small, active: p.shuffle) { p.shuffle.toggle() }
                        TonalButton(icon: "repeat.1", size: small, active: p.repeatOne) { p.repeatOne.toggle() }
                        TonalButton(icon: "dot.radiowaves.left.and.right", size: small, active: p.radio) { p.radio.toggle() }
                        Spacer()
                        TonalButton(icon: lib.isDownloaded(t) ? "arrow.down.circle.fill" : "arrow.down.circle", size: small, active: lib.isDownloaded(t)) {
                            lib.isDownloaded(t) ? lib.removeDownload(t) : lib.download(t)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, c ? 16 : 24)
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
                                Artwork(url: t.art, size: 46)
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

// MARK: - Root with a Material 3 bottom navigation bar (like the original app)

enum AppTab: Int, CaseIterable { case home, search, library, settings
    var title: String { ["Home", "Search", "Library", "Settings"][rawValue] }
    var icon: String { ["house.fill", "magnifyingglass", "square.stack.fill", "gearshape.fill"][rawValue] }
}

struct RootView: View {
    @ObservedObject var now = NowID.shared     // not the whole Player: its clock would redraw every screen twice a second
    let player = Player.shared
    @ObservedObject var th = Theme.shared
    @LabState private var tab = AppTab.home
    @LabState private var showPlayer = false
    @ObservedObject var prefs = Prefs.shared
    @ObservedObject var nav = Nav.shared
    @ObservedObject var rail = RailState.shared
    @LabState private var sideWide = false
    @LabState private var spRail = false
    @LabState private var railLeft = false
    /// True when Shir sits in the left part of a split screen: then the pill goes on the left, like Spotify.
    func updateSide() {
        guard let w = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
        let f = w.convert(w.bounds, to: w.screen.coordinateSpace), sw = w.screen.bounds.width
        let left = f.minX < 2 && f.width < sw - 20
        if railLeft != left { DispatchQueue.main.async { railLeft = left } }
    }
    func updateWide(_ w: Bool) { if sideWide != w { DispatchQueue.main.async { sideWide = w } } }
    func updateRail(_ r: Bool) { if spRail != r { DispatchQueue.main.async { spRail = r } } }
    var body: some View {
        GeometryReader { g in
            let wide = g.size.width >= 700
            let _ = updateWide(wide)
            let _ = updateSide()
            let _ = updateRail(g.size.width >= 450 || (g.size.width >= 340 && g.size.height / max(1, g.size.width) < 1.8))   // Spotify: side pill on wide screens, bottom bar on a normal iPhone
            let panelW = max(340, min(440, g.size.width * 0.42))
            ZStack(alignment: .topLeading) {
                // Home moves over in one step (re-laying it out every frame is what made it choppy);
                // only the panel itself slides, which is a cheap GPU move at 120 fps.
                main
                    .padding(.leading, wide && showPlayer && player.current != nil ? panelW + 20 : 0)
                    .animation(nil, value: showPlayer)
                if wide && player.current != nil {
                    SidePlayerPanel(show: $showPlayer, width: panelW, height: g.size.height)
                }
            }
            .sheet(isPresented: Binding(get: { showPlayer && !wide }, set: { showPlayer = $0 })) { if th.style == .spotify { SpotifyPlayer() } else { PlayerView() } }
        }
        .background(th.surface.ignoresSafeArea())
        .overlay { if !prefs.onboarded { OnboardingView().transition(.opacity) } }
        .overlay(alignment: .top) { UpdateBanner().animation(.spring(response: 0.4, dampingFraction: 0.8), value: Updater.shared.newVersion) }
        .onAppear { Updater.shared.check() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in Updater.shared.check() }
        .onReceive(NotificationCenter.default.publisher(for: .init("shirClosePlayer"))) { _ in if !sideWide { showPlayer = false } }
        // Split screen: the window can move sides without changing size, so check where it sits once a second
        // (only changes state when the side actually changed, so it costs nothing otherwise).
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in updateSide() }
        .tint(th.accent)
        .onChange(of: now.id) { _, _ in th.update(for: player.current) }
        .background(HiddenWeb().frame(width: 1, height: 1).opacity(0.01))
        .preferredColorScheme(.dark)
    }
    var main: some View {
        VStack(spacing: 0) {
            ZStack {
                stack(.home) { HomeView() }
                stack(.search) { SearchView() }
                stack(.library) { LibraryView() }
                stack(.settings) { SettingsView() }
            }
            .safeAreaInset(edge: .bottom) {
                if player.current != nil && !(showPlayer && sideWide) { miniBar { withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { showPlayer = true } }.padding(railLeft ? .leading : .trailing, th.style == .spotify && spRail ? (rail.held ? 118 : 90) : 0)   // the bar moves aside when the pill widens, like Spotify
                    .animation(.spring(response: 0.3, dampingFraction: 0.8), value: rail.held).padding(.bottom, 6).ignoresSafeArea(.container, edges: .trailing) }
            }
            if th.style != .spotify { NavBar(tab: $tab).ignoresSafeArea(.container, edges: .trailing) }
            else if !spRail { SpotifyNavBar(tab: $tab) }
        }
        .overlay(alignment: railLeft ? .bottomLeading : .bottomTrailing) {
            if th.style == .spotify && spRail {
                // A fixed-width slot, so the pill grows equally to both sides; sits a little in from the edge
                SpotifyRail(tab: $tab).frame(width: 90).padding(railLeft ? .leading : .trailing, 4).padding(.bottom, 4)
                    .ignoresSafeArea(.container, edges: railLeft ? .leading : .trailing)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .init("shirOpenSettings"))) { _ in tab = .settings }
        .onChange(of: tab) { _, t in nav.tab = t.rawValue }
    }
    @ViewBuilder func miniBar(_ open: @escaping () -> Void) -> some View {
        if th.style == .spotify { SpotifyMini(open: open) } else { MiniPlayer(open: open) }
    }
    @ViewBuilder func stack<V: View>(_ t: AppTab, @ViewBuilder _ v: () -> V) -> some View {
        NavigationStack(path: Binding(get: { nav.paths[t.rawValue] ?? [] }, set: { nav.paths[t.rawValue] = $0 })) {
            v().navigationDestination(for: Route.self, destination: destination)
        }
            .opacity(tab == t ? 1 : 0).allowsHitTesting(tab == t)
    }
}

struct NavBar: View {
    @Binding var tab: AppTab
    @ObservedObject var th = Theme.shared
    var body: some View {
        HStack {
            ForEach(AppTab.allCases, id: \.rawValue) { t in
                Button { tab = t } label: {
                    VStack(spacing: 4) {
                        Image(systemName: t.icon).font(.system(size: 20, weight: .semibold))
                            .frame(width: 64, height: 32)
                            .background(tab == t ? th.container : .clear, in: Capsule())
                        Text(t.title).font(.caption.weight(.medium))
                    }
                    .foregroundStyle(tab == t ? th.accent : .secondary)
                    .frame(maxWidth: .infinity)
                }.buttonStyle(.plain)
            }
        }
        .padding(.top, 10).padding(.bottom, 4)
        .background(th.surface.opacity(0.98).ignoresSafeArea(edges: .bottom))
    }
}

struct HiddenWeb: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView { Backend.shared.webView }
    func updateUIView(_ v: UIView, context: Context) {}
}

// MARK: - Mini player (gold pill with round controls, like the original)

struct MiniPlayer: View {
    @ObservedObject var p = Player.shared
    @ObservedObject var th = Theme.shared
    let open: () -> Void
    var body: some View {
        if let t = p.current {
            HStack(spacing: 10) {
                Artwork(url: t.art, size: 50, round: true)
                    .overlay(Circle().trim(from: 0, to: CGFloat(p.duration > 0 ? min(1, p.time / p.duration) : 0))
                        .stroke(th.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(t.title).font(.headline).lineLimit(1)
                    Text(p.loading ? "Loading…" : (p.error ?? t.artistLine)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                roundButton("backward.end.fill", filled: false) { p.previous() }
                if p.loading {
                    ProgressView().frame(width: 48, height: 48).background(th.accent.opacity(0.9), in: Circle())
                } else {
                    roundButton(p.isPlaying ? "pause.fill" : "play.fill", filled: true) { p.toggle() }
                }
                roundButton("forward.end.fill", filled: false) { p.next() }
            }
            .padding(.leading, 8).padding(.trailing, 8).padding(.vertical, 8)
            .background(th.container, in: Capsule())
            .padding(.horizontal, 12)
            .contentShape(Capsule())
            .onTapGesture(perform: open)
        }
    }
    func roundButton(_ icon: String, filled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 17, weight: .bold))
                .frame(width: 48, height: 48)
                .background(filled ? th.accent : th.surface.opacity(0.55), in: Circle())
                .foregroundStyle(filled ? th.onAccent : th.accent)
        }.buttonStyle(.plain)
    }
}

// MARK: - Home (header, mood chips, speed dial, quick picks — like the original)

struct HomeView: View {
    @ObservedObject var k = Kosher.shared
    @ObservedObject var lib = Library.shared
    @ObservedObject var th = Theme.shared
    var body: some View {
        if th.style == .spotify { SpotifyHome() } else { classic }
    }
    var classic: some View {
        ZStack(alignment: .bottomTrailing) {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    // Mood chips (the kosher feed's themes)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(Array(KosherHomeFeed.themes.enumerated()), id: \.offset) { _, th2 in
                                NavigationLink(value: Route.theme(th2.title, th2.query)) {
                                    Text(th2.title).font(.headline).padding(.horizontal, 18).padding(.vertical, 12)
                                        .background(th.container, in: Capsule())
                                }.buttonStyle(.plain)
                            }
                        }.padding(.horizontal)
                    }
                    if k.pendingHome != nil {
                        Button { withAnimation { k.applyPending() } } label: { Label("New picks ready", systemImage: "sparkles").font(.headline) }
                            .buttonStyle(.borderedProminent).frame(maxWidth: .infinity)
                    }
                    if let h = k.home {
                        if !h.speedDial.isEmpty { SpeedDial(items: Array(h.speedDial.filter(k.okItem).prefix(12))) }
                        if !h.quickPicks.filter(k.okSong).isEmpty {
                            let list = h.quickPicks.filter(k.okSong).map(Kosher.track)
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Quick picks").font(.title2.weight(.semibold)).foregroundStyle(th.accent).padding(.horizontal)
                                ForEach(Array(list.prefix(12).enumerated()), id: \.offset) { i, t in TrackRow(t: t, list: list, i: i).id(t.id).padding(.horizontal) }
                            }
                        }
                        if !h.latestReleases.isEmpty { Shelf(title: "New releases") { ForEach(h.latestReleases.filter(k.okAlbum).map(Kosher.album)) { AlbumCard(a: $0) } } }
                        if !h.topSongs.isEmpty {
                            let list = h.topSongs.filter(k.okSong).map(Kosher.track)
                            Shelf(title: "Top songs") { ForEach(Array(list.enumerated()), id: \.offset) { i, t in SongCard(t: t, list: list, i: i).id(t.id) } }
                        }
                        if !h.featuredAlbums.isEmpty { Shelf(title: "Featured albums") { ForEach(h.featuredAlbums.filter(k.okAlbum).map(Kosher.album)) { AlbumCard(a: $0) } } }
                        ForEach(Array(h.mixes.enumerated()), id: \.offset) { _, m in
                            let list = m.songs.filter(k.okSong).map(Kosher.track)
                            Shelf(title: m.title) { ForEach(Array(list.enumerated()), id: \.offset) { i, t in SongCard(t: t, list: list, i: i).id(t.id) } }
                        }
                        ForEach(Array(h.sections.enumerated()), id: \.offset) { _, s in
                            let songs = s.items.filter(k.okItem).compactMap { if case let .song(x) = $0 { return Kosher.track(x) } else { return nil } }
                            Shelf(title: s.title) {
                                ForEach(s.items.filter(k.okItem), id: \.id) { item in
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
                        }.frame(maxWidth: .infinity).padding(.top, 60)
                    }
                    if !lib.recent.isEmpty {
                        let list = Array(lib.recent.prefix(15))
                        Shelf(title: "Recently played") { ForEach(Array(list.enumerated()), id: \.offset) { i, t in SongCard(t: t, list: list, i: i).id(t.id) } }
                    }
                }.padding(.vertical).padding(.bottom, 90)
            }
            .ignoresSafeArea(.container, edges: .trailing)
            .refreshable { await k.refreshNow() }
            // Shuffle button, like the original's floating shuffle
            if let h = k.home, !h.quickPicks.isEmpty {
                Button { Player.shared.play(h.quickPicks.filter(k.okSong).map(Kosher.track).shuffled()) } label: {
                    Image(systemName: "shuffle").font(.system(size: 24, weight: .bold))
                        .frame(width: 64, height: 64)
                        .background(th.container, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .foregroundStyle(th.accent)
                        .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                }.buttonStyle(.plain).padding(.trailing, 18).padding(.bottom, 12)
            }
        }
        .background(th.surface)
        .navigationTitle("Home")
        .onAppear { if k.home == nil { k.loadHome() }; if let h = k.home { Backend.shared.prepare(h.quickPicks.filter(k.okSong).map(Kosher.track)) } }
        .onChange(of: k.home?.quickPicks.first?.id) { _, _ in if let h = k.home { Backend.shared.prepare(h.quickPicks.filter(k.okSong).map(Kosher.track)) } }
    }
}

/// 3-column grid of shaped tiles with the name on the artwork; first tile plays a random pick.
struct SpeedDial: View {
    let items: [KosherFeedItem]
    @ObservedObject var th = Theme.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Speed dial").font(.title.weight(.semibold)).foregroundStyle(th.accent).padding(.horizontal)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 190), spacing: 12)], spacing: 12) {
                Button { playRandom() } label: {
                    RoundedRectangle(cornerRadius: 22, style: .continuous).fill(th.container)
                        .aspectRatio(1, contentMode: .fit)
                        .overlay(Image(systemName: "dice.fill").font(.system(size: 44)).foregroundStyle(th.accent))
                }.buttonStyle(.plain)
                ForEach(Array(items.prefix(11).enumerated()), id: \.offset) { i, item in tile(item, i) }
            }.padding(.horizontal)
        }
    }
    @ViewBuilder func tile(_ item: KosherFeedItem, _ i: Int) -> some View {
        let shape = TileShape.for(item.id, index: i + 1).shape()
        switch item {
        case let .artist(a):
            NavigationLink(value: Route.artist(a.id, a.title)) { tileBody(a.thumbnail ?? "", a.title, chevron: true, shape) }.buttonStyle(.plain)
        case let .album(a):
            NavigationLink(value: Route.album(a.id)) { tileBody(a.thumbnail ?? "", a.title, chevron: false, shape) }.buttonStyle(.plain)
        case let .song(s):
            let t = Kosher.track(s)
            Button { Player.shared.play(t) } label: { tileBody(t.art, t.title, chevron: false, shape) }.buttonStyle(.plain)
                .contextMenu { TrackMenu(t: t) }
        }
    }
    func tileBody(_ thumb: String, _ title: String, chevron: Bool, _ shape: AnyShape) -> some View {
        Color.clear.aspectRatio(1, contentMode: .fit)
            .overlay(RemoteImage(url: artURL(thumb, 400)) { $0.resizable().scaledToFill() } placeholder: { th.container })
            .overlay(LinearGradient(colors: [.clear, .clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom))
            .clipShape(shape)
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 4) {
                    Text(title).font(.headline).lineLimit(1)
                    if chevron { Image(systemName: "chevron.right").font(.caption.bold()) }
                }
                .foregroundStyle(.white).shadow(color: .black.opacity(0.9), radius: 4)
                .padding(.horizontal, 10).padding(.bottom, 10)
            }
    }
    func playRandom() {
        let songs = items.compactMap { if case let .song(s) = $0 { return Kosher.track(s) } else { return nil } }
        if let s = songs.randomElement() { Player.shared.play(s) }
        else if let q = Kosher.shared.home?.quickPicks.filter(Kosher.shared.okSong).randomElement() { Player.shared.play(Kosher.track(q)) }
    }
}

/// A mood/theme chip's page: kosher songs for the theme's search.
struct ThemeView: View {
    let title: String; let query: String
    @LabState private var songs: [Track] = []
    @LabState private var loaded = false
    var body: some View {
        List {
            if !songs.isEmpty {
                HStack {
                    Button { Player.shared.play(songs) } label: { Label("Play", systemImage: "play.fill").labelStyle(.titleAndIcon).padding(.horizontal, 6) }.buttonStyle(.borderedProminent)
                    Button { Player.shared.play(songs.shuffled()) } label: { Image(systemName: "shuffle") }.buttonStyle(.bordered)
                }.listRowBackground(Color.clear)
            }
            ForEach(Array(songs.enumerated()), id: \.offset) { i, t in TrackRow(t: t, list: songs, i: i).id(t.id).listRowBackground(Color.clear) }
            if !loaded { HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear) }
            else if songs.isEmpty { Text("Nothing found right now.").foregroundStyle(.secondary).listRowBackground(Color.clear) }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).background(Theme.shared.surface)
        .safeAreaPadding(.bottom, 70)
        .navigationTitle(title)
        .task {
            guard !loaded else { return }
            let r = (try? await Backend.shared.search(query, "song")) ?? SearchResults()
            songs = Kosher.shared.filter(r).songs; loaded = true
            Backend.shared.prepare(songs)
        }
    }
}


/// Search and add songs straight into a playlist.
struct AddSongsSheet: View {
    let playlistId: String
    @ObservedObject var lib = Library.shared
    @ObservedObject var k = Kosher.shared
    @Environment(\.dismiss) private var dismiss
    @LabState private var q = ""
    @LabState private var res: [Track] = []
    @LabState private var busy = false
    var body: some View {
        NavigationStack {
            List {
                if busy { ProgressView() }
                ForEach(res) { t in
                    let p = lib.playlists.first { $0.id == playlistId }
                    let inIt = p?.tracks.contains { $0.id == t.id } ?? false
                    HStack(spacing: 12) {
                        Artwork(url: t.art, size: 48)
                        VStack(alignment: .leading) { Text(t.title).lineLimit(1); Text(t.artistLine).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                        Spacer()
                        Button { if let p, !inIt { lib.add(t, to: p) } } label: {
                            Image(systemName: inIt ? "checkmark.circle.fill" : "plus.circle").font(.title2).foregroundStyle(Theme.shared.accent)
                        }.buttonStyle(.plain)
                    }
                }
            }
            .searchable(text: $q, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find songs")
            .onSubmit(of: .search) { run() }
            .navigationTitle("Add songs").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }
    func run() {
        let text = q; guard !text.isEmpty else { return }
        busy = true
        Task { let r = (try? await Backend.shared.search(text, "song")) ?? SearchResults(); res = r.songs.filter(k.ok); busy = false }
    }
}


/// The normal iOS search bar, except in the Spotify theme (which draws its own white field).
struct SystemSearch: ViewModifier {
    let on: Bool; @Binding var q: String; let submit: () -> Void
    func body(content: Content) -> some View {
        if on {
            content.searchable(text: $q, placement: .navigationBarDrawer(displayMode: .always), prompt: "Songs, artists, albums").onSubmit(of: .search, submit)
        } else {
            content.toolbar(.hidden, for: .navigationBar)
        }
    }
}


/// The player that slides up beside the app on wide screens (Duo / split screen).
/// It has its own drag state, so pulling it down only redraws the panel, never the whole app,
/// and the slide itself is a plain GPU move (offset) of an already-drawn layer.
struct SidePlayerPanel: View {
    @Binding var show: Bool
    let width: CGFloat
    let height: CGFloat
    @ObservedObject var th = Theme.shared
    @LabState private var drag: CGFloat = 0
    var body: some View {
        Group {
            if th.style == .spotify { SpotifyPlayer(onClose: close).clipShape(RoundedRectangle(cornerRadius: 28)) }
            else { PlayerView(onClose: close) }
        }
        .frame(width: width)
        .background(th.container.opacity(0.5), in: RoundedRectangle(cornerRadius: 28))
        .padding(10)
        .scaleEffect(1 - min(0.06, max(0, drag) / 4000), anchor: .bottom)
        .offset(y: show ? max(0, drag) : height + 60)
        .allowsHitTesting(show)
        // Pull down from the top half of the panel (works alongside its own scrolling)
        .simultaneousGesture(DragGesture(minimumDistance: 14)
            .onChanged { v in
                if v.startLocation.y < height * 0.55 && v.translation.height > 0 && abs(v.translation.height) > abs(v.translation.width) {
                    var t = Transaction(); t.disablesAnimations = true
                    withTransaction(t) { drag = v.translation.height }
                }
            }
            .onEnded { v in
                guard drag > 0 else { return }
                if v.translation.height > 140 || v.predictedEndTranslation.height > 320 {
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) { show = false; drag = 0 }
                } else { withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { drag = 0 } }
            })
    }
    func close() { withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) { show = false } }
}
