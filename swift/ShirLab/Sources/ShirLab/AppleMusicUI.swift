import SwiftUI
import MediaPlayer
import AVFoundation
import ShirKosher

// "Apple Music" layouts, used when Settings → Theme is "Apple Music": modelled on the Music app in iOS 27.
//
// Screens modelled: Home, New, Library, Search, the small player (tab bar accessory), the full-screen Now Playing
// over the song's blurred cover, synced lyrics, and Up Next. Apple Music's Radio tab is left out (Shir has no
// kosher radio stations to show honestly); Shir keeps its Settings tab in its place.
//
// On iOS 26.1 and later the tabs are the system's own TabView: Liquid Glass bar, Search as its own round tab, the
// small player as the bar's bottom accessory that shrinks into the bar on scroll. On the iPhone Duo (built with the
// iOS 27.1 SDK) the system moves that bar into the vertical strip beside the status rail by itself, so nothing here
// draws a rail of its own. Older iOS falls back to Shir's own floating glass bar.
//
// Phone sizes (points, portrait):
//   standard iPhones: 375–402 wide. Shelves show about 2.2 cards; player margins 24.
//   large iPhones (Plus, Pro Max, Air): 420–440 wide. 2.5 cards, a bigger cover and title.
//   iPhone Duo folded (5.4" outer screen): squarer than any iPhone. Shelves show three cards; the player sits side
//     by side when it's wider than tall.
//   iPhone Duo open (7.6" inner screen, 1.41:1): three or more cards per shelf, three or more library columns, and
//     Now Playing in two columns (cover and controls | lyrics or Up Next). Wider than tall, the two columns are an
//     ArrangementView so they move round the fold when the phone is half open.
// Which tab you're on, the player, and whether lyrics or Up Next is open live outside the views (RootView, Player,
// AMPane), so folding or unfolding the phone keeps all of it.

let amAccent = Color(red: 0.98, green: 0.18, blue: 0.28)     // #FA2D48, Apple Music's red
let amTabBlue = Color(red: 0.04, green: 0.52, blue: 1.0)     // the selected tab (blue since iOS 27.2)
let amInk = Color.black                                      // page background
let amCard = Color(red: 0.11, green: 0.11, blue: 0.12)       // #1C1C1E, empty artwork, buttons
let amRadius: CGFloat = 8
/// The system tab bar and its small-player accessory need iOS 26.1.
var amNative: Bool { if #available(iOS 26.1, *) { return true } else { return false } }
/// Room under a page's last shelf: the system bar makes its own room, Shir's floating bar needs it left clear.
var amBottom: CGFloat { amNative ? 24 : 110 }

/// How big things are for the width of the window.
struct AMSize {
    let width: CGFloat
    var large: Bool { width >= 418 }
    /// Square shelf cards, sized like the Music app's: about 160 pt on a standard phone (two and a half showing),
    /// never over 195 pt, so the Duo's open screen shows about five, as Apple's does.
    func card(height: CGFloat) -> CGFloat { min(195, max(140, width * 0.4)) }
    /// Top Picks' tall cards (3:4): about 250 pt on a phone, at most 268 pt (three and a half on the Duo open).
    var tall: CGFloat { min(268, max(220, width * 0.62)) }
}

// MARK: Home

struct AMHome: View {
    @ObservedObject var k = Kosher.shared
    @ObservedObject var lib = Library.shared
    @ObservedObject var mixes = Mixes.shared
    @ObservedObject var guides = GuideStore.shared
    @ObservedObject var made = Made.shared
    var body: some View {
        GeometryReader { g in
            let sz = AMSize(width: g.size.width), card = sz.card(height: g.size.height)
            let tall = sz.tall
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 28) {
                    AMTitle(text: "Home")
                    if k.pendingHome != nil {
                        Button { withAnimation { k.applyPending() } } label: { Label("New picks ready", systemImage: "sparkles").font(.subheadline.weight(.semibold)) }
                            .buttonStyle(.borderedProminent).tint(amAccent).pageEdge()
                    }
                    if let h = k.home {
                        let plan = HomePlan(h, tiles: 8, picks: 15, hero: true, played: lib.jumpBackIn)
                        let made = mixes.shown
                        let stations = Self.stations(plan.picks, h)
                        // Top Picks: your mixes with their moving artwork, then "<artist> & Similar Artists" stations.
                        if !made.isEmpty || !stations.isEmpty {
                            AMShelf(title: "Top Picks for You", all: made.isEmpty ? nil : made.map { .mix($0) }) {
                                ForEach(Self.picks(made: made, stations: stations, guide: Self.guide(h, lib.followed))) { p in
                                    switch p {
                                    case let .mix(m): AMMixPickCard(m: m, width: tall)
                                    case let .station(s): AMStationCard(artist: s.artist, photo: s.photo, songs: s.songs, width: tall)
                                    case let .mood(t): AMMoodCard(title: t.title, query: t.query, width: tall)
                                    case let .guide(a): AMGuideCard(a: a, width: tall)
                                    }
                                }
                            }
                        }
                        if !lib.recent.isEmpty {
                            let plays = lib.jumpBackIn, list = plays.compactMap(\.track)
                            let entries: [AMEntry] = plays.map { x in switch x { case let .album(a): .album(a); case let .song(t): .song(t, list); case let .list(l): .list(l) } }
                            AMShelf(title: "Recently Played", all: entries) { ForEach(entries) { AMTile(e: $0, width: card) } }
                        }
                        if let d = self.made.shelves.first { decade(d, card) }
                        if !plan.latest.isEmpty {
                            let e = plan.latest.map { AMEntry.album($0) }
                            AMShelf(title: "New Releases", all: e) { ForEach(e) { AMTile(e: $0, width: card) } }
                        }
                        if !plan.top.isEmpty {
                            let e = plan.top.map { AMEntry.song($0, plan.top) }
                            AMShelf(title: "Top Songs", all: e) { ForEach(e) { AMTile(e: $0, width: card) } }
                        }
                        if !plan.albums.isEmpty {
                            let e = plan.albums.map { AMEntry.album($0) }
                            AMShelf(title: "Popular Albums", all: e) { ForEach(e) { AMTile(e: $0, width: card) } }
                        }
                        ForEach(self.made.shelves.dropFirst()) { decade($0, card) }
                        ForEach(plan.mixes, id: \.title) { m in
                            let e = m.songs.map { AMEntry.song($0, m.songs) }
                            AMShelf(title: m.title, all: e) { ForEach(e) { AMTile(e: $0, width: card) } }
                        }
                        ForEach(plan.sections, id: \.title) { s in
                            let songs = s.items.compactMap { if case let .song(x) = $0 { return Kosher.track(x) } else { return nil } }
                            let e: [AMEntry] = s.items.map { item in
                                switch item {
                                case let .artist(a): .artist(ArtistItem(id: a.id, name: a.title, thumb: a.thumbnail ?? ""))
                                case let .album(a): .album(Kosher.album(a))
                                case let .song(x): .song(Kosher.track(x), songs)
                                }
                            }
                            AMShelf(title: s.title, all: e) { ForEach(e) { AMTile(e: $0, width: card) } }
                        }
                    } else {
                        VStack(spacing: 12) { ProgressView(); Text("Building your kosher home page…").foregroundStyle(.secondary) }
                            .frame(maxWidth: .infinity).padding(.top, 60)
                    }
                }.padding(.bottom, amBottom).id("top")
            }
            .modifier(ToTop(tab: .home))
            .modifier(PullUpRefresh { await k.refreshNow() })
        }
        .background(amInk)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { GuideStore.shared.load(); if k.home == nil { k.loadHome() }; if k.pendingHome != nil { k.applyPending() }; if let h = k.home { Backend.shared.prepare(h.quickPicks.filter(k.okSong).map(Kosher.track)) }; mixes.refreshIfNeeded() }
    }
    enum Pick: Identifiable {
        case mix(PersonalMix), station((artist: String, photo: String?, songs: [Track])), mood((title: String, query: String)), guide(ArtistItem)
        var id: String { switch self { case let .mix(m): "m" + m.id; case let .station(s): "s" + s.artist; case let .mood(t): "o" + t.title; case let .guide(a): "g" + a.id } }
    }
    static var today: Int { Calendar.current.ordinality(of: .day, in: .era, for: Date()) ?? 0 }
    /// Top Picks in a different order each day (your first mix always leads), so Home doesn't look the same daily.
    static func picks(made: [PersonalMix], stations: [(artist: String, photo: String?, songs: [Track])], guide: ArtistItem?) -> [Pick] {
        var rest: [Pick] = made.dropFirst().map { .mix($0) } + stations.map { .station($0) } + moods().map { .mood($0) }
        if let guide { rest.append(.guide(guide)) }
        var rng = DaySeed(seed: UInt64(today))
        rest.shuffle(using: &rng)
        return (made.first.map { [Pick.mix($0)] } ?? []) + rest
    }
    /// One kosher artist for "A Guide to …", a different one each day: from the artists you follow and the home page's.
    static func guide(_ h: KosherHomeFeed.Content, _ followed: [ArtistItem]) -> ArtistItem? {
        let home = h.speedDial.compactMap { if case let .artist(a) = $0 { return ArtistItem(id: a.id, name: a.title, thumb: a.thumbnail ?? "") } else { return nil } }
        var seen = Set<String>()
        let all = (followed + home).filter { !$0.id.isEmpty && !$0.thumb.isEmpty && Kosher.shared.ok($0) && GuideStore.shared.guide(for: $0.name) != nil && seen.insert($0.id).inserted }
        return all.isEmpty ? nil : all[today % all.count]
    }
    /// Two of Shir's kosher categories as "Mood for You" cards, a different pair each day.
    static func moods() -> [(title: String, query: String)] {
        let all = KosherHomeFeed.themes, day = Calendar.current.ordinality(of: .day, in: .era, for: Date()) ?? 0
        guard all.count >= 2 else { return all }
        return [all[day % all.count], all[(day + 3) % all.count]]
    }
    /// Up to four artists from the picks, each with their songs and photo, for the station cards.
    @ViewBuilder func decade(_ s: MadeShelf, _ card: CGFloat) -> some View {
        let e = made.entries(s)
        if e.count >= 3 { AMShelf(title: s.title, all: e) { ForEach(e) { AMTile(e: $0, width: card) } } }
    }
    static func stations(_ picks: [Track], _ h: KosherHomeFeed.Content) -> [(artist: String, photo: String?, songs: [Track])] {
        var order: [String] = [], by: [String: [Track]] = [:]
        for t in picks { guard let a = t.artists.first?.name else { continue }; if by[a] == nil { order.append(a) }; by[a, default: []].append(t) }
        let photos: [String: String] = Dictionary(h.speedDial.compactMap { if case let .artist(a) = $0, let p = a.thumbnail { return (KosherWhitelist.normalize(a.title), p) } else { return nil } }, uniquingKeysWith: { a, _ in a })
        return order.prefix(4).map { ($0, photos[KosherWhitelist.normalize($0)], by[$0] ?? []) }
    }
}

/// The big bold page title with your account at the right.
struct AMTitle: View {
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

/// A row of cards with its heading. Only a shelf that has more to show gets the chevron, and then the heading opens
/// all of it (like the Music app).
struct AMShelf<Content: View>: View {
    let title: String
    var all: [AMEntry]? = nil
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Group {
                if let all {
                    Button { AMSeeAll.open(title, all) } label: {
                        HStack(spacing: 4) {
                            Text(title).font(.title3.bold()).foregroundStyle(.white).lineLimit(1)
                            Image(systemName: "chevron.right").font(.subheadline.weight(.bold)).foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(Press()).accessibilityHint("Shows all")
                } else {
                    Text(title).font(.title3.bold()).foregroundStyle(.white).lineLimit(1)
                }
            }.pageEdge()
            ScrollView(.horizontal, showsIndicators: false) { LazyHStack(alignment: .top, spacing: 12) { content }.pageEdge() }
        }
    }
}

struct AMCover: View {
    let url: String; let size: CGFloat; var round = false
    var body: some View {
        Artwork(url: url, size: size, round: round)
            .clipShape(RoundedRectangle(cornerRadius: round ? size / 2 : amRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: round ? size / 2 : amRadius, style: .continuous).stroke(.white.opacity(0.08), lineWidth: 0.5))
    }
}

struct AMPickCard: View {
    let t: Track; let list: [Track]; let i: Int; let width: CGFloat
    @LabState private var tint = amCard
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

struct AMSongCard: View {
    let t: Track; let list: [Track]; let i: Int; let width: CGFloat
    @ObservedObject var now = NowID.shared
    var body: some View {
        Button { Player.shared.play(list, at: i) } label: {
            VStack(alignment: .leading, spacing: 2) {
                AMCover(url: t.art, size: width).padding(.bottom, 6)
                Text(t.title).font(.subheadline.weight(.medium)).foregroundStyle(now.playing(t.id) ? amAccent : Color.white).lineLimit(1)
                Text(t.artistLine).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }.frame(width: width, alignment: .leading)
        }
        .buttonStyle(Press())
        .contextMenu { TrackMenu(t: t) }
    }
}

struct AMAlbumCard: View {
    let a: AlbumItem; let width: CGFloat
    var body: some View {
        let _ = Hints.note(a)
        AMCardLink(route: .album(a.id)) { me in
            VStack(alignment: .leading, spacing: 2) {
                AMCover(url: a.thumb, size: width).modifier(AMCardEdge(id: me)).padding(.bottom, 6)
                Text(a.title).font(.subheadline.weight(.medium)).foregroundStyle(.white).lineLimit(1)
                Text(a.artists.map(\.name).joined(separator: ", ")).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }.frame(width: width, alignment: .leading)
        }
    }
}

struct AMArtistCard: View {
    let a: ArtistItem; let width: CGFloat
    var body: some View {
        let _ = Hints.note(a)
        NavigationLink(value: Route.artist(a.id, a.name)) {
            VStack(spacing: 8) {
                AMCover(url: a.thumb, size: width, round: true)
                Text(a.name).font(.subheadline.weight(.medium)).foregroundStyle(.white).lineLimit(1)
            }.frame(width: width)
        }.buttonStyle(Press())
    }
}

// MARK: Library

struct AMLibrary: View {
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
                    AMTitle(text: "Library", trailing: AnyView(HStack(spacing: 20) {
                        LibraryEditButton().font(.body.weight(.medium)).foregroundStyle(amAccent)
                        Button { let p = lib.newPlaylist("New Playlist \(lib.playlists.count + 1)"); Nav.shared.open(.playlist(p.id)) } label: {
                            Image(systemName: "plus").font(.title3.weight(.semibold)).foregroundStyle(amAccent)
                        }.accessibilityLabel("New playlist") }))
                    .padding(.bottom, 10)
                    VStack(spacing: 0) {
                        row("Favourite Songs", "star", "\(lib.liked.count)", .liked)
                        row("Downloaded", "arrow.down.circle", "\(lib.downloads.count)", .downloads)
                        row("Recently Played", "clock", "", .recent, last: true)
                    }.pageEdge()
                    SpotifyImportRow().padding(.top, 14).pageEdge()
                    if !items.isEmpty {
                        Text("Recently Added").font(.title3.bold()).foregroundStyle(.white).pageEdge().padding(.top, 26).padding(.bottom, 12)
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(w), spacing: 14, alignment: .top), count: cols), alignment: .leading, spacing: 20) {
                            ForEach(items) { cell($0, w) }
                        }.pageEdge()
                    }
                }.padding(.bottom, amBottom).id("top")
            }
            .modifier(ToTop(tab: .library))
        }
        .background(amInk)
        .toolbar(.hidden, for: .navigationBar)
    }
    func row(_ title: String, _ icon: String, _ count: String, _ r: Route, last: Bool = false) -> some View {
        NavigationLink(value: r) {
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    Image(systemName: icon).font(.system(size: 20)).foregroundStyle(.white).frame(width: 28)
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
                        if let a = p.tracks.first?.thumb { AMCover(url: a, size: w) }
                        else { RoundedRectangle(cornerRadius: amRadius, style: .continuous).fill(amCard).frame(width: w, height: w)
                            .overlay(Image(systemName: "music.note.list").font(.system(size: w * 0.28)).foregroundStyle(.secondary)) }
                    }.padding(.bottom, 6)
                    Text(p.name).font(.subheadline.weight(.medium)).foregroundStyle(.white).lineLimit(1)
                    Text("Playlist · \(p.tracks.count) songs").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }.frame(width: w, alignment: .leading)
            }.buttonStyle(Press()).holdPlaylist(p)
        case let .album(a):
            let part = lib.partAlbums.first { $0.album.id == a.id }
            NavigationLink(value: Route.album(a.id)) {
                VStack(alignment: .leading, spacing: 2) {
                    AMCover(url: a.thumb, size: w).padding(.bottom, 6)
                    Text(a.title).font(.subheadline.weight(.medium)).foregroundStyle(.white).lineLimit(1)
                    HStack(spacing: 4) {
                        if lib.isDownloaded(album: a.id) || part != nil { Image(systemName: "arrow.down.circle.fill").font(.caption2) }
                        Text(part.map { "\($0.count) downloaded" } ?? a.artists.map(\.name).joined(separator: ", ")).lineLimit(1)
                    }.font(.subheadline).foregroundStyle(.secondary)
                }.frame(width: w, alignment: .leading)
            }.buttonStyle(Press()).simultaneousGesture(TapGesture().onEnded { Hints.note(a) })
        case let .artist(a):
            AMArtistCard(a: a, width: w)
        }
    }
}

// MARK: Album

struct AMAlbum: View {
    let id: String
    var song: Track? = nil
    @ObservedObject var k = Kosher.shared
    @ObservedObject var lib = Library.shared
    @ObservedObject var dates = ReleaseDates.shared
    @LabState private var page: AlbumPage?
    @LabState private var pageId = ""
    @LabState private var failed = false
    @LabState private var tint = Color(white: 0.2)
    var ready: AlbumPage? { page ?? (song.map { Backend.shared.knownAlbum($0) } ?? id).flatMap { Backend.shared.cachedAlbum($0) } }
    var known: AlbumPage? {
        if let t = song { return AlbumPage(title: t.album?.name ?? "", artists: t.artists, year: "", thumb: t.art, songs: []) }
        return Hints.albums[id].map { AlbumPage(title: $0.title, artists: $0.artists, year: $0.year ?? "", thumb: $0.thumb, songs: [], kind: $0.kind) }
    }
    var body: some View {
        Group {
            if let p = ready ?? known { content(p, loading: ready == nil) }
            else if failed { retry.frame(maxWidth: .infinity, maxHeight: .infinity).background(amInk) }
            else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).background(amInk) }
        }
        .modifier(AMTint(thumb: (ready ?? known)?.thumb, tint: $tint))
        .task { await load() }
    }
    var retry: some View {
        VStack(spacing: 12) {
            Text("Couldn't load this album.").foregroundStyle(.secondary)
            Button("Try Again") { Task { await load() } }.buttonStyle(.bordered).tint(amAccent)
        }
    }
    func load() async {
        guard page == nil else { return }
        failed = false
        do {
            let (real, p) = try await Backend.shared.album(id, song: song)
            pageId = real
            withAnimation(.easeOut(duration: 0.2)) { page = p }
            Backend.shared.prepare(p.songs.filter(k.ok))
            await dates.find(real, p)
        } catch { if !Task.isCancelled { failed = true } }
    }
    @ViewBuilder func content(_ p: AlbumPage, loading: Bool) -> some View {
        let id = self.id.isEmpty ? pageId : self.id
        let item = AlbumItem(id: id, title: p.title, artists: p.artists, year: p.year, thumb: p.thumb, kind: p.kind)
        let songs = k.ok(item) ? p.songs.filter(k.ok) : []
        let saved = lib.isDownloaded(album: id)
        AMListShell(title: p.title.isEmpty ? " " : p.title,
                    subtitle: p.artists.map(\.name).joined(separator: ", "),
                    subtitleTap: { Nav.shared.openArtists(p.artists) },
                    meta: [p.label, p.year].filter { !$0.isEmpty }.joined(separator: " · "),
                    header: .inset, tint: tint, songs: songs, emptyText: p.songs.isEmpty ? "YouTube has no songs listed for this album." : "This album isn't available with the kosher filter.", numbered: true, loading: loading && !failed,
                    released: dates.exact(id) ? dates.text(id, p) : nil,
                    share: id.isEmpty ? nil : albumLink(id).absoluteString,
                    menu: AnyView(Group {
                        Button { songs.forEach { if !lib.isLiked($0) { lib.toggleLike($0) } } } label: { Label("Favourite All Songs", systemImage: "star") }
                    }),
                    right: AnyView(Button { lib.toggleDownload(album: item, songs: songs) } label: {
                        Image(systemName: saved ? "checkmark" : "arrow.down").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 48, height: 48).background(.white.opacity(0.13), in: Circle())
                    }.buttonStyle(Press()).accessibilityLabel(saved ? "Remove download" : "Download album"))) { s in
            Artwork(url: p.thumb, size: s)
        }
        .overlay { if loading && failed { retry } }
    }
}

// MARK: Tab bar + small player

/// A glass bar of tabs floating over the page; on the Duo's outer screen (`upright`) a slim glass column at the side.
struct AMTabBar: View {
    @Binding var tab: AppTab
    var upright = false
    let items: [(AppTab, String, String)] = [(.home, "Home", "house"), (.new, "New", "square.grid.2x2"), (.library, "Library", "square.stack"), (.settings, "Settings", "gearshape"), (.search, "Search", "magnifyingglass")]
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
                    .foregroundStyle(tab == t ? amTabBlue : Color.white.opacity(0.85))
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

struct AMMini: View {
    @ObservedObject var p = Player.shared
    let open: () -> Void
    var body: some View {
        if let t = p.current {
            HStack(spacing: 12) {
                Artwork(url: t.art, size: 40).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous)).background(AMSpot(kind: .art))
                VStack(alignment: .leading, spacing: 1) {
                    AMGlide(text: t.title).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    MiniLine(t: t, color: .white.opacity(0.65))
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
            .modifier(AMMiniHide())
            .background(AMSpot(kind: .bar))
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

/// Whether lyrics or Up Next is open. Kept outside the player so it stays put when the Duo folds or unfolds
/// (the player view is rebuilt for the new screen, this isn't).
@MainActor final class AMPane: ObservableObject {
    static let shared = AMPane()
    enum Pane { case none, lyrics, queue }
    @Published var pane: Pane = .none
    /// On a screen roomy enough for two columns (the Duo open) lyrics show beside the controls by default; this is
    /// the lyrics button having closed them, so the cover and controls get the whole screen.
    @Published var columnsClosed = false
    static let move = Animation.spring(response: 0.5, dampingFraction: 0.86)
    func toggle(_ x: Pane) { withAnimation(Self.move) { pane = pane == x ? .none : x; if pane != .none { columnsClosed = false } } }
    /// The lyrics button (and the lyrics' own close) while lyrics fill the right-hand column.
    func toggleColumnLyrics() {
        withAnimation(Self.move) {
            switch pane { case .queue: pane = .lyrics; columnsClosed = false; case .lyrics: pane = .none; columnsClosed = true; case .none: columnsClosed.toggle() }
        }
    }
}

struct AMPlayer: View {
    var onClose: (() -> Void)? = nil
    var away: (() -> Void)? = nil       // closes it when it's the one that grew out of the small player
    @ObservedObject var p = Player.shared
    @ObservedObject var lib = Library.shared
    @ObservedObject var pane = AMPane.shared
    @Environment(\.dismiss) private var dismiss
    @LabState private var sheetFor: Track?
    @LabState private var creditsFor: Track?
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height, inset = g.safeAreaInsets.trailing
            let large = AMSize(width: w).large
            // The Duo's status column at the side of the screen; the Sing button goes under it, as in the Music app.
            let rail = inset >= 40 && g.safeAreaInsets.leading < 40
            let roomy = w >= 600 && h >= 500          // the Duo open, either way up
            let side = w > h * 1.15
            let open = pane.pane != .none || (roomy && !pane.columnsClosed)
            ZStack(alignment: .topLeading) {
                if let t = p.current {
                    if roomy { inner(t, w: w, h: h, inset: rail ? inset : 0, rail: rail, open: open) }
                    else if side { sideways(t, w: w, h: h, pad: g.safeAreaInsets.leading >= 40 ? 8 : 24, large: large).padding(.top, 48) }
                    else { outer(t, w: w, h: h, lead: rail ? 32 : g.safeAreaInsets.leading >= 40 ? 8 : 24, trail: rail ? 0 : 24, rail: rail, open: open) }
                    if rail, open, pane.pane != .queue {
                        VStack(spacing: 12) { SingButton(); GlassCircle(icon: LyricsFull.open, label: "Full-screen lyrics", size: 43) { FullStage.shared.open(.lyrics) }; TranslateButton() }
                            .offset(x: w + inset * 0.43 - 21.5, y: max(60, (roomy ? 124 : 245) - g.safeAreaInsets.top))
                            .transition(.asymmetric(insertion: .opacity, removal: .identity)).modifier(AMRiseIn())      // gone at once: fading out, they hung over the controls
                    }
                }
                grabber.frame(width: w + (rail ? inset : 0)).modifier(AMRiseIn())
            }
            .frame(width: w, height: h, alignment: .topLeading)
            .onChange(of: open, initial: true) { _, v in PlayerDrag.shared.inList = v }
            .onChange(of: roomy && open ? w / 2 : 0, initial: true) { _, x in PlayerDrag.shared.listFromX = x }
        }
        .onAppear { PlayerDrag.shared.atTop = true; if let t = p.current { LyricsStore.shared.load(t) } }
        .onChange(of: p.current?.id) { _, _ in if let t = p.current { LyricsStore.shared.load(t) } }
        .sheet(item: $creditsFor) { AMCreditsSheet(t: $0).presentationDetents([.medium, .large]) }
        .background(AMBackdrop(art: p.current?.art ?? "").modifier(AMRiseIn(backdrop: true)))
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
        .onTapGesture { if let onClose { onClose() } else if let away { away() } else { dismiss() } }
    }
    // Every piece (cover, title, controls) is one view that stays and moves, so opening lyrics slides it all into place
    // like the Music app instead of fading one layout into another.

    /// A phone, or the Duo's outer screen: the cover shrinks into the top corner with the title beside it, the controls
    /// stay where they are, and lyrics or Up Next fill the middle.
    func outer(_ t: Track, w: CGFloat, h: CGFloat, lead: CGFloat, trail: CGFloat, rail: Bool, open: Bool) -> some View {
        let cw = w - lead - trail, top: CGFloat = 44, small: CGFloat = 72
        let bh = min(300, max(208, h * 0.33)), bottom = h - bh - 8, titleY = bottom - 60
        let size = max(110, min(cw, titleY - top - 28))
        return ZStack(alignment: .topLeading) {
            if open {
                paneView(rail: rail).frame(width: cw, height: max(60, bottom - top - small - 14)).offset(y: top + small + 8).transition(.opacity).modifier(AMRiseIn())
            }
            coverView(t, open ? small : size, small: open, width: cw)
                .offset(x: open ? 0 : (cw - size) / 2, y: open ? top : top + (titleY - top - size) / 2)
            titleRow(t).frame(width: open ? cw - small - 14 : cw, height: 52).offset(x: open ? small + 14 : 0, y: open ? top + 10 : titleY).modifier(AMRiseIn())
            VStack(spacing: 0) {
                AMSeek(duration: p.duration); Spacer(minLength: 0); transport; Spacer(minLength: 0); volume; Spacer(minLength: 0); bottomRow
            }.frame(width: cw, height: bh).offset(y: bottom).modifier(AMRiseIn())
        }
        .frame(width: cw, height: h, alignment: .topLeading).padding(.leading, lead)
    }
    /// The Duo open: cover and controls are one column, in the middle of the screen on its own and sliding left to make
    /// room for lyrics or Up Next.
    func inner(_ t: Track, w: CGFloat, h: CGFloat, inset: CGFloat, rail: Bool, open: Bool) -> some View {
        let full = w + inset, colW = min(396, full / 2 - 78), left = max(24, full * 0.055)
        let row = h - 50, seek = row - 152, titleY = seek - 58, top: CGFloat = 44
        let size = max(140, min(colW, titleY - top - 20)), right = full / 2 + 20
        return ZStack(alignment: .topLeading) {
            if open {
                paneView(rail: rail).frame(width: max(120, w - right - (rail ? 0 : 24)), height: row - top - 12).offset(x: right, y: top + 4)
                    .transition(.opacity.combined(with: .offset(x: 70))).modifier(AMRiseIn())
            }
            ZStack(alignment: .topLeading) {
                coverView(t, size, small: false, width: colW).offset(x: (colW - size) / 2, y: top + (titleY - top - size) / 2)
                titleRow(t).frame(width: colW, height: 52).offset(y: titleY).modifier(AMRiseIn())
                VStack(spacing: 0) {
                    AMSeek(duration: p.duration); Spacer(minLength: 0)
                    // With this much room shuffle and repeat are at the ends of the row, as in the Music app.
                    transport.overlay {
                        HStack {
                            Button { p.shuffle.toggle() } label: { endIcon("shuffle", p.shuffle) }.accessibilityLabel("Shuffle")
                            Spacer()
                            Button { p.cycleRepeat() } label: { endIcon(p.repeatOne ? "repeat.1" : "repeat", p.repeatOne || p.repeatAll) }.accessibilityLabel("Repeat")
                        }.buttonStyle(Press())
                    }
                    Spacer(minLength: 0); volume
                }
                    .frame(width: colW, height: 144).offset(y: seek).modifier(AMRiseIn())
            }
            .frame(width: colW, height: h, alignment: .topLeading)
            .offset(x: open ? left : (full - colW) / 2)
            wideRow(open: open).frame(width: w - left - (rail ? 0 : 16), height: 44).offset(x: left, y: row).modifier(AMRiseIn())
        }
        .frame(width: w, height: h, alignment: .topLeading)
    }
    /// An iPhone, or the Duo's outer screen, on its side.
    @ViewBuilder func sideways(_ t: Track, w: CGFloat, h: CGFloat, pad: CGFloat, large: Bool) -> some View {
        if pane.pane != .none { twoColumns(t, w: w, h: h, pad: pad, large: large) }
        else {
            HStack(spacing: 28) {
                cover(t, min(h - 60, w * 0.42), large: large)
                VStack(spacing: 0) { Spacer(minLength: 0); controls(t, large: large); Spacer(minLength: 0) }
            }.padding(.horizontal, pad)
        }
    }
    /// One picture that changes size (always the sharp one, so it doesn't reload on the way). Sinks back when paused.
    @ViewBuilder func coverView(_ t: Track, _ size: CGFloat, small: Bool, width: CGFloat) -> some View {
        let playing = p.isPlaying || p.loading
        if p.videoOn && !small { VideoCover(t: t, width: width, maxHeight: max(100, size - 50)).frame(width: size, height: size) }
        else {
            RemoteImage(url: artURL(t.art, 544)) { $0.resizable().scaledToFill() } placeholder: { Color.white.opacity(0.08) }
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: small ? 9 : 12, style: .continuous))
                .shadow(color: .black.opacity(small ? 0.25 : playing ? 0.4 : 0.2), radius: small ? 8 : playing ? 28 : 12, y: small ? 4 : playing ? 16 : 6)
                .scaleEffect(playing || small ? 1 : 0.8)
                .animation(.spring(response: 0.5, dampingFraction: 0.7), value: playing)
                .contentShape(Rectangle())
                .modifier(AMRiseCover(drawn: playing || small ? 1 : 0.8))
                .onTapGesture { if small { withAnimation(AMPane.move) { pane.pane = .none } } }
        }
    }
    func titleRow(_ t: Track) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                AMGlide(text: t.title).font(.system(size: 18, weight: .semibold))
                Menu { goToMenu(t) } label: { Text(t.artistLine).font(.system(size: 17)).foregroundStyle(.white.opacity(0.75)).lineLimit(1) }.buttonStyle(.plain)
            }
            Spacer(minLength: 0)
            likeButton(t); moreButton(t)
        }
    }
    var volume: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.fill").font(.system(size: 13))
            AMVolume().frame(height: 34).offset(y: 8)      // iOS draws the slider at the top of its space
            Image(systemName: "speaker.wave.3.fill").font(.system(size: 13))
        }.foregroundStyle(.white.opacity(0.6))
    }
    /// The bottom of the open Duo: AirPlay on the left, lyrics and Up Next on the right, across the whole screen.
    func wideRow(open: Bool) -> some View {
        HStack(spacing: 14) {
            AirPlayButton().frame(width: 30, height: 30); AMRouteName(); DevicesButton()
            Spacer()
            lyricsButton(on: open && pane.pane != .queue) { pane.toggleColumnLyrics() }
            queueButton
        }.buttonStyle(Press())
    }
    /// Cover and controls | lyrics or Up Next. Wider than tall on iOS 27.1 it's an ArrangementView, which keeps both
    /// columns clear of the Duo's fold when it's half open.
    @ViewBuilder func twoColumns(_ t: Track, w: CGFloat, h: CGFloat, pad: CGFloat, large: Bool) -> some View {
        let col = w / 2
        let left = VStack(spacing: 0) {
            Spacer(minLength: 0)
            cover(t, max(140, min(col - pad * 2, h - 440)), large: large)
            Spacer(minLength: 0)
            controls(t, large: large)
        }.padding(.horizontal, pad)
        let right = Group { if pane.pane == .queue { queue } else { LyricsView(bare: true) { pane.toggleColumnLyrics() } } }
            .padding(.horizontal, pad).padding(.bottom, 8)
        if w > h, #available(iOS 27.1, *) {
            ArrangementView { left } secondary: { right }
                .arrangementViewStyle(.split.axes(.horizontal))
        } else {
            HStack(spacing: 0) { left.frame(maxWidth: .infinity); right.frame(maxWidth: .infinity) }
        }
    }
    @ViewBuilder func paneView(rail: Bool) -> some View {
        if pane.pane == .queue { queue } else { LyricsView(bare: true, rail: rail) { pane.toggle(.lyrics) } }
    }
    /// The cover is full size while playing and sinks back a little when paused.
    @ViewBuilder func cover(_ t: Track, _ size: CGFloat, large: Bool) -> some View {
        let playing = p.isPlaying || p.loading
        if p.videoOn { VideoCover(t: t, width: size, maxHeight: size) }
        else {
            Artwork(url: t.art, size: size)
                .clipShape(RoundedRectangle(cornerRadius: large ? 14 : 12, style: .continuous))
                .shadow(color: .black.opacity(playing ? 0.45 : 0.2), radius: playing ? 30 : 12, y: playing ? 18 : 6)
                .scaleEffect(playing ? 1 : 0.8)
                .animation(.spring(response: 0.5, dampingFraction: 0.7), value: playing)
                .frame(maxWidth: .infinity)
        }
    }
    func likeButton(_ t: Track) -> some View {
        Button { lib.toggleLike(t) } label: {
            Image(systemName: lib.isLiked(t) ? "star.fill" : "star").font(.system(size: 22, weight: .semibold))
                .frame(width: 40, height: 40)
                .contentTransition(.symbolEffect(.replace))
        }.buttonStyle(Press()).accessibilityLabel(lib.isLiked(t) ? "Remove from Liked Songs" : "Add to Liked Songs")
    }
    /// The Music app's ⋯ menu: Download / Favourite / Share across the top, then playlists, a station, Go to, and
    /// hiding a song with no singing. (Apple's View Credits and Report a Concern have nothing honest behind them in Shir.)
    func moreButton(_ t: Track) -> some View {
        Menu {
            ControlGroup {
                Button { lib.isDownloaded(t) ? lib.removeDownload(t) : lib.download(t) } label: {
                    Label(lib.isDownloaded(t) ? "Remove" : "Download", systemImage: lib.isDownloaded(t) ? "checkmark.circle" : "arrow.down.circle")
                }
                Button { lib.toggleLike(t) } label: {
                    Label(lib.isLiked(t) ? "Undo" : "Favourite", systemImage: lib.isLiked(t) ? "star.slash" : "star")
                }
                ShareLink(item: songLink(t.id)) { Label("Share", systemImage: "square.and.arrow.up") }
            }
            Menu {
                ForEach(lib.playlists) { pl in Button(pl.name) { lib.add(t, to: pl) } }
                Button { lib.add(t, to: lib.newPlaylist("Playlist \(lib.playlists.count + 1)")) } label: { Label("New Playlist", systemImage: "plus") }
            } label: { Label("Add to Playlist", systemImage: "text.badge.plus") }
            SwitchToVideoItem(t: t)
            Button { Player.shared.radio = true; Player.shared.play(t) } label: { Label("Create Station", systemImage: "dot.radiowaves.left.and.right") }
            Menu {
                if t.artists.contains(where: { !$0.id.isEmpty }) {
                    Button { Nav.shared.openArtist(of: t) } label: { Label("Artist", systemImage: "music.microphone") }
                }
                Button {
                    NotificationCenter.default.post(name: .init("shirClosePlayer"), object: nil)
                    Nav.shared.open(.songAlbum(t))
                } label: { Label("Album", systemImage: "square.stack") }
            } label: { Label("Go to", systemImage: "arrow.up.right") }
            Button { creditsFor = t } label: { Label("View Credits", systemImage: "info.circle") }
            if Kosher.shared.isAdminDevice {
                Divider()
                Button(role: .destructive) { Kosher.shared.hideNoSinging(t) } label: { Label("No Singing – Hide This Song", systemImage: "mic.slash") }
            }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 20, weight: .bold)).frame(width: 40, height: 40).contentShape(Rectangle())
        }
        .accessibilityLabel("More")
    }
    /// Tapping the artist line, as in the Music app: Go to Album (with its name) and Go to Artist (with every
    /// artist on the song; with several, a list to pick from).
    @ViewBuilder func goToMenu(_ t: Track) -> some View {
        let artists = t.artists.filter { !$0.id.isEmpty }
        Button {
            NotificationCenter.default.post(name: .init("shirClosePlayer"), object: nil)
            Nav.shared.open(.songAlbum(t))
        } label: {
            Label { Text("Go to Album"); Text(t.album?.name.isEmpty == false ? t.album!.name : t.title) } icon: { Image(systemName: "square.stack") }
        }
        if !artists.isEmpty {
            Button { Nav.shared.openArtist(of: t) } label: { Label { Text("Go to Artist"); Text(t.artistLine) } icon: { Image(systemName: "music.microphone") } }
        }
    }
    @ViewBuilder func controls(_ t: Track, large: Bool) -> some View {
        VStack(spacing: large ? 22 : 18) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.title).font(large ? .title2.bold() : .title3.bold()).lineLimit(1)
                    Menu { goToMenu(t) } label: {
                        Text(t.artistLine).font(large ? .title3 : .body).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                    }.buttonStyle(.plain)
                }
                Spacer()
                likeButton(t); moreButton(t)
            }
            if let e = p.error { Text(e).font(.caption).foregroundStyle(amAccent).frame(maxWidth: .infinity, alignment: .leading) }
            AMSeek(duration: p.duration)
            transport
            volume
            bottomRow
        }
    }
    /// Back, play, forward. Shuffle and repeat are at the top of Up Next, as in the Music app.
    var transport: some View {
        HStack(spacing: 36) {
            Button { p.previous() } label: { Image(systemName: "backward.fill").font(.system(size: 27)).frame(width: 62, height: 52) }.accessibilityLabel("Previous")
            Button { p.toggle() } label: {
                ZStack {
                    if p.loading { ProgressView().tint(.white).controlSize(.large) }
                    else { Image(systemName: p.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 38)).contentTransition(.symbolEffect(.replace)) }
                }.frame(width: 62, height: 52)
            }.accessibilityLabel(p.isPlaying ? "Pause" : "Play")
            Button { p.next() } label: { Image(systemName: "forward.fill").font(.system(size: 27)).frame(width: 62, height: 52) }.accessibilityLabel("Next")
        }.buttonStyle(Press()).frame(maxWidth: .infinity)
    }
    func endIcon(_ name: String, _ on: Bool) -> some View {
        Image(systemName: name).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white.opacity(on ? 1 : 0.35))
            .shadow(color: .white.opacity(on ? 0.5 : 0), radius: 5).frame(width: 40, height: 44).contentShape(Rectangle())
    }
    func toggleIcon(_ name: String, on: Bool) -> some View {
        Image(systemName: name).font(.system(size: 17, weight: .semibold))
            .foregroundStyle(on ? Color.black : Color.white.opacity(0.75))
            .frame(width: 36, height: 30).background(on ? Color.white.opacity(0.85) : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
    /// Lyrics and Up Next: a pale round backing while they're open, like the Music app.
    func roundToggle(_ name: String, on: Bool) -> some View {
        Image(systemName: name).font(.system(size: 20, weight: .semibold))
            .foregroundStyle(on ? Color.black.opacity(0.6) : Color.white.opacity(0.7))
            .frame(width: 38, height: 38).background(on ? Color.white.opacity(0.65) : Color.clear, in: Circle())
    }
    /// Lyrics on the left, AirPlay and your other devices in the middle, Up Next on the right.
    var bottomRow: some View {
        ZStack {
            HStack(spacing: 14) { AirPlayButton().frame(width: 30, height: 30); AMRouteName().frame(maxWidth: 110).fixedSize(horizontal: true, vertical: false); DevicesButton() }
            HStack { lyricsButton(on: pane.pane == .lyrics) { pane.toggle(.lyrics) }; Spacer(); queueButton }
        }.buttonStyle(Press())
    }
    /// Tap: lyrics. Hold: choose where the lyrics come from.
    func lyricsButton(on: Bool, _ tap: @escaping () -> Void) -> some View {
        Menu { LyricsSourceItems() } label: { roundToggle(on ? "quote.bubble.fill" : "quote.bubble", on: on) } primaryAction: { tap() }
            .accessibilityLabel("Lyrics").accessibilityHint("Hold to choose the lyrics source")
    }
    var queueButton: some View {
        Button { pane.toggle(.queue) } label: { roundToggle("list.bullet", on: pane.pane == .queue) }.accessibilityLabel("Up Next")
    }
    /// Up Next, with shuffle, repeat and "keep playing" at the top of the list like the Music app.
    var queue: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Playing Next").font(.headline)
                    if let a = p.current?.album?.name, !a.isEmpty { Text("From \(a)").font(.subheadline).foregroundStyle(.white.opacity(0.6)).lineLimit(1) }
                }
                Spacer()
                HStack(spacing: 6) {
                    Button { p.shuffle.toggle() } label: { toggleIcon("shuffle", on: p.shuffle) }.accessibilityLabel("Shuffle")
                    Button { p.cycleRepeat() } label: { toggleIcon(p.repeatOne ? "repeat.1" : "repeat", on: p.repeatOne || p.repeatAll) }.accessibilityLabel("Repeat")
                    Button { p.radio.toggle() } label: { toggleIcon("infinity", on: p.radio) }.accessibilityLabel("Keep playing similar songs")
                }.buttonStyle(Press())
            }
            HStack {
                JamButton()
                Spacer()
                if p.queue.count > 1 { Button("Clear") { withAnimation { p.clearQueue() } }.font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.7)) }
            }
            List {
                ForEach(Array(p.queue.enumerated()), id: \.offset) { i, t in
                    HStack(spacing: 12) {
                        Artwork(url: t.art, size: 44).clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.title).font(.subheadline.weight(.medium)).foregroundStyle(i == p.index ? amAccent : Color.white).lineLimit(1)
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

/// The system volume slider, white on the blurred cover.
struct AMVolume: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let v = MPVolumeView(frame: .zero)
        v.tintColor = .white
        v.setMinimumVolumeSliderImage(nil, for: .normal)
        return v
    }
    func updateUIView(_ v: MPVolumeView, context: Context) {}
}

/// The song's own cover, blown up and blurred behind the player, darkened so the white controls read.
struct AMBackdrop: View {
    let art: String
    var body: some View {
        ZStack {
            amInk
            if !art.isEmpty {
                RemoteImage(url: artURL(art, 226)) { $0.resizable().scaledToFill() } placeholder: { Color.clear }
                    .scaleEffect(1.6).blur(radius: 70).opacity(0.9)
                    .id(art).transition(.opacity)
            }
            LinearGradient(colors: [.black.opacity(0.12), .black.opacity(0.4)], startPoint: .top, endPoint: .bottom)
        }
        .animation(.easeInOut(duration: 0.6), value: art)
        .clipped()              // clip first, then reach under the bars: clipping after cut it off at the bottom edge
        .ignoresSafeArea()
    }
}

/// A thin seek bar that grows thicker while you drag it, times below.
struct AMSeek: View {
    @ObservedObject var clock = Player.shared.clock
    @ObservedObject var sing = Sing.shared
    let duration: Double
    @LabState private var drag: Double?
    func fmt(_ s: Double) -> String { let s = Int(max(0, s)); return String(format: "%d:%02d", s / 60, s % 60) }
    var body: some View {
        let total = max(1, duration), cur = drag ?? clock.time, note = Player.shared.error ?? sing.note
        VStack(spacing: 4) {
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
                .overlay { Text(note).lineLimit(1).padding(.horizontal, 40) }
                .font(.caption.monospacedDigit().weight(.medium)).foregroundStyle(Color.white.opacity(drag == nil ? 0.55 : 0.9))
        }
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(fmt(cur)) of \(fmt(duration))")
    }
}

// MARK: New

/// The New tab: the newest kosher release as a big card, New Releases, and Browse by Category (Shir's kosher themes).
struct AMNew: View {
    @ObservedObject var k = Kosher.shared
    @ObservedObject var lib = Library.shared
    let tiles: [Color] = [Color(red: 0.93, green: 0.27, blue: 0.36), Color(red: 0.36, green: 0.42, blue: 0.95), Color(red: 0.98, green: 0.58, blue: 0.22),
                          Color(red: 0.2, green: 0.7, blue: 0.56), Color(red: 0.64, green: 0.33, blue: 0.86), Color(red: 0.16, green: 0.6, blue: 0.86)]
    var body: some View {
        GeometryReader { g in
            let card = AMSize(width: g.size.width).card(height: g.size.height)
            let cols = max(2, Int((g.size.width - 32) / 170))
            let tw = (g.size.width - 32 - CGFloat(cols - 1) * 12) / CGFloat(cols)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 28) {
                    AMTitle(text: "New")
                    if let h = k.home {
                        let plan = HomePlan(h, tiles: 8, picks: 15, hero: true, played: lib.jumpBackIn)
                        if let a = plan.hero { feature(a, width: min(640, g.size.width - 32)).pageEdge() }
                        if !plan.latest.isEmpty { AMShelf(title: "New Releases", all: plan.latest.map { .album($0) }) { ForEach(plan.latest) { AMAlbumCard(a: $0, width: card) } } }
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Browse by Category").font(.title3.bold()).foregroundStyle(.white)
                            LazyVGrid(columns: Array(repeating: GridItem(.fixed(tw), spacing: 12), count: cols), alignment: .leading, spacing: 12) {
                                ForEach(Array(KosherHomeFeed.themes.enumerated()), id: \.offset) { i, t in
                                    NavigationLink(value: Route.theme(t.title, t.query)) {
                                        Text(t.title).font(.headline).foregroundStyle(.white).multilineTextAlignment(.leading)
                                            .padding(12).frame(width: tw, height: tw * 0.62, alignment: .bottomLeading)
                                            .background(LinearGradient(colors: [tiles[i % tiles.count], tiles[i % tiles.count].opacity(0.6)], startPoint: .topLeading, endPoint: .bottomTrailing),
                                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    }.buttonStyle(Press())
                                }
                            }
                        }.pageEdge()
                    } else {
                        VStack(spacing: 12) { ProgressView(); Text("Finding new kosher music…").foregroundStyle(.secondary) }
                            .frame(maxWidth: .infinity).padding(.top, 60)
                    }
                }.padding(.bottom, amBottom).id("top")
            }
            .modifier(ToTop(tab: .new))
            .modifier(PullUpRefresh { await k.refreshNow() })
        }
        .background(amInk)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { if k.home == nil { k.loadHome() } }
    }
    /// Like the Music app's editorial cards: a small caption, the title, then the wide artwork.
    func feature(_ a: AlbumItem, width: CGFloat) -> some View {
        let _ = Hints.note(a)
        return NavigationLink(value: Route.album(a.id)) {
            VStack(alignment: .leading, spacing: 2) {
                Text("NEW RELEASE").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(a.title).font(.title3).foregroundStyle(.white).lineLimit(1)
                Text(a.artists.map(\.name).joined(separator: ", ")).font(.title3).foregroundStyle(.secondary).lineLimit(1).padding(.bottom, 8)
                Artwork(url: a.thumb, size: width).frame(width: width, height: width * 0.62).clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }.buttonStyle(Press())
    }
}

// MARK: System tab bar (iOS 26.1+)

/// The Music app's tab bar: the system's own Liquid Glass TabView with Search as its round tab and the small player
/// as its accessory. The Duo moves it into the side strip by itself (iOS 27.1 SDK); the selection is RootView's, so it
/// survives folding.
@available(iOS 26.1, *)
struct AMTabs: View {
    @Binding var tab: AppTab
    let page: (AppTab) -> AnyView
    let open: () -> Void
    @ObservedObject var now = NowID.shared
    var body: some View {
        TabView(selection: $tab) {
            Tab("Home", systemImage: "house.fill", value: AppTab.home) { page(.home).tint(amAccent) }
            Tab("New", systemImage: "square.grid.2x2.fill", value: AppTab.new) { page(.new).tint(amAccent) }
            Tab("Library", systemImage: "square.stack.fill", value: AppTab.library) { page(.library).tint(amAccent) }
            Tab("Settings", systemImage: "gearshape.fill", value: AppTab.settings) { page(.settings).tint(amAccent) }
            Tab(value: AppTab.search, role: .search) { page(.search).tint(amAccent) }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory(isEnabled: now.id != nil) { AMAccessory(open: open) }
        .tint(amTabBlue)
    }
}

/// The small player in the tab bar: cover, song, play/pause and next; folded into the bar it keeps just the song and play.
@available(iOS 26.1, *)
struct AMAccessory: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.horizontalSizeClass) private var hsc
    @ObservedObject var p = Player.shared
    let open: () -> Void
    @LabState private var sheetFor: Track?
    var body: some View {
        if let t = p.current {
            let inline = placement == .inline
            // The Duo open (a regular width): the whole set of controls in the bar, like the Music app there.
            Group { if hsc == .regular && !inline { wide(t) } else { compact(t, inline: inline) } }
                .modifier(AMMiniHide())
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(AMSpot(kind: .bar))
                .task(id: t.id) { if let u = artURL(t.art, 544) { _ = await ImageStore.shared.load(u) } }      // the big cover, ready before it's opened
        }
    }
    func compact(_ t: Track, inline: Bool) -> some View {
        HStack(spacing: 10) {
            Artwork(url: t.art, size: inline ? 26 : 32).clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous)).background(AMSpot(kind: .art))
            VStack(alignment: .leading, spacing: 0) {
                AMGlide(text: t.title).font(.subheadline.weight(.semibold))
                if !inline { Text(p.loading ? "Loading…" : (p.error ?? t.artistLine)).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 4)
            playButton
            if !inline {
                Button { p.next() } label: { Image(systemName: "forward.fill").font(.system(size: 17)).frame(width: 34, height: 34) }
                    .buttonStyle(Press()).accessibilityLabel("Next")
            }
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 10)
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
    }
    var playButton: some View {
        Button { p.toggle() } label: {
            Group {
                if p.loading { ProgressView() }
                else { Image(systemName: p.isPlaying ? "pause.fill" : "play.fill").contentTransition(.symbolEffect(.replace)) }
            }.font(.system(size: 19)).frame(width: 34, height: 34)
        }.buttonStyle(Press()).accessibilityLabel(p.isPlaying ? "Pause" : "Play")
    }
    func icon(_ name: String, _ label: String, on: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 17, weight: .semibold)).foregroundStyle(on ? amTabBlue : Color.primary).frame(width: 38, height: 34)
        }.buttonStyle(Press()).accessibilityLabel(label)
    }
    func wide(_ t: Track) -> some View {
        HStack(spacing: 6) {
            icon("shuffle", "Shuffle", on: p.shuffle) { p.shuffle.toggle() }
            icon("backward.fill", "Previous") { p.previous() }
            playButton
            icon("forward.fill", "Next") { p.next() }
            icon(p.repeatOne ? "repeat.1" : "repeat", "Repeat", on: p.repeatOne || p.repeatAll) { p.cycleRepeat() }
            HStack(spacing: 10) {
                Artwork(url: t.art, size: 32).clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous)).background(AMSpot(kind: .art))
                VStack(alignment: .leading, spacing: 0) {
                    AMGlide(text: t.title).font(.subheadline.weight(.semibold))
                    Text(p.loading ? "Loading…" : (p.error ?? t.artistLine)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
            }
            .padding(.leading, 10)
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
            icon("ellipsis", "More") { sheetFor = t }
            icon("quote.bubble", "Lyrics") { AMPane.shared.pane = .lyrics; open() }
            icon("list.bullet", "Up Next") { AMPane.shared.pane = .queue; open() }
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 10)
        .trackSheet($sheetFor, beside: nil)
    }
}

/// Where the sound is going (iPhone speaker, AirPods…), beside the AirPlay button like the Music app.
struct AMRouteName: View {
    @LabState private var name = ""
    func read() {
        let o = AVAudioSession.sharedInstance().currentRoute.outputs.first
        name = o.map { $0.portType == .builtInSpeaker || $0.portType == .builtInReceiver ? "" : $0.portName } ?? ""
    }
    var body: some View {
        Text(name).font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
            .onAppear(perform: read)
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { _ in DispatchQueue.main.async { read() } }
    }
}

/// A repeatable shuffle for the day (SplitMix64), so Top Picks keep one order all day and change the next.
struct DaySeed: RandomNumberGenerator {
    var seed: UInt64
    mutating func next() -> UInt64 { seed &+= 0x9E3779B97F4A7C15; var z = seed; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31) }
}
