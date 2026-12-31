import SwiftUI
import Combine
import ShirKosher

let gold = Color(red: 0.88, green: 0.75, blue: 0.53)

enum Route: Hashable { case artist(String, String), guide(String, String), album(String), songAlbum(Track), playlist(String), liked, downloads, recent, theme(String, String), discography(String, [AlbumItem]), allSongs(String, [Track]), mix(String), station(String, [Track]), seeAll(String), made(String) }

/// One navigation path per tab, so anything (player, mini player) can open an artist page.
@MainActor final class Nav: ObservableObject {
    static let shared = Nav()
    @Published var paths: [Int: [Route]] = [:]
    @Published var tab = 0
    func open(_ r: Route) { paths[tab, default: []].append(r) }
    let toTop = PassthroughSubject<Int, Never>()
    /// The tab you're already on, tapped again: back to its first page; if you're there, up to the top.
    func again(_ t: Int) { if paths[t]?.isEmpty ?? true { toTop.send(t) } else { paths[t] = [] } }
    /// Several singers to choose from (ArtistSheet).
    @Published var choosing: ArtistChoice?
    @Published var playerInFront = false
    func openArtist(of t: Track) { openArtists(t.artists) }
    /// One singer: his page. Several: the list of them, to pick from.
    func openArtists(_ all: [ArtistRef]) {
        let l = Self.choices(all)
        if l.count > 1 { choosing = ArtistChoice(artists: l) } else if let a = l.first ?? all.first(where: { !$0.id.isEmpty }) { openArtist(a) }
    }
    /// The singers that can be opened, each once. One the kosher filter hides isn't offered.
    static func choices(_ all: [ArtistRef]) -> [ArtistRef] {
        var seen = Set<String>()
        return all.filter { a in !a.name.isEmpty && Kosher.shared.ok(ArtistItem(id: a.id, name: a.name, thumb: "")) && seen.insert(a.id.isEmpty ? a.name : a.id).inserted }
    }
    func openArtist(_ a: ArtistRef) {
        guard !a.id.isEmpty else { return }
        NotificationCenter.default.post(name: .init("shirClosePlayer"), object: nil)
        // Already on that artist's page: don't stack a second copy of it
        if case let .artist(id, _)? = paths[tab]?.last, id == a.id { return }
        open(.artist(a.id, a.name))
    }
}

/// What's already known about a page from the tile you tap, so it opens at once (cover, name) and only its songs load.
@MainActor enum Hints {
    static var albums: [String: AlbumItem] = [:]
    static var artists: [String: ArtistItem] = [:]
    static func note(_ a: AlbumItem) { if !a.id.isEmpty && !a.title.isEmpty { albums[a.id] = a } }
    static func note(_ a: ArtistItem) { if !a.id.isEmpty && !a.thumb.isEmpty { artists[a.id] = a } }
}

/// Goes on a tab's main ScrollView, whose content has .id("top").
struct ToTop: ViewModifier {
    let tab: AppTab
    func body(content: Content) -> some View {
        ScrollViewReader { p in
            content.onReceive(Nav.shared.toTop) { t in
                if t == tab.rawValue { withAnimation(.spring(response: 0.5, dampingFraction: 1)) { p.scrollTo("top", anchor: .top) } }
            }
        }
    }
}

/// What the home page shows, in page order: no heading twice, and no song, album or artist twice anywhere on
/// the page (a song with another name, e.g. "(Live)", counts as the same). Something already shown higher up is
/// left out lower down; a shelf is only dropped if that would leave it with fewer than 4, so the page stays full.
struct HomePlan {
    var tiles: [KosherFeedItem] = []
    var hero: AlbumItem?
    var heroSong: Track?
    var latest: [AlbumItem] = []
    var picks: [Track] = []
    var top: [Track] = []
    var albums: [AlbumItem] = []
    var mixes: [(title: String, songs: [Track])] = []
    var sections: [KosherHomeSection] = []

    @MainActor init(_ h: KosherHomeFeed.Content, tiles n: Int, picks maxPicks: Int, hero: Bool, played: [RecentPlay] = []) {
        let k = Kosher.shared
        var used = Set<String>(), heads: Set<String> = ["jump back in", "recently played"]
        func norm(_ t: String) -> String { t.lowercased().filter { $0.isLetter || $0.isNumber } }
        func key(_ i: KosherFeedItem) -> String {
            switch i {
            case let .song(x): return "s:" + KosherHomeFeed.songKey(x)
            case let .album(a): return "a:" + norm(a.title) + "|" + norm(a.artists.first ?? "")
            case let .artist(a): return "r:" + norm(a.title)
            }
        }
        func take(_ items: [KosherFeedItem], min: Int, max: Int = 30, title: String? = nil) -> [KosherFeedItem] {
            if let title, heads.contains(norm(title)) { return [] }
            var seen = Set<String>(), out: [KosherFeedItem] = []
            for i in items where k.okItem(i) {
                let x = key(i)
                if !used.contains(x) && seen.insert(x).inserted { out.append(i) }
                if out.count == max { break }
            }
            guard out.count >= min else { return [] }
            out.forEach { used.insert(key($0)) }
            if let title { heads.insert(norm(title)) }
            return out
        }
        func songs(_ l: [KosherFeedItem]) -> [Track] { l.compactMap { if case let .song(x) = $0 { return Kosher.track(x) }; return nil } }
        func albumsOf(_ l: [KosherFeedItem]) -> [AlbumItem] { l.compactMap { if case let .album(a) = $0 { return Kosher.album(a) }; return nil } }

        tiles = take(h.speedDial, min: 1, max: n)
        // What you played yourself (Jump back in / Recently played) isn't repeated in the picks below it.
        for p in played {
            switch p {
            case let .song(t): used.insert(key(.song(KosherSong(id: t.id, title: t.title, artists: t.artists.map(\.name)))))
            case let .album(a): used.insert(key(.album(KosherAlbum(id: a.id, title: a.title, artists: a.artists.map(\.name)))))
            case .list: break
            }
        }
        // "New" means out this year or last year: the feed's list is the newest of a few artists' albums, which can be years old.
        let thisYear = Calendar.current.component(.year, from: Date())
        let fresh = h.latestReleases.filter { (Int($0.year ?? "") ?? 0) >= thisYear - 1 }
        if hero { self.hero = albumsOf(take(fresh.map { .album($0) }, min: 1, max: 1)).first }
        latest = albumsOf(take(fresh.map { .album($0) }, min: 2, title: "New releases"))
        if hero && self.hero == nil { heroSong = songs(take(h.quickPicks.map { .song($0) }, min: 1, max: 1)).first }
        picks = songs(take(h.quickPicks.map { .song($0) }, min: 2, max: maxPicks, title: "Made for you"))
        top = songs(take(h.topSongs.map { .song($0) }, min: 4, title: "Top songs"))
        albums = albumsOf(take(h.featuredAlbums.map { .album($0) }, min: 4, title: "Popular albums"))
        heads.insert("featuredalbums")
        for m in h.mixes {
            let l = songs(take(m.songs.map { .song($0) }, min: 4, max: 20, title: m.title))
            if !l.isEmpty { mixes.append((m.title, l)) }
        }
        for sec in h.sections {
            let l = take(sec.items, min: 4, max: 20, title: sec.title)
            if !l.isEmpty { sections.append(KosherHomeSection(title: sec.title, items: l, subtitle: sec.subtitle)) }
        }
    }
}

/// The classic home page's shelves under Quick picks (its own view so the compiler checks it quickly).
struct ClassicShelves: View {
    let plan: HomePlan
    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            if !plan.latest.isEmpty { Shelf(title: "New releases") { ForEach(plan.latest) { AlbumCard(a: $0) } } }
            if !plan.top.isEmpty { Shelf(title: "Top songs") { ForEach(Array(plan.top.enumerated()), id: \.offset) { i, t in SongCard(t: t, list: plan.top, i: i).id(t.id) } } }
            if !plan.albums.isEmpty { Shelf(title: "Popular albums") { ForEach(plan.albums) { AlbumCard(a: $0) } } }
            ForEach(plan.mixes, id: \.title) { m in
                Shelf(title: m.title) { ForEach(Array(m.songs.enumerated()), id: \.offset) { i, t in SongCard(t: t, list: m.songs, i: i).id(t.id) } }
            }
            ForEach(plan.sections, id: \.title) { s in
                let songs = s.items.compactMap { if case let .song(x) = $0 { return Kosher.track(x) } else { return nil } }
                Shelf(title: s.title) {
                    ForEach(s.items, id: \.id) { item in
                        switch item {
                        case let .artist(a): ArtistCard(a: ArtistItem(id: a.id, name: a.title, thumb: a.thumbnail ?? ""))
                        case let .album(a): AlbumCard(a: Kosher.album(a))
                        case let .song(x): SongCard(t: Kosher.track(x), list: songs, i: songs.firstIndex { $0.id == x.id } ?? 0)
                        }
                    }
                }
            }
        }
    }
}

/// Pull the full-screen player down to close it, like Spotify: it follows the finger and closes past ~140 pt or on a
/// quick flick; otherwise it springs back. Only a drag that starts in the top part (artwork, title) counts, so the
/// lyrics and queue further down still scroll normally.
/// Whether pulling the player down may close it: only with the page at its top, and not in full-screen lyrics or the queue.
@MainActor final class PlayerDrag {
    static let shared = PlayerDrag()
    var atTop = true, inList = false
    /// Two columns (lyrics or Up Next on the right): only the right-hand column is a list, so pulls starting left of this go.
    var listFromX: CGFloat = 0
    var allowed: Bool { atTop && !inList }
    /// A pull from the strip at the top (the grabber line) always closes the player; elsewhere only outside a list.
    func allowed(at p: CGPoint) -> Bool { p.y < 120 || (atTop && (!inList || (listFromX > 0 && p.x < listFromX))) }
}

struct PullDownToClose: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    @LabState private var y: CGFloat = 0
    @LabState private var on = false
    func body(content: Content) -> some View {
        let h = UIScreen.main.bounds.height
        content
            .offset(y: y)
            .simultaneousGesture(
                DragGesture(minimumDistance: 14, coordinateSpace: .global)
                    .onChanged { v in
                        if !on { on = PlayerDrag.shared.allowed(at: v.startLocation) && v.startLocation.y < h * 0.6 && v.translation.height > abs(v.translation.width) }
                        if on { y = max(0, v.translation.height) }
                    }
                    .onEnded { v in
                        defer { on = false }
                        guard on else { return }
                        if v.translation.height > 140 || v.predictedEndTranslation.height > 420 {
                            withAnimation(.easeOut(duration: 0.18)) { y = h }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                                var t = Transaction(); t.disablesAnimations = true
                                withTransaction(t) { dismiss() }      // it stays down: put back up, it was seen again for a moment as it went
                            }
                        } else {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) { y = 0 }
                        }
                    }
            )
    }
}

/// Refresh by pulling up past the bottom of the page, not by pulling down at the top. Only on purpose: the finger
/// has to be on the screen and drag well past the end ("Let go to refresh" shows), then let go. Flicking down the
/// page and bouncing off the end never refreshes, and dragging back before letting go cancels it.
struct PullUpRefresh: ViewModifier {
    let action: () async -> Void
    @LabState private var armed = false
    @LabState private var busy = false
    @LabState private var dragging = false
    @LabState private var over: CGFloat = 0
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .onScrollGeometryChange(for: CGFloat.self) { g in
                    g.contentSize.height > g.containerSize.height
                        ? g.contentOffset.y + g.containerSize.height - g.contentInsets.bottom - g.contentSize.height : 0
                } action: { _, v in
                    over = v
                    guard dragging, !busy else { return }
                    if v > 90 && !armed { armed = true; Haptics.like() }
                    else if v < 60 && armed { armed = false }
                }
                .onScrollPhaseChange { _, phase in
                    let now = phase == .interacting
                    if dragging && !now && armed && !busy {
                        armed = false; busy = true
                        Task { await action(); busy = false }
                    } else if !now { armed = false }
                    dragging = now
                }
                .overlay(alignment: .bottom) {
                    if armed || busy {
                        HStack(spacing: 8) {
                            if busy { ProgressView().tint(.white) } else { Image(systemName: "arrow.clockwise") }
                            Text(busy ? "Refreshing…" : "Let go to refresh").font(.system(size: 14, weight: .semibold))
                        }
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(.black.opacity(0.75), in: Capsule()).foregroundStyle(.white)
                        .padding(.bottom, 110).transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.2), value: armed || busy)
        } else {
            content.refreshable { await action() }
        }
    }
}

/// Grey rows while songs load.
struct SkeletonRows: View {
    var count = 7
    @LabState private var dim = false
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            ForEach(0..<count, id: \.self) { i in
                VStack(alignment: .leading, spacing: 7) {
                    RoundedRectangle(cornerRadius: 4).frame(width: [190, 150, 220, 170][i % 4], height: 14)
                    RoundedRectangle(cornerRadius: 4).frame(width: [110, 90, 130, 100][i % 4], height: 11)
                }
            }
        }
        .foregroundStyle(.white.opacity(dim ? 0.06 : 0.13))
        .onAppear { withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { dim = true } }
        .accessibilityLabel("Loading")
    }
}

// MARK: - Shared bits

struct Artwork: View {
    let url: String; var size: CGFloat = 48; var round = false
    var body: some View {
        RemoteImage(url: artURL(url, size > 100 ? 544 : 226)) { $0.resizable().scaledToFill() } placeholder: { Color.white.opacity(0.08) }
            .frame(width: size, height: size)
            .scaleEffect(round && zoomPhoto(url) ? 1.4 : 1, anchor: UnitPoint(x: 0.5, y: 0.18))   // an album cover in a circle: zoom in on the face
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
        if Kosher.shared.isAdminDevice {
            Button(role: .destructive) { Kosher.shared.hideNoSinging(t) } label: { Label("No singing – hide this song", systemImage: "mic.slash") }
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
                    Text(t.title).lineLimit(1).foregroundStyle(now.playing(t.id) ? Theme.shared.accent : .primary)
                    Text(t.artistLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if lib.isDownloaded(t) { Image(systemName: "arrow.down.circle.fill").font(.caption).foregroundStyle(.secondary) }
                Menu { TrackMenu(t: t) } label: { Image(systemName: "ellipsis").padding(8) }.foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(Press())
        .contextMenu { TrackMenu(t: t) }
    }
}

struct AlbumCard: View {
    let a: AlbumItem
    var body: some View {
        let _ = Hints.note(a)
        NavigationLink(value: Route.album(a.id)) {
            VStack(alignment: .leading, spacing: 4) {
                Artwork(url: a.thumb, size: 140)
                Text(a.title).font(.subheadline).lineLimit(1)
                Text([a.artists.map(\.name).joined(separator: ", "), a.year ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }.frame(width: 140)
        }.buttonStyle(Press())
    }
}

struct ArtistCard: View {
    let a: ArtistItem
    var body: some View {
        let _ = Hints.note(a)
        NavigationLink(value: Route.artist(a.id, a.name)) {
            VStack(spacing: 6) {
                Artwork(url: a.thumb, size: 110, round: true)
                Text(a.name).font(.subheadline).lineLimit(1)
            }.frame(width: 110)
        }.buttonStyle(Press())
    }
}

struct Shelf<Content: View>: View {
    let title: String; @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title2.weight(.semibold)).foregroundStyle(Theme.shared.accent).pageEdge()
            ScrollView(.horizontal, showsIndicators: false) { LazyHStack(alignment: .top, spacing: 14) { content }.pageEdge() }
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
        }.buttonStyle(Press()).contextMenu { TrackMenu(t: t) }
    }
}

@MainActor func destination(_ r: Route) -> some View {
    Group {
        switch r {
        case let .artist(id, name): if Theme.shared.style == .appleMusic { AMArtistPage(id: id, name: name) } else { ArtistView(id: id, name: name) }
        case let .guide(id, name): AMGuidePage(id: id, name: name)
        case let .album(id): AlbumView(id: id)
        case let .songAlbum(t): AlbumView(id: "", song: t)
        case let .discography(name, albums): DiscographyView(name: name, albums: albums)
        case let .allSongs(name, songs): if Theme.shared.style == .appleMusic { AMSongsPage(title: name, songs: songs) } else if Theme.shared.style == .spotify { SpSongsPage(title: name, songs: songs) } else { AllSongsView(name: name, songs: songs) }
        case let .seeAll(title): AMSeeAllPage(title: title)
        case let .station(artist, songs): if Theme.shared.style == .spotify { SpStationPage(artist: artist, seeds: songs) } else { AMStationPage(artist: artist, seeds: songs) }
        case let .made(id): MadePage(id: id)
        case let .mix(id): if Theme.shared.style == .appleMusic { AMMixPage(id: id) } else { MixPage(id: id) }
        case let .playlist(id): if Theme.shared.style == .appleMusic { AMPlaylistPage(id: id) } else if Theme.shared.style == .spotify { SpotifyPlaylistPage(id: id) } else { PlaylistView(id: id) }
        case .liked: if Theme.shared.style == .appleMusic { AMListPage(kind: .liked) } else if Theme.shared.style == .spotify { SpotifyListPage(kind: .liked) } else { TrackListView(title: "Liked songs") { Library.shared.liked } }
        case .downloads: if Theme.shared.style == .appleMusic { AMListPage(kind: .downloads) } else if Theme.shared.style == .spotify { SpotifyListPage(kind: .downloads) } else { TrackListView(title: "Downloads") { Library.shared.downloads } }
        case .recent: if Theme.shared.style == .appleMusic { AMListPage(kind: .recent) } else if Theme.shared.style == .spotify { SpotifyListPage(kind: .recent) } else { TrackListView(title: "Recently played") { Library.shared.recent } }
        case let .theme(title, q): if Theme.shared.style == .appleMusic { AMThemePage(title: title, query: q) } else if Theme.shared.style == .spotify { SpotifyThemePage(title: title, query: q) } else { ThemeView(title: title, query: q) }
        }
    }
}

// MARK: - Artist / Album

struct AlbumView: View {
    let id: String
    var song: Track? = nil      // opened from a song: its album is looked up
    @ObservedObject var k = Kosher.shared
    @ObservedObject var th = Theme.shared
    @ObservedObject var dates = ReleaseDates.shared
    @LabState private var page: AlbumPage?
    @LabState private var realId = ""
    @LabState private var failed = false
    var body: some View {
        if th.style == .appleMusic { AMAlbum(id: id, song: song) } else if th.style == .spotify { SpotifyAlbum(id: id, song: song) } else { classic }
    }
    var classic: some View {
        ScrollView {
            if let p = page {
                let item = AlbumItem(id: id, title: p.title, artists: p.artists, year: p.year, thumb: p.thumb, kind: p.kind)
                let songs = k.ok(item) ? p.songs.filter(k.ok) : []
                VStack(spacing: 14) {
                    Artwork(url: p.thumb, size: 220)
                    Text(p.title).font(.title2.bold()).multilineTextAlignment(.center)
                    if let a = p.artists.first, !a.id.isEmpty {
                        Button { Nav.shared.openArtists(p.artists) } label: { Text(p.artists.map(\.name).joined(separator: ", ")).foregroundStyle(gold) }
                    } else { Text(p.artists.map(\.name).joined(separator: ", ")).foregroundStyle(.secondary) }
                    if !p.year.isEmpty { Text(p.label + " · " + dates.text(realId, p)).font(.caption).foregroundStyle(.secondary) }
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
        .task { if page == nil { do { let (real, p) = try await Backend.shared.album(id, song: song); realId = real; page = p; Backend.shared.prepare(p.songs); await dates.find(real, p) } catch { failed = true } } }
    }
}

// MARK: - Library

struct LibraryView: View {
    @ObservedObject var lib = Library.shared
    @ObservedObject var th = Theme.shared
    @LabState private var newName = ""
    @LabState private var askName = false
    var body: some View {
        if th.style == .appleMusic { AMLibrary() } else if th.style == .spotify { SpotifyLibrary() } else { classic }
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
                SpotifyImportRow()
                ForEach(lib.playlists) { p in
                    NavigationLink(value: Route.playlist(p.id)) { Label("\(p.name) (\(p.tracks.count))", systemImage: "music.note.list") }.holdPlaylist(p)
                }
                .onDelete { idx in idx.map { lib.playlists[$0] }.forEach(lib.deletePlaylist) }
                Button { newName = ""; askName = true } label: { Label("New playlist", systemImage: "plus") }
            }
        }
        .scrollContentBackground(.hidden).background(Theme.shared.surface)
        .safeAreaPadding(.bottom, 70)
        .navigationTitle("Library")
        .toolbar { LibraryEditButton().font(.body) }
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
    @ObservedObject var th = Theme.shared       // or the picker went on naming the theme before
    @LabState private var pw = ""
    @LabState private var pwWrong = false
    var version: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] as? String ?? "?") (\(i?["CFBundleVersion"] as? String ?? "?"))"
    }
    var body: some View {
        Form {
            AccountSection()
            Section(header: Text("Theme"), footer: Text("Material You takes its colours from the song that's playing.")) {
                Picker("Theme", selection: Binding(get: { th.style }, set: { th.setStyle($0) })) {
                    ForEach(Theme.Style.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            }
            Section(footer: Text("On Shir's own mixes, stations and playlists.")) {
                if Theme.shared.style != .spotify { Toggle("Shir logo in the corner", isOn: $prefs.cornerLogo) }
            }
            Section(header: Text("App icon")) { AppIconPicker() }
            Section(footer: Text("Playlists, liked songs and listening history, once.")) {
                NavigationLink("Bring your music from Spotify") { SpotifyImportView() }
            }
            NoticeSettings()
            Section(footer: Text("Off by default. When on, songs by female vocalists are shown too.")) {
                Toggle("Female Music", isOn: $k.femaleMusic)
            }
            Section(footer: Text("When off, music videos are hidden from search, artist pages and radio – only audio songs show.")) {
                Toggle("Music videos", isOn: $prefs.musicVideos)
            }
            Section(footer: Text(prefs.crossfade == 0
                                 ? "Off: each song starts the moment the last one ends, with no gap, so albums whose songs run into each other play straight through."
                                 : "The end of each song fades into the next over \(Int(prefs.crossfade)) seconds.")) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack { Text("Crossfade"); Spacer(); Text(prefs.crossfade == 0 ? "Off" : "\(Int(prefs.crossfade)) s").foregroundStyle(.secondary).monospacedDigit() }
                    Slider(value: $prefs.crossfade, in: 0...12, step: 1)
                }
            }
            Section(footer: Text("When the queue ends, keep playing similar kosher songs.")) {
                Toggle("Autoplay similar songs", isOn: $p.radio)
            }
            Section(footer: Text(act.enabled
                ? "On. The app admin can see what you're playing and can control playback (pause, skip, change the song) from their side."
                : "Off. When the admin turns this on, they can see what you're playing and control playback from their side.")) {
                LabeledContent("Listening activity", value: act.enabled ? "On" : "Off")
            }
            Section(footer: Text("Every song you listen to for 30 seconds or more is saved to your Shir account, for a year-end Rewind of what you listened to most. The app admin can see this history.")) {
                LabeledContent("Listening history", value: "Saved")
            }
            Section("Admin") {
                if k.adminUnlocked {
                    Toggle("Kosher filter", isOn: $k.filterEnabled)
                    NavigationLink("Add songs") { OwnSongsView() }
                    NavigationLink("Diagnostics log") { LogView() }
                    Button("Lock admin") { k.lock() }
                } else {
                    SecureField("Admin password", text: $pw)
                    Button("Unlock") { pwWrong = !k.unlock(pw); pw = "" }
                    if pwWrong { Text("Wrong password").foregroundStyle(.red) }
                }
            }
            MusixmatchSection()
            Section("Storage") {
                Text("\(lib.downloads.count) downloaded songs")
                Button("Clear cached songs (keeps downloads)") { lib.trimCache(limit: 0) }
            }
            Section("About") {
                LabeledContent("Version", value: "Shir \(version)")
                LabeledContent("Karaoke voice model", value: "Ultimate Vocal Remover")
                Text("All-Swift Shir, built on a Raspberry Pi 400.").font(.caption).foregroundStyle(.secondary)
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
                    if p.videoOn { VideoCover(t: t, width: g.size.width - 48, maxHeight: art) }
                    else { Artwork(url: t.art, size: art).shadow(color: .black.opacity(0.5), radius: 24, y: 10) }
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(t.title).font(.title2.bold()).lineLimit(1)
                            Text(t.artistLine).font(.title3).foregroundStyle(.secondary).lineLimit(1)
                                .onTapGesture { Nav.shared.openArtist(of: t) }
                        }
                        Spacer()
                        ShareLink(item: songLink(t.id)) {
                            Image(systemName: "square.and.arrow.up").font(.system(size: 20, weight: .semibold))
                                .frame(width: c ? 44 : 52, height: c ? 44 : 52).background(th.container, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .foregroundStyle(th.accent)
                        }
                        TonalButton(icon: lib.isLiked(t) ? "heart.fill" : "heart", size: c ? 44 : 52) { lib.toggleLike(t) }
                    }
                    if let e = p.error { Text(e).font(.caption).foregroundStyle(.red) }
                    VStack(spacing: 6) {
                        ClassicSeek(duration: p.duration)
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
                        }.buttonStyle(Press())
                        TonalButton(icon: "forward.end.fill", size: big) { p.next() }
                    }
                    HStack(spacing: c ? 4 : 8) {
                        TonalButton(icon: "quote.bubble", size: small) { withAnimation { showLyrics = true } }
                        TonalButton(icon: "list.bullet", size: small) { withAnimation { showQueue = true } }
                        TonalButton(icon: "shuffle", size: small, active: p.shuffle) { p.shuffle.toggle() }
                        TonalButton(icon: p.repeatOne ? "repeat.1" : "repeat", size: small, active: p.repeatOne || p.repeatAll) { p.cycleRepeat() }
                        TonalButton(icon: "dot.radiowaves.left.and.right", size: small, active: p.radio) { p.radio.toggle() }
                        Spacer()
                        TonalButton(icon: lib.isDownloaded(t) ? "arrow.down.circle.fill" : "arrow.down.circle", size: small, active: lib.isDownloaded(t)) {
                            lib.isDownloaded(t) ? lib.removeDownload(t) : lib.download(t)
                        }
                        Menu { SwitchToVideoItem(t: t); TrackMenu(t: t) } label: {
                            Image(systemName: "ellipsis").font(.system(size: small * 0.4, weight: .semibold)).frame(width: small, height: small)
                                .background(th.container, in: RoundedRectangle(cornerRadius: small * 0.35, style: .continuous)).foregroundStyle(th.accent)
                        }.accessibilityLabel("More")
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
                JamButton()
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
                        }.buttonStyle(Press()).listRowBackground(Color.clear).id(i)
                    }.onDelete { idx in idx.sorted(by: >).forEach(p.removeFromQueue) }
                }
                .listStyle(.plain).scrollContentBackground(.hidden)
                .onAppear { proxy.scrollTo(p.index, anchor: .center) }
            }
        }
    }
}

// MARK: - Root with a Material 3 bottom navigation bar (like the original app)

enum AppTab: Int, CaseIterable { case home, search, library, settings, new     // "New" is only in the Apple Music theme
    var title: String { ["Home", "Search", "Library", "Settings", "New"][rawValue] }
    var icon: String { ["house.fill", "magnifyingglass", "square.stack.fill", "gearshape.fill", "square.grid.2x2.fill"][rawValue] }
}

struct RootView: View {
    @ObservedObject var now = NowID.shared     // not the whole Player: it would redraw every screen on each change
    let player = Player.shared
    @ObservedObject var th = Theme.shared
    @LabState private var tab = AppTab.home
    @LabState private var showPlayer = false
    @Namespace private var cards           // Apple Music: a card grows into its page (AMMotion)
    @ObservedObject var prefs = Prefs.shared
    @ObservedObject var nav = Nav.shared
    @ObservedObject var jam = Jam.shared
    /// How the window is laid out. Read from the window itself, never from the space SwiftUI offers: that shrinks when
    /// the keyboard opens, which made a normal iPhone look like a Duo and switched the bar to the side pill.
    struct Shape: Equatable {
        var size = UIScreen.main.bounds.size
        var wide = false          // the player opens beside the page
        var roomy = false         // a big screen either way up: wider margins
        var rail = false          // tab pill at the side
        var railLeft = false      // the pill goes on the left: the system's own side for bars in split screen, like Spotify
        var system = false        // the system keeps a side for bars here: its own tab bar goes there (SystemRail)
        var along = false         // the Duo's inner screen upright: that same system bar, lying along the bottom, as Spotify does
        var bottom: CGFloat = 0   // home indicator
    }
    @LabState private var shape = Shape()
    @LabState private var chromeH: CGFloat = 0
    var panelW: CGFloat { max(330, min(430, shape.size.width * 0.394)) }
    var shift: CGFloat { panelW + 16 }
    var spotify: Bool { th.style == .spotify }
    var fullScreen: Bool { th.style == .spotify || th.style == .appleMusic }
    var am: Bool { th.style == .appleMusic }
    /// The player beside the page on wide screens. Apple Music keeps its full-screen player there too (two columns).
    var sidePanel: Bool { shape.wide && !am }
    /// Apple Music on iOS 26.1+: the system's own tab bar (see AMTabs).
    var nativeTabs: Bool { am && amNative }

    /// The phone screen itself (with CarPlay on, the app counts as active while the phone is locked).
    var phoneState: UIScene.ActivationState? { UIApplication.shared.connectedScenes.first { $0 is UIWindowScene }?.activationState }
    /// SwiftUI also reports the player as "closed" when it only moves between full screen and beside the page (the Duo
    /// opening, or iOS trying other window sizes for its app switcher pictures while Shir is in the background). Only
    /// you closing it counts, so it's still open when you come back.
    func closePlayer(_ shown: Bool) {
        if shown || (!sidePanel && phoneState == .foregroundActive) { showPlayer = shown }
    }

    /// Apple Music's player moves by itself (AMRise), so iOS puts it there and takes it away without a movement of its own.
    func raisePlayer() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)      // the keyboard would take part of its room
        guard am, !sidePanel else { showPlayer = true; return }
        guard !showPlayer, player.current != nil else { return }
        AMRise.shared.ready()
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) { showPlayer = true }
    }
    func lowerPlayer() {
        guard am, !sidePanel, showPlayer else { showPlayer = false; return }
        AMRise.shared.close { var t = Transaction(); t.disablesAnimations = true; withTransaction(t) { showPlayer = false } }
    }

    func updateShape() {
        // In the background iOS resizes the window for its pictures; the real size is read again on coming back.
        if phoneState == .background { return }
        // At launch no window is "key" yet; any window of the app will do, and if there's none, look again straight away.
        guard let w = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene).flatMap { $0.keyWindow ?? $0.windows.first } }).first else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { updateShape() }; return
        }
        let s = w.bounds.size, i = w.safeAreaInsets, usable = s.width - i.left - i.right
        guard usable > 100 else { return }
        var n = Shape(size: s, bottom: i.bottom)
        n.wide = usable >= 700 && s.height >= 500     // an iPhone on its side is wide but far too short for a panel
        n.roomy = usable >= 600 && s.height >= 500
        // Side pill on wide screens and on the Duo's outer screen (system column at the side, squarer than any iPhone).
        n.rail = usable >= 450 || i.right >= 40 || (usable >= 340 && s.height / s.width < 1.6)
        let f = w.convert(w.bounds, to: w.screen.coordinateSpace)
        n.railLeft = f.minX < 2 && f.width < w.screen.bounds.width - 20
        // iOS says itself which side the bar goes, the outer edge of either half in split screen. A window's position
        // can't tell: the right half also reports starting at 0, which put the pill on the inner side there.
        if let left = VerticalEdge.of(w.traitCollection), i.left >= 30 || i.right >= 30 || f.width < w.screen.bounds.width - 20 {
            n.railLeft = left; n.rail = true
            if #available(iOS 26.1, *) { n.system = true }
        } else if abs(i.left - i.right) >= 30, f.width < w.screen.bounds.width - 20 { n.railLeft = i.left > i.right }
        if !n.system, UIDevice.current.userInterfaceIdiom == .phone, s.width >= 600, s.height > s.width, #available(iOS 27.0, *) { n.along = true }
        guard n != shape else { return }
        shape = n
        PanelMotion.shared.shift = shift
        PanelMotion.shared.jump(to: n.wide && !am && showPlayer && player.current != nil ? 1 : 0)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            pages
            if sidePanel {
                if player.current != nil {
                    // Pinned to the real top of the window, whatever the safe areas are.
                    Color.clear.modifier(FullHeight { SidePlayerPanel(show: $showPlayer, width: panelW, height: shape.size.height) })
                        .ignoresSafeArea(.container, edges: .vertical)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(GeometryReader { g in Color.clear.onChange(of: g.size) { _, _ in updateShape() } }.allowsHitTesting(false))
        .overlay {
            // Bars stay at the bottom of the screen; the keyboard slides over them.
            Chrome(tab: $tab, shape: shape, height: $chromeH, native: nativeTabs, open: raisePlayer)
                .ignoresSafeArea(.keyboard)
        }
        // Spotify's player fills the whole screen to the corners (a sheet leaves a gap at the top and sides); pull it
        // down to close, with the page showing behind it as it goes. The classic player stays a sheet.
        .fullScreenCover(isPresented: Binding(get: { showPlayer && !sidePanel && fullScreen }, set: closePlayer)) {
            fullPlayer
        }
        .sheet(isPresented: Binding(get: { showPlayer && !sidePanel && !fullScreen }, set: closePlayer)) { classicPlayer }
        .environment(\.pageEdge, shape.roomy ? 24 : 16)
        .overlay { if am { AMNoteView() } }
        .background(th.surface.ignoresSafeArea())
        .overlay { if !prefs.onboarded { OnboardingView().transition(.opacity) } }
        .overlay { AccountGate() }
        .overlay { if !prefs.themeChosen, !Lab.on { ThemeGate().transition(.opacity) } }
        .overlay(alignment: .top) { UpdateBanner().animation(.spring(response: 0.4, dampingFraction: 0.8), value: Updater.shared.newVersion) }
        .onAppear { updateShape(); Updater.shared.gate(); Updater.shared.check(); th.update(for: player.current) }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in updateShape(); Updater.shared.gate(); Updater.shared.check() }
        .onReceive(NotificationCenter.default.publisher(for: .init("shirClosePlayer"))) { _ in if !sidePanel { lowerPlayer() } }
        .onReceive(NotificationCenter.default.publisher(for: .init("shirOpenPlayer"))) { _ in raisePlayer() }
        .onReceive(NotificationCenter.default.publisher(for: .init("shirOpenSettings"))) { _ in withAnimation(.spring(response: 0.36, dampingFraction: 0.9)) { tab = .settings } }
        .onReceive(NotificationCenter.default.publisher(for: .init("shirLabTab"))) { n in if Lab.on, let i = n.object as? Int, let t = AppTab(rawValue: i) { tab = t } }
        // Split screen: the window can move sides without changing size, so check where it sits once a second
        // (only changes state when something actually changed, so it costs nothing otherwise).
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in updateShape(); AMRise.shared.fit() }
        .onChange(of: showPlayer) { _, open in if sidePanel { PanelMotion.shared.animate(to: open ? 1 : 0, speed: PanelMotion.shared.release()) } }
        .onChange(of: tab) { _, t in nav.tab = t.rawValue; PanelMotion.shared.tab = t.rawValue }
        .tint(th.accent)
        .onChange(of: now.id) { _, _ in th.update(for: player.current) }
        .background(HiddenWeb().frame(width: 1, height: 1).opacity(0.01))
        .preferredColorScheme(.dark)
        .sheet(isPresented: $jam.open) { JamSheet() }
        .onOpenURL { jam.opened($0) }
    }
    var fullPlayer: some View {
        Group {
            if th.style == .appleMusic { AMPlayer(away: lowerPlayer).modifier(AMRiseHost(close: lowerPlayer)).presentationBackground(.clear) }
            else { SpotifyPlayer().modifier(PullDownToClose()).presentationBackground(.clear) }
        }
        .modifier(ArtistPicking(player: true))
    }
    var classicPlayer: some View { PlayerView().modifier(ArtistPicking(player: true)) }
    @ViewBuilder var pages: some View {
        if #available(iOS 26.1, *), nativeTabs {
            AMTabs(tab: $tab, page: { t in AnyView(stack(t, native: true) { page(t) }) }, open: raisePlayer)
        } else {
            ZStack {
                stack(.home) { HomeView() }
                stack(.search) { SearchView() }
                stack(.library) { LibraryView() }
                stack(.settings) { SettingsView() }
                if am { stack(.new) { AMNew() } }
            }
        }
    }
    @ViewBuilder func page(_ t: AppTab) -> some View {
        switch t {
        case .home: HomeView()
        case .search: SearchView()
        case .library: LibraryView()
        case .settings: SettingsView()
        case .new: AMNew()
        }
    }
    @ViewBuilder func stack<V: View>(_ t: AppTab, native: Bool = false, @ViewBuilder _ v: () -> V) -> some View {
        let s = NavigationStack(path: Binding(get: { nav.paths[t.rawValue] ?? [] }, set: { nav.paths[t.rawValue] = $0 })) {
            v().background(NavProbe(tab: t.rawValue).frame(width: 1, height: 1)).navigationDestination(for: Route.self) { r in destination(r).modifier(AMCardPage(r)) }
        }.environment(\.amZoom, am ? cards : nil)
        if native { s }     // inside the system TabView, which makes its own room for the bar and shows one tab at a time
        else {
            // Pages scroll behind the bars (so the glass has something to bend) and can still scroll clear of them.
            s.safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: chromeH).allowsHitTesting(false) }
                .modifier(PanelRoom(on: sidePanel && tab == t, shift: shift))
                .opacity(tab == t ? 1 : 0).allowsHitTesting(tab == t)
        }
    }
}

/// Everything that floats over the pages: the small player, the tab bar, and the fade to black under them.
struct Chrome: View {
    @Binding var tab: AppTab
    let shape: RootView.Shape
    @Binding var height: CGFloat
    var native = false        // the system tab bar draws the bar and small player; only the other-device bar is ours
    let open: () -> Void
    @ObservedObject var now = NowID.shared
    @ObservedObject var th = Theme.shared
    @ObservedObject var rail = RailState.shared
    @LabState private var jamOn = false        // in a Jam; not the whole Jam, which would redraw all of this on each change
    var body: some View {
        Group { bars }.onReceive(Jam.shared.$code.map { $0 != nil }.removeDuplicates()) { on in withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { jamOn = on } }
    }
    @ViewBuilder var bars: some View {
        if native {
            if now.id == nil, jamOn { JamMini().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom).padding(.bottom, 70) }
        } else { custom }
    }
    @ViewBuilder var custom: some View {
        let spotify = th.style == .spotify, am = th.style == .appleMusic, along = spotify && shape.along, side = spotify && shape.rail && !shape.along, amSide = am && shape.rail
        ZStack(alignment: .bottom) {
            // A soft fade that reaches the very edge of the screen, black only right at the bottom.
            Color.clear
                .modifier(FullHeight(alignment: .bottom) {
                    // Normal iPhone (Spotify's bar), as Spotify does it: with nothing playing the page fades to black behind
                    // the tabs (still faintly visible at the top of them); with the small player showing, everything from
                    // the middle of the small player down is solid black. The Duo's pill keeps the light fade.
                    if side || along {
                        LinearGradient(stops: [.init(color: .black.opacity(0), location: 0), .init(color: .black.opacity(0.25), location: 0.4), .init(color: .black.opacity(0.8), location: 1)], startPoint: .top, endPoint: .bottom)
                            .frame(height: height + shape.bottom + 10)
                    } else {
                        if now.id == nil {
                            LinearGradient(stops: [.init(color: .black.opacity(0), location: 0), .init(color: .black.opacity(0.7), location: 0.45), .init(color: .black.opacity(0.95), location: 1)], startPoint: .top, endPoint: .bottom)
                                .frame(height: height + shape.bottom + 30)
                        } else {
                            VStack(spacing: 0) {
                                LinearGradient(colors: [.black.opacity(0), .black], startPoint: .top, endPoint: .bottom).frame(height: 10)
                                Color.black.frame(height: 52 + 32 + shape.bottom)
                            }
                        }
                    }
                })
                .ignoresSafeArea()
                .opacity(spotify && (!side || now.id != nil) ? 1 : 0)
                .modifier(MiniFade(on: shape.wide && !am))
                .allowsHitTesting(false)
            VStack(spacing: 8) {
                if now.id != nil || jamOn {         // whichever of your devices plays it
                    mini
                        // Beside the pill on the Duo's outer screen it moves aside when the pill grows, like Spotify;
                        // on a normal iPhone it lifts a little to make room for the glass.
                        .padding(shape.railLeft ? .leading : .trailing, side && !shape.wide ? (shape.system ? (rail.held ? 110 : 85) : rail.held ? 118 : 90) : amSide && !shape.wide ? 72 : 0)
                        .frame(maxWidth: along ? 410 : .infinity)       // as wide as the bar under it, like Spotify
                        .offset(y: spotify && !side && !along && rail.held ? -14 : 0)
                        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: rail.held)
                        .ignoresSafeArea(.container, edges: .trailing)
                        .modifier(MiniFade(on: shape.wide && !am))
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if am { if !amSide { AMTabBar(tab: $tab) } }     // the Duo's outer screen: a glass column at the side instead
                else if !spotify { NavBar(tab: $tab).ignoresSafeArea(.container, edges: .trailing).modifier(PanelRoom(on: shape.wide, shift: PanelMotion.shared.shift)) }     // beside the open player, not over its buttons
                else if along { Color.clear.frame(height: max(0, 96 - shape.bottom)).allowsHitTesting(false) }     // room for the system's bar (below)
                else if !side { SpotifyTabBar(tab: $tab) }      // normal iPhone: Spotify's own bar; the Duo keeps the glass pill
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, along ? 0 : spotify ? (side ? (shape.system ? 20 - shape.bottom : 6) : shape.bottom >= 30 ? -8 : 8) : am ? (shape.bottom >= 30 ? 0 : 8) : 0)
            .background(GeometryReader { g in Color.clear.onAppear { height = g.size.height }.onChange(of: g.size.height) { _, h in height = h } }.allowsHitTesting(false))
            .animation(.spring(response: 0.4, dampingFraction: 0.85), value: now.id == nil)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .overlay(alignment: shape.railLeft ? .bottomLeading : .bottomTrailing) {
            if amSide {
                AMTabBar(tab: $tab, upright: true).padding(shape.railLeft ? .leading : .trailing, 8).padding(.bottom, 8)
                    .ignoresSafeArea(.container, edges: shape.railLeft ? .leading : .trailing)
            } else if along || (side && shape.system), #available(iOS 26.1, *) {
                SystemRail(tab: $tab).tint(.white).ignoresSafeArea()       // not the app's green, which the lens gave the names
            } else if side {
                // A fixed-width slot, so the pill grows equally to both sides; sits a little in from the edge
                SpotifyRail(tab: $tab).frame(width: 90).padding(shape.railLeft ? .leading : .trailing, 4).padding(.bottom, 4)
                    .ignoresSafeArea(.container, edges: shape.railLeft ? .leading : .trailing)
            }
        }
    }
    @ViewBuilder var mini: some View {
        if now.id == nil { JamMini() } else if th.style == .appleMusic { AMMini(open: open) } else if th.style == .spotify { SpotifyMini(open: open) } else { MiniPlayer(open: open) }
    }
}

struct NavBar: View {
    @Binding var tab: AppTab
    @ObservedObject var th = Theme.shared
    var body: some View {
        HStack {
            ForEach(AppTab.allCases.filter { $0 != .new }, id: \.rawValue) { t in
                Button { tab = t } label: {
                    VStack(spacing: 4) {
                        Image(systemName: t.icon).font(.system(size: 20, weight: .semibold))
                            .frame(width: 64, height: 32)
                            .background(tab == t ? th.container : .clear, in: Capsule())
                        Text(t.title).font(.caption.weight(.medium))
                    }
                    .foregroundStyle(tab == t ? th.accent : .secondary)
                    .frame(maxWidth: .infinity)
                }.buttonStyle(Press())
            }
        }
        .padding(.top, 10).padding(.bottom, 4)
        .background(th.surface.opacity(0.98).ignoresSafeArea(edges: .bottom))
    }
}

struct HiddenWeb: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView { Backend.shared.holder }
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
                    .overlay(ClassicRing(duration: p.duration))
                VStack(alignment: .leading, spacing: 1) {
                    Text(t.title).font(.headline).lineLimit(1)
                    MiniLine(t: t, color: .secondary, font: .subheadline)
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
        }.buttonStyle(Press())
    }
}

// MARK: - Home (header, mood chips, speed dial, quick picks — like the original)

struct HomeView: View {
    @ObservedObject var k = Kosher.shared
    @ObservedObject var lib = Library.shared
    @ObservedObject var mixes = Mixes.shared
    @ObservedObject var th = Theme.shared
    var body: some View {
        if th.style == .appleMusic { AMHome() } else if th.style == .spotify { SpotifyHome() } else { classic }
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
                                }.buttonStyle(Press())
                            }
                        }.padding(.horizontal)
                    }
                    if k.pendingHome != nil {
                        Button { withAnimation { k.applyPending() } } label: { Label("New picks ready", systemImage: "sparkles").font(.headline) }
                            .buttonStyle(.borderedProminent).frame(maxWidth: .infinity)
                    }
                    if let h = k.home {
                        let plan = HomePlan(h, tiles: 12, picks: 12, hero: false, played: lib.recent.prefix(15).map { .song($0) })
                        if !plan.tiles.isEmpty { SpeedDial(items: plan.tiles) }
                        let mixes = Mixes.shared.shown
                        if !mixes.isEmpty { Shelf(title: mixesTitle()) { ForEach(mixes) { MixCard(m: $0) } } }
                        if !plan.picks.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Quick picks").font(.title2.weight(.semibold)).foregroundStyle(th.accent).padding(.horizontal)
                                ForEach(Array(plan.picks.enumerated()), id: \.offset) { i, t in TrackRow(t: t, list: plan.picks, i: i).id(t.id).padding(.horizontal) }
                            }
                        }
                        ClassicShelves(plan: plan)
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
            .modifier(PullUpRefresh { await k.refreshNow() })
            // Shuffle button, like the original's floating shuffle
            if let h = k.home, !h.quickPicks.isEmpty {
                Button { Player.shared.play(h.quickPicks.filter(k.okSong).map(Kosher.track).shuffled()) } label: {
                    Image(systemName: "shuffle").font(.system(size: 24, weight: .bold))
                        .frame(width: 64, height: 64)
                        .background(th.container, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .foregroundStyle(th.accent)
                        .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                }.buttonStyle(Press()).padding(.trailing, 18).padding(.bottom, 12)
            }
        }
        .background(th.surface)
        .navigationTitle("Home")
        .onAppear { if k.home == nil { k.loadHome() }; if let h = k.home { Backend.shared.prepare(h.quickPicks.filter(k.okSong).map(Kosher.track)) }; mixes.refreshIfNeeded() }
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
            SmoothGrid(minimum: 120, across: 12, down: 12) {
                Button { playRandom() } label: {
                    RoundedRectangle(cornerRadius: 22, style: .continuous).fill(th.container)
                        .aspectRatio(1, contentMode: .fit)
                        .overlay(Image(systemName: "dice.fill").font(.system(size: 44)).foregroundStyle(th.accent))
                }.buttonStyle(Press())
                ForEach(Array(items.prefix(11).enumerated()), id: \.offset) { i, item in tile(item, i) }
            }.padding(.horizontal)
        }
    }
    @ViewBuilder func tile(_ item: KosherFeedItem, _ i: Int) -> some View {
        let shape = TileShape.for(item.id, index: i + 1).shape()
        switch item {
        case let .artist(a):
            NavigationLink(value: Route.artist(a.id, a.title)) { tileBody(a.thumbnail ?? "", a.title, chevron: true, shape) }.buttonStyle(Press())
        case let .album(a):
            NavigationLink(value: Route.album(a.id)) { tileBody(a.thumbnail ?? "", a.title, chevron: false, shape) }.buttonStyle(Press())
        case let .song(s):
            let t = Kosher.track(s)
            Button { Player.shared.play(t) } label: { tileBody(t.art, t.title, chevron: false, shape) }.buttonStyle(Press())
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
            if !loaded && songs.isEmpty { HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear) }
            else if songs.isEmpty { Text("Nothing found right now.").foregroundStyle(.secondary).listRowBackground(Color.clear) }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).background(Theme.shared.surface)
        .safeAreaPadding(.bottom, 70)
        .navigationTitle(title)
        .task {
            guard !loaded else { return }
            await loadThemeSongs(title: title, query: query) { songs += $0 }
            loaded = true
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
                        }.buttonStyle(Press())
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


/// The player that rises beside the page on wide screens (Duo / split screen). PanelMotion moves it.
struct SidePlayerPanel: View {
    @Binding var show: Bool
    let width: CGFloat
    let height: CGFloat     // the whole window
    @ObservedObject var th = Theme.shared
    @LabState private var pullStart: CGPoint?
    @LabState private var pulling = false
    var body: some View {
        Group {
            if th.style == .appleMusic { AMPlayer(onClose: close) } else if th.style == .spotify { SpotifyPlayer(onClose: close) } else { PlayerView(onClose: close) }
        }
        .frame(width: width, height: max(100, height - 16))
        .clipShape(RoundedRectangle(cornerRadius: 40, style: .continuous))
        .padding(8)
        .allowsHitTesting(show)
        .modifier(PanelRise(height: height))
        // Pull down to close, but only when what's in the panel is scrolled to its top; otherwise the finger just scrolls.
        .simultaneousGesture(DragGesture(minimumDistance: 14, coordinateSpace: .global)
            .onChanged { v in
                if pullStart != v.startLocation { pullStart = v.startLocation; pulling = canPull(v) }   // decided once per touch
                guard pulling else { return }
                PanelMotion.shared.drag(to: 1 - max(0, v.translation.height - 14) / height)
            }
            .onEnded { v in
                pullStart = nil
                guard pulling else { return }
                pulling = false
                let speed = -v.velocity.height / height
                if v.translation.height > 140 || v.predictedEndTranslation.height > 320 {
                    PanelMotion.shared.released = speed; show = false
                } else { PanelMotion.shared.animate(to: 1, speed: speed) }
            })
    }
    /// True for a downward pull that starts in the upper part of the panel while the player, lyrics or queue under the
    /// finger is at its top. Their own scrolling is stopped for this touch, so only the panel moves.
    private func canPull(_ v: DragGesture.Value) -> Bool {
        guard show, v.translation.height > 0, v.translation.height > abs(v.translation.width), v.startLocation.y < height * 0.6,
              let w = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return false }
        var found: [UIScrollView] = []
        func look(_ view: UIView) {
            if let sv = view as? UIScrollView, !sv.isHidden {
                let f = sv.convert(sv.bounds, to: w)
                if f.contains(v.startLocation) && f.width <= width + 2 && sv.contentSize.height > sv.bounds.height + 1 { found.append(sv) }
            }
            view.subviews.forEach(look)
        }
        look(w)
        for sv in found {
            if sv.contentOffset.y > 1 - sv.adjustedContentInset.top { return false }
            if (sv as? UICollectionView)?.isEditing == true { return false }   // reordering the queue
        }
        for sv in found where sv.panGestureRecognizer.isEnabled { sv.panGestureRecognizer.isEnabled = false; sv.panGestureRecognizer.isEnabled = true }
        return true
    }
    func close() { show = false }
}

/// The classic player's seek bar and times.
struct ClassicSeek: View {
    @ObservedObject var clock = Player.shared.clock
    let duration: Double
    func fmt(_ s: Double) -> String { let s = Int(max(0, s)); return String(format: "%d:%02d", s / 60, s % 60) }
    var body: some View {
        SeekBar(value: clock.time, total: max(1, duration)) { Player.shared.seek($0) }
        HStack { Text(fmt(clock.time)); Spacer(); Text(fmt(duration)) }.font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
    }
}
/// The progress ring round the classic small player's artwork.
struct ClassicRing: View {
    @ObservedObject var clock = Player.shared.clock
    @ObservedObject var th = Theme.shared
    let duration: Double
    var body: some View {
        Circle().trim(from: 0, to: CGFloat(duration > 0 ? min(1, clock.time / duration) : 0))
            .stroke(th.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90))
            .animation(.linear(duration: 0.25), value: clock.time)
    }
}
