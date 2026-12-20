import SwiftUI
import ShirKosher

// "Bloom" layouts, used when Settings → Theme is "Bloom": Shir's own iOS-native look. Big bold page titles, rounded
// artwork, a floating glass small player over a glass tab bar, and a full-screen player over the song's own blurred cover.
//
// Phone sizes (points, portrait):
//   standard iPhones (17 / 17 Pro, mini, SE): 375–402 wide. Shelves show about two and a bit cards; player margins 24.
//   large iPhones (Plus, Pro Max, Air): 420–440 wide. Shelves show two and a half bigger cards, a bigger cover and
//     title, more room between the play buttons. On its side a large iPhone is a regular width, so the player puts the
//     cover on the left and the controls on the right.
//   iPhone Duo folded (5.4" outer screen, about 466 x 678): squarer than any iPhone, with a system column at the side.
//     The tab bar becomes a slim glass column on that side, shelves show three cards, the player sits side by side.
//   iPhone Duo open (7.6" inner screen, about 626 x 890): nearly square and roomy. Wider margins, three or more cards per
//     shelf, three library columns; turned on its side the player opens beside the page (see RootView).

let bloomRose = Color(red: 1.0, green: 0.42, blue: 0.49)       // #FF6B7D, the accent
let bloomInk = Color(red: 0.04, green: 0.035, blue: 0.04)      // page background
let bloomCard = Color(red: 0.13, green: 0.11, blue: 0.13)      // empty artwork, buttons
let bloomRadius: CGFloat = 10

/// How big things are for the width of the window.
struct BloomSize {
    let width: CGFloat
    var large: Bool { width >= 418 }
    /// Shelf card width: about 2.2 cards on a standard phone, 2.5 on a large one, 3 on the squarer Duo screen.
    func card(height: CGFloat) -> CGFloat {
        let edge: CGFloat = 16, gap: CGFloat = 12
        let count: CGFloat = height / max(1, width) < 1.6 ? 3.15 : large ? 2.45 : 2.2
        return max(120, min(200, (width - edge - gap * (count.rounded(.down))) / count))
    }
}

// MARK: Home

struct BloomHome: View {
    @ObservedObject var k = Kosher.shared
    @ObservedObject var lib = Library.shared
    @ObservedObject var mixes = Mixes.shared
    var body: some View {
        GeometryReader { g in
            let sz = BloomSize(width: g.size.width), card = sz.card(height: g.size.height)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 28) {
                    BloomTitle(text: "Listen Now")
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(KosherHomeFeed.themes.enumerated()), id: \.offset) { _, t in
                                NavigationLink(value: Route.theme(t.title, t.query)) {
                                    Text(t.title).font(.subheadline.weight(.semibold)).padding(.horizontal, 14).padding(.vertical, 8)
                                        .background(bloomCard, in: Capsule()).foregroundStyle(.white)
                                }.buttonStyle(Press())
                            }
                        }.pageEdge()
                    }.padding(.top, -16)
                    if k.pendingHome != nil {
                        Button { withAnimation { k.applyPending() } } label: { Label("New picks ready", systemImage: "sparkles").font(.subheadline.weight(.semibold)) }
                            .buttonStyle(.borderedProminent).tint(bloomRose).pageEdge()
                    }
                    if let h = k.home {
                        let plan = HomePlan(h, tiles: 8, picks: 15, hero: true, played: lib.jumpBackIn)
                        // Top picks: big cards, the song's cover with its name on a colour band.
                        let tops: [Track] = Array(([plan.heroSong].compactMap { $0 } + plan.picks).prefix(8))
                        if !tops.isEmpty {
                            BloomShelf(title: "Top Picks for You") {
                                ForEach(Array(tops.enumerated()), id: \.offset) { i, t in BloomPickCard(t: t, list: tops, i: i, width: min(320, card * 1.55)) }
                            }
                        }
                        let made = mixes.shown
                        if !made.isEmpty {
                            BloomShelf(title: mixesTitle()) {
                                ForEach(made) { m in
                                    NavigationLink(value: Route.mix(m.id)) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            MixCover(m: m, size: card).clipShape(RoundedRectangle(cornerRadius: 10)).padding(.bottom, 6)
                                            Text(m.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                                        }.frame(width: card, alignment: .leading)
                                    }.buttonStyle(Press())
                                }
                            }
                        }
                        if !lib.recent.isEmpty {
                            let plays = lib.jumpBackIn, list = plays.compactMap(\.track)
                            BloomShelf(title: "Recently Played") {
                                ForEach(plays) { x in
                                    switch x {
                                    case let .album(a): BloomAlbumCard(a: a, width: card)
                                    case let .song(t): BloomSongCard(t: t, list: list, i: list.firstIndex { $0.id == t.id } ?? 0, width: card)
                                    }
                                }
                            }
                        }
                        if let a = plan.hero {
                            BloomShelf(title: "New Release") { BloomAlbumCard(a: a, width: min(320, card * 1.55)) }
                        }
                        if !plan.latest.isEmpty { BloomShelf(title: "New Releases") { ForEach(plan.latest) { BloomAlbumCard(a: $0, width: card) } } }
                        if !plan.top.isEmpty { BloomShelf(title: "Top Songs") { ForEach(Array(plan.top.enumerated()), id: \.offset) { i, t in BloomSongCard(t: t, list: plan.top, i: i, width: card) } } }
                        if !plan.albums.isEmpty { BloomShelf(title: "Popular Albums") { ForEach(plan.albums) { BloomAlbumCard(a: $0, width: card) } } }
                        ForEach(plan.mixes, id: \.title) { m in
                            BloomShelf(title: m.title) { ForEach(Array(m.songs.enumerated()), id: \.offset) { i, t in BloomSongCard(t: t, list: m.songs, i: i, width: card) } }
                        }
                        ForEach(plan.sections, id: \.title) { s in
                            let songs = s.items.compactMap { if case let .song(x) = $0 { return Kosher.track(x) } else { return nil } }
                            BloomShelf(title: s.title) {
                                ForEach(s.items, id: \.id) { item in
                                    switch item {
                                    case let .artist(a): BloomArtistCard(a: ArtistItem(id: a.id, name: a.title, thumb: a.thumbnail ?? ""), width: card)
                                    case let .album(a): BloomAlbumCard(a: Kosher.album(a), width: card)
                                    case let .song(x): BloomSongCard(t: Kosher.track(x), list: songs, i: songs.firstIndex { $0.id == x.id } ?? 0, width: card)
                                    }
                                }
                            }
                        }
                    } else {
                        VStack(spacing: 12) { ProgressView(); Text("Building your kosher home page…").foregroundStyle(.secondary) }
                            .frame(maxWidth: .infinity).padding(.top, 60)
                    }
                }.padding(.bottom, 100).id("top")
            }
            .modifier(ToTop(tab: .home))
            .modifier(PullUpRefresh { await k.refreshNow() })
        }
        .background(bloomInk)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { if k.home == nil { k.loadHome() }; if k.pendingHome != nil { k.applyPending() }; if let h = k.home { Backend.shared.prepare(h.quickPicks.filter(k.okSong).map(Kosher.track)) }; mixes.refreshIfNeeded() }
    }
}

/// The big bold page title with your account at the right.
struct BloomTitle: View {
    let text: String
    var trailing: AnyView? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(text).font(.system(size: 34, weight: .bold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7)
            Spacer()
            if let trailing { trailing }
            SpProfileDot()
        }.pageEdge().padding(.top, 12)
    }
}

struct BloomShelf<Content: View>: View {
    let title: String; @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                Text(title).font(.title3.bold()).foregroundStyle(.white).lineLimit(1)
                Image(systemName: "chevron.right").font(.subheadline.weight(.bold)).foregroundStyle(.secondary)
            }.pageEdge()
            ScrollView(.horizontal, showsIndicators: false) { LazyHStack(alignment: .top, spacing: 12) { content }.pageEdge() }
        }
    }
}

struct BloomCover: View {
    let url: String; let size: CGFloat; var round = false
    var body: some View {
        Artwork(url: url, size: size, round: round)
            .clipShape(RoundedRectangle(cornerRadius: round ? size / 2 : bloomRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: round ? size / 2 : bloomRadius, style: .continuous).stroke(.white.opacity(0.08), lineWidth: 0.5))
    }
}

struct BloomPickCard: View {
    let t: Track; let list: [Track]; let i: Int; let width: CGFloat
    @LabState private var tint = bloomCard
    var body: some View {
        Button { Player.shared.play(list, at: i) } label: {
            VStack(spacing: 0) {
                Artwork(url: t.art, size: width).clipShape(Rectangle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.title).font(.headline).foregroundStyle(.white).lineLimit(1)
                    Text(t.artistLine).font(.subheadline).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(tint)
            }
            .frame(width: width)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(Press())
        .contextMenu { TrackMenu(t: t) }
        .task { if let c = await Theme.shared.deepColor(t.thumb) { withAnimation(.easeOut(duration: 0.3)) { tint = c } } }
    }
}

struct BloomSongCard: View {
    let t: Track; let list: [Track]; let i: Int; let width: CGFloat
    @ObservedObject var now = NowID.shared
    var body: some View {
        Button { Player.shared.play(list, at: i) } label: {
            VStack(alignment: .leading, spacing: 2) {
                BloomCover(url: t.thumb, size: width).padding(.bottom, 6)
                Text(t.title).font(.subheadline.weight(.medium)).foregroundStyle(now.playing(t.id) ? bloomRose : Color.white).lineLimit(1)
                Text(t.artistLine).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }.frame(width: width, alignment: .leading)
        }
        .buttonStyle(Press())
        .contextMenu { TrackMenu(t: t) }
    }
}

struct BloomAlbumCard: View {
    let a: AlbumItem; let width: CGFloat
    var body: some View {
        let _ = Hints.note(a)
        NavigationLink(value: Route.album(a.id)) {
            VStack(alignment: .leading, spacing: 2) {
                BloomCover(url: a.thumb, size: width).padding(.bottom, 6)
                Text(a.title).font(.subheadline.weight(.medium)).foregroundStyle(.white).lineLimit(1)
                Text(a.artists.map(\.name).joined(separator: ", ")).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }.frame(width: width, alignment: .leading)
        }.buttonStyle(Press())
    }
}

struct BloomArtistCard: View {
    let a: ArtistItem; let width: CGFloat
    var body: some View {
        let _ = Hints.note(a)
        NavigationLink(value: Route.artist(a.id, a.name)) {
            VStack(spacing: 8) {
                BloomCover(url: a.thumb, size: width, round: true)
                Text(a.name).font(.subheadline.weight(.medium)).foregroundStyle(.white).lineLimit(1)
            }.frame(width: width)
        }.buttonStyle(Press())
    }
}

// MARK: Library

struct BloomLibrary: View {
    @ObservedObject var lib = Library.shared
    enum Item: Identifiable { case playlist(Playlist), album(AlbumItem), artist(ArtistItem)
        var id: String { switch self { case let .playlist(p): "p-" + p.id; case let .album(a): "a-" + a.id; case let .artist(a): "r-" + a.id } }
    }
    var items: [Item] { lib.playlists.map { .playlist($0) } + lib.albums.map { .album($0) } + lib.partAlbums.map { .album($0.album) } + lib.followed.map { .artist($0) } }
    var body: some View {
        GeometryReader { g in
            // Two columns on a phone held upright, three on the squarer Duo screen, more on a wide window.
            let cols = max(2, Int((g.size.width - 32) / 175))
            let w = (g.size.width - 32 - CGFloat(cols - 1) * 14) / CGFloat(cols)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    BloomTitle(text: "Library", trailing: AnyView(
                        Button { let p = lib.newPlaylist("New Playlist \(lib.playlists.count + 1)"); Nav.shared.open(.playlist(p.id)) } label: {
                            Image(systemName: "plus").font(.title3.weight(.semibold)).foregroundStyle(bloomRose)
                        }.accessibilityLabel("New playlist")))
                    .padding(.bottom, 10)
                    VStack(spacing: 0) {
                        row("Liked Songs", "heart", "\(lib.liked.count)", .liked)
                        row("Downloaded", "arrow.down.circle", "\(lib.downloads.count)", .downloads)
                        row("Recently Played", "clock", "", .recent, last: true)
                    }.pageEdge()
                    if !items.isEmpty {
                        Text("Recently Added").font(.title3.bold()).foregroundStyle(.white).pageEdge().padding(.top, 26).padding(.bottom, 12)
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(w), spacing: 14, alignment: .top), count: cols), alignment: .leading, spacing: 20) {
                            ForEach(items) { cell($0, w) }
                        }.pageEdge()
                    }
                }.padding(.bottom, 110).id("top")
            }
            .modifier(ToTop(tab: .library))
        }
        .background(bloomInk)
        .toolbar(.hidden, for: .navigationBar)
    }
    func row(_ title: String, _ icon: String, _ count: String, _ r: Route, last: Bool = false) -> some View {
        NavigationLink(value: r) {
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    Image(systemName: icon).font(.system(size: 20)).foregroundStyle(bloomRose).frame(width: 28)
                    Text(title).font(.title3).foregroundStyle(.white)
                    Spacer()
                    if !count.isEmpty { Text(count).foregroundStyle(.secondary) }
                    Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
                }.padding(.vertical, 12)
                if !last { Divider().padding(.leading, 42) }
            }.contentShape(Rectangle())
        }.buttonStyle(Press())
    }
    @ViewBuilder func cell(_ i: Item, _ w: CGFloat) -> some View {
        switch i {
        case let .playlist(p):
            NavigationLink(value: Route.playlist(p.id)) {
                VStack(alignment: .leading, spacing: 2) {
                    Group {
                        if let a = p.tracks.first?.thumb { BloomCover(url: a, size: w) }
                        else { RoundedRectangle(cornerRadius: bloomRadius, style: .continuous).fill(bloomCard).frame(width: w, height: w)
                            .overlay(Image(systemName: "music.note.list").font(.system(size: w * 0.28)).foregroundStyle(.secondary)) }
                    }.padding(.bottom, 6)
                    Text(p.name).font(.subheadline.weight(.medium)).foregroundStyle(.white).lineLimit(1)
                    Text("Playlist · \(p.tracks.count) songs").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }.frame(width: w, alignment: .leading)
            }.buttonStyle(Press())
        case let .album(a):
            let part = lib.partAlbums.first { $0.album.id == a.id }
            NavigationLink(value: Route.album(a.id)) {
                VStack(alignment: .leading, spacing: 2) {
                    BloomCover(url: a.thumb, size: w).padding(.bottom, 6)
                    Text(a.title).font(.subheadline.weight(.medium)).foregroundStyle(.white).lineLimit(1)
                    HStack(spacing: 4) {
                        if lib.isDownloaded(album: a.id) || part != nil { Image(systemName: "arrow.down.circle.fill").font(.caption2) }
                        Text(part.map { "\($0.count) downloaded" } ?? a.artists.map(\.name).joined(separator: ", ")).lineLimit(1)
                    }.font(.subheadline).foregroundStyle(.secondary)
                }.frame(width: w, alignment: .leading)
            }.buttonStyle(Press()).simultaneousGesture(TapGesture().onEnded { Hints.note(a) })
        case let .artist(a):
            BloomArtistCard(a: a, width: w)
        }
    }
}

// MARK: Album

struct BloomAlbum: View {
    let id: String
    var song: Track? = nil
    @ObservedObject var k = Kosher.shared
    @ObservedObject var lib = Library.shared
    @ObservedObject var now = NowID.shared
    @LabState private var page: AlbumPage?
    @LabState private var pageId = ""
    @LabState private var failed = false
    @LabState private var tint = bloomInk
    @Environment(\.horizontalSizeClass) private var hsc
    var ready: AlbumPage? { page ?? (song.map { Backend.shared.knownAlbum($0) } ?? id).flatMap { Backend.shared.cachedAlbum($0) } }
    var known: AlbumPage? {
        if let t = song { return AlbumPage(title: t.album?.name ?? "", artists: t.artists, year: "", thumb: t.art, songs: []) }
        return Hints.albums[id].map { AlbumPage(title: $0.title, artists: $0.artists, year: $0.year ?? "", thumb: $0.thumb, songs: []) }
    }
    var body: some View {
        GeometryReader { g in
            ScrollView {
                if let p = ready { content(p, width: g.size.width) }
                else if let p = known { content(p, width: g.size.width, loading: true) }
                else if failed { retry.padding(.top, 80).frame(maxWidth: .infinity) }
                else { ProgressView().padding(.top, 120).frame(maxWidth: .infinity) }
            }
        }
        // The page takes a colour that goes with the cover, fading to the page background lower down.
        .background(LinearGradient(colors: [tint, bloomInk], startPoint: .top, endPoint: .center).ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .task { if let t = (ready ?? known)?.thumb { await colour(t) } }
        .task { await load() }
    }
    var retry: some View {
        VStack(spacing: 12) {
            Text("Couldn't load this album.").foregroundStyle(.secondary)
            Button("Try again") { Task { await load() } }.buttonStyle(.bordered).tint(bloomRose)
        }
    }
    func colour(_ thumb: String) async {
        if let c = await Theme.shared.deepColor(thumb) { withAnimation(.easeInOut(duration: 0.35)) { tint = c } }
    }
    func load() async {
        guard page == nil else { return }
        failed = false
        do {
            let (real, p) = try await Backend.shared.album(id, song: song)
            pageId = real
            let hadCover = known != nil
            withAnimation(.easeOut(duration: 0.2)) { page = p }
            Backend.shared.prepare(p.songs.filter(k.ok))
            if !hadCover { await colour(p.thumb) }
        } catch { if !Task.isCancelled { failed = true } }
    }
    @ViewBuilder func content(_ p: AlbumPage, width: CGFloat, loading: Bool = false) -> some View {
        let id = self.id.isEmpty ? pageId : self.id
        let item = AlbumItem(id: id, title: p.title, artists: p.artists, year: p.year, thumb: p.thumb)
        let songs = k.ok(item) ? p.songs.filter(k.ok) : []
        // Cover: about two thirds of a standard phone, a little bigger on a large one, capped on wide windows.
        let art = min(hsc == .regular ? 320 : 290, width * (BloomSize(width: width).large ? 0.68 : 0.64))
        VStack(spacing: 6) {
            BloomCover(url: p.thumb, size: art).shadow(color: .black.opacity(0.45), radius: 24, y: 14).padding(.top, 8).padding(.bottom, 12)
            if p.title.isEmpty { RoundedRectangle(cornerRadius: 5).fill(.white.opacity(0.13)).frame(width: 200, height: 24) }
            else { Text(p.title).font(.title2.bold()).foregroundStyle(.white).multilineTextAlignment(.center) }
            if let a = p.artists.first {
                Button { if !a.id.isEmpty { Nav.shared.open(.artist(a.id, a.name)) } } label: {
                    Text(p.artists.map(\.name).joined(separator: ", ")).font(.title3).foregroundStyle(bloomRose).multilineTextAlignment(.center)
                }.buttonStyle(Press())
            }
            Text(["Album", p.year].filter { !$0.isEmpty }.joined(separator: " · ")).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            HStack(spacing: 14) {
                bigButton("Play", "play.fill") { Player.shared.shuffle = false; Player.shared.play(songs) }
                bigButton("Shuffle", "shuffle") { Player.shared.shuffle = true; Player.shared.play(songs.shuffled()) }
            }.disabled(songs.isEmpty).padding(.top, 14)
            HStack(spacing: 26) {
                Button { lib.toggleDownload(album: item, songs: songs) } label: {
                    Image(systemName: lib.isDownloaded(album: id) ? "arrow.down.circle.fill" : "arrow.down.circle")
                }.accessibilityLabel("Download")
                Button { songs.forEach { if !lib.isLiked($0) { lib.toggleLike($0) } } } label: {
                    Image(systemName: !songs.isEmpty && songs.allSatisfy(lib.isLiked) ? "heart.fill" : "heart")
                }.accessibilityLabel("Like all")
                ShareLink(item: URL(string: "https://music.youtube.com/browse/\(id)")!) { Image(systemName: "square.and.arrow.up") }
            }.font(.system(size: 22)).foregroundStyle(bloomRose).buttonStyle(Press()).padding(.top, 8).disabled(songs.isEmpty)
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(songs.enumerated()), id: \.offset) { i, t in
                    VStack(spacing: 0) {
                        HStack(spacing: 14) {
                            Group {
                                if now.playing(t.id) { Image(systemName: "waveform").foregroundStyle(bloomRose).symbolEffect(.variableColor.iterative, isActive: Player.shared.isPlaying) }
                                else { Text("\(i + 1)").foregroundStyle(.secondary) }
                            }.font(.subheadline.monospacedDigit()).frame(width: 24)
                            Text(t.title).foregroundStyle(.white).lineLimit(1)
                            Spacer()
                            if lib.isDownloaded(t) { Image(systemName: "arrow.down.circle.fill").font(.caption).foregroundStyle(.secondary) }
                            Menu { TrackMenu(t: t) } label: { Image(systemName: "ellipsis").foregroundStyle(.secondary).padding(8) }
                        }.padding(.vertical, 8)
                        Divider().padding(.leading, 38)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { Player.shared.play(songs, at: i) }
                    .contextMenu { TrackMenu(t: t) }
                }
                if loading { if failed { retry.frame(maxWidth: .infinity).padding(.top, 20) } else { SkeletonRows() } }
                else if songs.isEmpty { Text("No kosher songs on this album.").foregroundStyle(.secondary).padding(.top, 10) }
                else { Text("\(songs.count) songs").font(.footnote).foregroundStyle(.secondary).padding(.top, 14) }
            }.padding(.top, 18)
        }
        .pageEdge().padding(.bottom, 120)
        .frame(maxWidth: 720).frame(maxWidth: .infinity)
    }
    func bigButton(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.headline).foregroundStyle(bloomRose)
                .frame(maxWidth: 170, minHeight: 48).background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }.buttonStyle(Press())
    }
}

// MARK: Tab bar + small player

/// A glass bar of tabs floating over the page; on the Duo's outer screen (`upright`) a slim glass column at the side.
struct BloomTabBar: View {
    @Binding var tab: AppTab
    var upright = false
    let items: [(AppTab, String, String)] = [(.home, "Listen Now", "play.circle"), (.search, "Search", "magnifyingglass"), (.library, "Library", "square.stack"), (.settings, "Settings", "gearshape")]
    var body: some View {
        let layout = upright ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            ForEach(items, id: \.0.rawValue) { t, name, icon in
                Button {
                    Haptics.tab()
                    if t == tab { Nav.shared.again(t.rawValue) } else { tab = t }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab == t && t != .search ? icon + ".fill" : icon).font(.system(size: 20, weight: .medium)).frame(height: 24)
                        if !upright { Text(name).font(.system(size: 10, weight: .medium)).lineLimit(1) }
                    }
                    .foregroundStyle(tab == t ? bloomRose : Color.white.opacity(0.85))
                    .frame(maxWidth: upright ? nil : .infinity)
                    .frame(width: upright ? 52 : nil, height: upright ? 52 : 50)
                    .background(tab == t ? Color.white.opacity(0.1) : Color.clear, in: Capsule())
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(name)
            }
        }
        .padding(upright ? 6 : 4)
        .modifier(Glass(shape: Capsule()))
        .padding(.horizontal, upright ? 0 : 16)
    }
}

struct BloomMini: View {
    @ObservedObject var p = Player.shared
    let open: () -> Void
    var body: some View {
        if let t = p.current {
            HStack(spacing: 12) {
                Artwork(url: t.art, size: 40).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(t.title).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                    Text(p.loading ? "Loading…" : (p.error ?? t.artistLine)).font(.caption).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                }
                Spacer(minLength: 4)
                Button { p.toggle() } label: {
                    Group {
                        if p.loading { ProgressView().tint(.white) }
                        else { Image(systemName: p.isPlaying ? "pause.fill" : "play.fill").contentTransition(.symbolEffect(.replace)) }
                    }.font(.system(size: 22)).foregroundStyle(.white).frame(width: 40, height: 40)
                }.buttonStyle(Press()).accessibilityLabel(p.isPlaying ? "Pause" : "Play")
                Button { p.next() } label: {
                    Image(systemName: "forward.fill").font(.system(size: 20)).foregroundStyle(.white).frame(width: 40, height: 40)
                }.buttonStyle(Press()).accessibilityLabel("Next")
            }
            .padding(.leading, 8).padding(.trailing, 6).padding(.vertical, 6)
            .modifier(Glass(shape: Capsule()))
            .frame(maxWidth: 520)
            .contentShape(Capsule())
            .onTapGesture(perform: open)
            .simultaneousGesture(DragGesture(minimumDistance: 12).onEnded { v in if v.translation.height < -24 && abs(v.translation.height) > abs(v.translation.width) { open() } })
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: Now playing

struct BloomPlayer: View {
    var onClose: (() -> Void)? = nil
    @ObservedObject var p = Player.shared
    @ObservedObject var lib = Library.shared
    @Environment(\.dismiss) private var dismiss
    @LabState private var showLyrics = false
    @LabState private var showQueue = false
    @LabState private var sheetFor: Track?
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let large = BloomSize(width: w).large
            let pad: CGFloat = g.safeAreaInsets.leading >= 40 ? 8 : large ? 30 : 24
            // Short and wide (the Duo's outer screen, or a phone on its side): cover on the left, controls on the right.
            let side = h < 560 && w > h * 1.15
            VStack(spacing: 0) {
                grabber
                if showLyrics {
                    LyricsView { withAnimation { showLyrics = false } }.padding(.horizontal, pad)
                    bottomRow.padding(.horizontal, pad)
                } else if showQueue {
                    queue.padding(.horizontal, pad)
                    bottomRow.padding(.horizontal, pad)
                } else if let t = p.current {
                    if side {
                        HStack(spacing: 28) {
                            cover(t, min(h - 60, w * 0.42), large: large)
                            VStack(spacing: 0) { Spacer(minLength: 0); controls(t, large: large); Spacer(minLength: 0) }
                        }.padding(.horizontal, pad)
                    } else {
                        Spacer(minLength: 0)
                        cover(t, max(120, min(w - pad * 2, h * (large ? 0.47 : 0.44), h - 380)), large: large)
                        Spacer(minLength: 0)
                        controls(t, large: large).padding(.horizontal, pad)
                    }
                }
            }
            .padding(.bottom, 8)
            .frame(maxWidth: side ? .infinity : 640).frame(maxWidth: .infinity)
        }
        .onAppear { PlayerDrag.shared.atTop = true }
        .onChange(of: showLyrics || showQueue, initial: true) { _, v in PlayerDrag.shared.inList = v }
        .background(BloomBackdrop(art: p.current?.art ?? ""))
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
    }
    var grabber: some View {
        ZStack {
            Capsule().fill(.white.opacity(0.4)).frame(width: 38, height: 5)
            HStack {
                if let onClose {
                    Button(action: onClose) { Image(systemName: "chevron.down").font(.system(size: 18, weight: .semibold)).frame(width: 44, height: 44) }
                        .buttonStyle(Press()).accessibilityLabel("Close")
                }
                Spacer()
            }
        }
        .frame(height: 44).padding(.top, 4)
        .contentShape(Rectangle())
        .onTapGesture { if let onClose { onClose() } else { dismiss() } }
    }
    /// The cover is full size while playing and sinks back a little when paused.
    @ViewBuilder func cover(_ t: Track, _ size: CGFloat, large: Bool) -> some View {
        let playing = p.isPlaying || p.loading
        if p.videoOn { VideoCover(t: t, width: size, maxHeight: size) }
        else {
            Artwork(url: t.art, size: size)
                .clipShape(RoundedRectangle(cornerRadius: large ? 16 : 14, style: .continuous))
                .shadow(color: .black.opacity(playing ? 0.45 : 0.2), radius: playing ? 30 : 12, y: playing ? 18 : 6)
                .scaleEffect(playing ? 1 : 0.8)
                .animation(.spring(response: 0.5, dampingFraction: 0.7), value: playing)
                .overlay(alignment: .bottom) { SwitchToVideo() }
                .frame(maxWidth: .infinity)
        }
    }
    @ViewBuilder func controls(_ t: Track, large: Bool) -> some View {
        VStack(spacing: large ? 22 : 18) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.title).font(large ? .title2.bold() : .title3.bold()).lineLimit(1)
                    Text(t.artistLine).font(large ? .title3 : .body).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                        .onTapGesture { Nav.shared.openArtist(of: t) }
                }
                Spacer()
                Button { lib.toggleLike(t) } label: {
                    Image(systemName: lib.isLiked(t) ? "heart.fill" : "heart").font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(lib.isLiked(t) ? bloomRose : Color.white)
                        .frame(width: 34, height: 34).background(.white.opacity(0.14), in: Circle())
                        .contentTransition(.symbolEffect(.replace))
                }.buttonStyle(Press()).accessibilityLabel(lib.isLiked(t) ? "Unlike" : "Like")
                Button { sheetFor = t } label: {
                    Image(systemName: "ellipsis").font(.system(size: 18, weight: .bold)).frame(width: 34, height: 34).background(.white.opacity(0.14), in: Circle())
                }.buttonStyle(Press()).accessibilityLabel("More")
                    .trackSheet($sheetFor, beside: onClose != nil ? .leading : nil, onLyrics: { withAnimation { showLyrics = true } }, onQueue: { withAnimation { showQueue = true } })
            }
            if let e = p.error { Text(e).font(.caption).foregroundStyle(bloomRose).frame(maxWidth: .infinity, alignment: .leading) }
            BloomSeek(duration: p.duration)
            HStack {
                Spacer()
                Button { p.previous() } label: { Image(systemName: "backward.fill").font(.system(size: large ? 36 : 32)) }.accessibilityLabel("Previous")
                Spacer()
                Button { p.toggle() } label: {
                    ZStack {
                        if p.loading { ProgressView().tint(.white).controlSize(.large) }
                        else { Image(systemName: p.isPlaying ? "pause.fill" : "play.fill").font(.system(size: large ? 50 : 44)).contentTransition(.symbolEffect(.replace)) }
                    }.frame(width: 70, height: 70)
                }.accessibilityLabel(p.isPlaying ? "Pause" : "Play")
                Spacer()
                Button { p.next() } label: { Image(systemName: "forward.fill").font(.system(size: large ? 36 : 32)) }.accessibilityLabel("Next")
                Spacer()
            }.buttonStyle(Press())
            HStack {
                Button { p.shuffle.toggle() } label: { toggleIcon("shuffle", on: p.shuffle) }.accessibilityLabel("Shuffle")
                Spacer()
                Button { p.cycleRepeat() } label: { toggleIcon(p.repeatOne ? "repeat.1" : "repeat", on: p.repeatOne || p.repeatAll) }.accessibilityLabel("Repeat")
                Spacer()
                Button { p.radio.toggle() } label: { toggleIcon("dot.radiowaves.left.and.right", on: p.radio) }.accessibilityLabel("Keep playing similar songs")
                Spacer()
                Button { lib.isDownloaded(t) ? lib.removeDownload(t) : lib.download(t) } label: { toggleIcon(lib.isDownloaded(t) ? "arrow.down.circle.fill" : "arrow.down.circle", on: lib.isDownloaded(t)) }.accessibilityLabel("Download")
            }.buttonStyle(Press())
            bottomRow
        }
    }
    func toggleIcon(_ name: String, on: Bool) -> some View {
        Image(systemName: name).font(.system(size: 17, weight: .semibold))
            .foregroundStyle(on ? bloomInk : Color.white.opacity(0.75))
            .frame(width: 36, height: 30).background(on ? Color.white.opacity(0.85) : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
    var bottomRow: some View {
        HStack {
            Button { withAnimation { showLyrics.toggle(); showQueue = false } } label: { toggleIcon("quote.bubble", on: showLyrics) }.accessibilityLabel("Lyrics")
            Spacer()
            HStack(spacing: 16) { AirPlayButton().frame(width: 30, height: 30); DevicesButton() }
            Spacer()
            Button { withAnimation { showQueue.toggle(); showLyrics = false } } label: { toggleIcon("list.bullet", on: showQueue) }.accessibilityLabel("Up next")
        }.buttonStyle(Press()).padding(.top, 4)
    }
    var queue: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let t = p.current {
                HStack(spacing: 12) {
                    Artwork(url: t.art, size: 56).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.title).font(.headline).lineLimit(1)
                        Text(t.artistLine).font(.subheadline).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                    }
                    Spacer()
                }.padding(.bottom, 6)
            }
            HStack {
                Text("Up Next").font(.headline)
                Spacer()
                if p.queue.count > 1 { Button("Clear") { withAnimation { p.clearQueue() } }.font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.7)) }
            }
            List {
                ForEach(Array(p.queue.enumerated()), id: \.offset) { i, t in
                    HStack(spacing: 12) {
                        Artwork(url: t.thumb, size: 44).clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.title).font(.subheadline.weight(.medium)).foregroundStyle(i == p.index ? bloomRose : Color.white).lineLimit(1)
                            Text(t.artistLine).font(.caption).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { p.jump(to: i) }
                    .deleteDisabled(i == p.index)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }
                .onDelete { idx in idx.sorted(by: >).forEach(p.removeFromQueue) }
                .onMove { from, to in p.moveInQueue(from: from, to: to) }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }
}

/// The song's own cover, blown up and blurred behind the player, darkened so the white controls read.
struct BloomBackdrop: View {
    let art: String
    var body: some View {
        ZStack {
            bloomInk
            if !art.isEmpty {
                RemoteImage(url: artURL(art, 226)) { $0.resizable().scaledToFill() } placeholder: { Color.clear }
                    .scaleEffect(1.6).blur(radius: 70).opacity(0.9)
                    .id(art).transition(.opacity)
            }
            LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
        }
        .animation(.easeInOut(duration: 0.6), value: art)
        .ignoresSafeArea()
        .clipped()
    }
}

/// A thin seek bar that grows thicker while you drag it, times below.
struct BloomSeek: View {
    @ObservedObject var clock = Player.shared.clock
    let duration: Double
    @LabState private var drag: Double?
    func fmt(_ s: Double) -> String { let s = Int(max(0, s)); return String(format: "%d:%02d", s / 60, s % 60) }
    var body: some View {
        let total = max(1, duration), cur = drag ?? clock.time
        VStack(spacing: 6) {
            GeometryReader { g in
                let x = g.size.width * CGFloat(min(1, max(0, cur / total)))
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25))
                    Capsule().fill(.white.opacity(drag == nil ? 0.75 : 1)).frame(width: x)
                }
                .frame(height: drag == nil ? 7 : 12)
                .animation(drag == nil ? .linear(duration: 0.25) : nil, value: cur)
                .animation(.spring(response: 0.25, dampingFraction: 0.8), value: drag == nil)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in drag = Double(max(0, min(1, v.location.x / max(1, g.size.width)))) * total }
                    .onEnded { _ in if let d = drag { Player.shared.seek(d) }; drag = nil })
            }.frame(height: 20)
            HStack { Text(fmt(cur)); Spacer(); Text("-" + fmt(max(0, duration - cur))) }
                .font(.caption.monospacedDigit().weight(.medium)).foregroundStyle(Color.white.opacity(drag == nil ? 0.55 : 0.9))
        }
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(fmt(cur)) of \(fmt(duration))")
    }
}
