import SwiftUI
import ShirKosher
import AVKit

/// The system AirPlay / Bluetooth output picker.
struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView(); v.tintColor = .white; v.activeTintColor = UIColor(red: 0.11, green: 0.73, blue: 0.33, alpha: 1); return v
    }
    func updateUIView(_ v: AVRoutePickerView, context: Context) {}
}

// Spotify-style layouts, used when Settings → Theme is "Spotify".
let spGreen = Color(red: 0.11, green: 0.73, blue: 0.33)
let spBase = Color(red: 0.07, green: 0.07, blue: 0.07)       // #121212
let spCard = Color(red: 0.16, green: 0.16, blue: 0.16)       // #282828
let spGray = Color(red: 0.70, green: 0.70, blue: 0.70)       // #B3B3B3

// MARK: Home

struct SpotifyHome: View {
    @ObservedObject var k = Kosher.shared
    @ObservedObject var lib = Library.shared
    @ObservedObject var mixes = Mixes.shared
    @LabState private var chip: Int?
    @LabState private var chipSongs: [Track] = []
    @LabState private var chipAlbums: [AlbumItem] = []
    @LabState private var chipBusy = false
    @LabState private var sub = 0     // 0 all, 1 songs, 2 albums
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                // Profile dot + filter chips
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        SpProfileDot()
                        Button { withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { chip = nil } } label: { SpChipLabel(text: "All", on: chip == nil) }.buttonStyle(Press())
                        ForEach(Array(KosherHomeFeed.themes.enumerated()), id: \.offset) { i, t in
                            if chip == i {
                                // Spotify-style: the picked chip grows attached sub-filters
                                HStack(spacing: 0) {
                                    Button { pick(i, t.query) } label: {
                                        Text(t.title).font(.system(size: 14)).padding(.horizontal, 14).padding(.vertical, 7)
                                            .background(spGreen, in: Capsule()).foregroundStyle(.black)
                                    }.buttonStyle(Press())
                                    ForEach(Array(["Songs", "Albums"].enumerated()), id: \.offset) { j, label in
                                        Button { withAnimation { sub = sub == j + 1 ? 0 : j + 1 } } label: {
                                            Text(label).font(.system(size: 14)).padding(.horizontal, 12).padding(.vertical, 7)
                                                .background(sub == j + 1 ? Color.white.opacity(0.25) : .clear, in: Capsule())
                                                .foregroundStyle(.white)
                                        }.buttonStyle(Press())
                                    }
                                }
                                .modifier(Glass(shape: Capsule()))
                                .transition(.scale(scale: 0.9).combined(with: .opacity))
                            } else if chip == nil {
                                Button { pick(i, t.query) } label: { SpChipLabel(text: t.title, on: false) }.buttonStyle(Press())
                            }
                        }
                    }.pageEdge().padding(.vertical, 4)
                }
                .padding(.top, 10).padding(.bottom, -8)
                if chip != nil {
                    if chipBusy { ProgressView().frame(maxWidth: .infinity).padding(.top, 40) }
                    if !chipAlbums.isEmpty && sub != 1 {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Albums & singles").font(.title2.bold()).foregroundStyle(.white)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 14, alignment: .top)], alignment: .leading, spacing: 18) {
                                ForEach(sub == 0 ? Array(chipAlbums.prefix(12)) : chipAlbums) { SpAlbumCard(a: $0) }
                            }
                        }.pageEdge()
                    }
                    if !chipSongs.isEmpty && sub != 2 {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Songs").font(.title2.bold()).foregroundStyle(.white)
                            ForEach(Array(chipSongs.enumerated()), id: \.offset) { i, t in TrackRow(t: t, list: chipSongs, i: i).id(t.id) }
                        }.pageEdge()
                    }
                } else if let h = k.home {
                    // 2-column grid of recent / speed dial items
                    let plan = HomePlan(h, tiles: 8, picks: 15, hero: true, played: lib.jumpBackIn)
                    if !plan.tiles.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 165), spacing: 8)], spacing: 8) {
                            ForEach(plan.tiles, id: \.id) { SpotifyTile(item: $0) }
                        }.pageEdge()
                    }
                    if !lib.recent.isEmpty {
                        let plays = lib.jumpBackIn, list = plays.compactMap(\.track)
                        SpShelf(title: "Jump back in") {
                            ForEach(plays) { x in
                                switch x {
                                case let .album(a): SpAlbumCard(a: a)
                                case let .list(l): SpListCard(l: l)
                                case let .song(t): SpSongCard(t: t, list: list, i: list.firstIndex { $0.id == t.id } ?? 0)
                                }
                            }
                        }
                    }
                    let mixes = Mixes.shared.shown
                    if !mixes.isEmpty { SpShelf(title: mixesTitle()) { ForEach(mixes) { SpMixCard(m: $0) } } }
                    if let a = plan.hero { SpotifyNewRelease(a: a) }
                    else if let t = plan.heroSong { SpotifyFeature(t: t, list: [t] + plan.picks) }
                    if !plan.latest.isEmpty { SpShelf(title: "New releases for you") { ForEach(plan.latest) { SpAlbumCard(a: $0) } } }
                    if !plan.picks.isEmpty { SpShelf(title: "Made for you") { ForEach(Array(plan.picks.enumerated()), id: \.offset) { i, t in SpSongCard(t: t, list: plan.picks, i: i) } } }
                    if !plan.top.isEmpty { SpShelf(title: "Top songs") { ForEach(Array(plan.top.enumerated()), id: \.offset) { i, t in SpSongCard(t: t, list: plan.top, i: i) } } }
                    ForEach(Made.shared.shelves) { s in
                        let e = Made.shared.entries(s)
                        if e.count >= 3 { SpShelf(title: s.title) { ForEach(e) { x in switch x { case let .album(a): SpAlbumCard(a: a); case let .list(l): SpListCard(l: l); default: EmptyView() } } } }
                    }
                    if !plan.albums.isEmpty { SpShelf(title: "Popular albums") { ForEach(plan.albums) { SpAlbumCard(a: $0) } } }
                    ForEach(plan.mixes, id: \.title) { m in
                        SpShelf(title: m.title) { ForEach(Array(m.songs.enumerated()), id: \.offset) { i, t in SpSongCard(t: t, list: m.songs, i: i) } }
                    }
                    ForEach(plan.sections, id: \.title) { s in
                        let songs = s.items.compactMap { if case let .song(x) = $0 { return Kosher.track(x) } else { return nil } }
                        SpShelf(title: s.title) {
                            ForEach(s.items, id: \.id) { item in
                                switch item {
                                case let .artist(a): SpArtistCard(a: ArtistItem(id: a.id, name: a.title, thumb: a.thumbnail ?? ""))
                                case let .album(a): SpAlbumCard(a: Kosher.album(a))
                                case let .song(x): SpSongCard(t: Kosher.track(x), list: songs, i: songs.firstIndex { $0.id == x.id } ?? 0)
                                }
                            }
                        }
                    }
                } else {
                    VStack(spacing: 12) { ProgressView(); Text("Building your kosher home page…").foregroundStyle(spGray) }
                        .frame(maxWidth: .infinity).padding(.top, 60)
                }
            }.padding(.vertical, 8).padding(.bottom, 100).id("top")
        }
        .modifier(ToTop(tab: .home))
        .modifier(PullUpRefresh { await k.refreshNow() })
        .background(spBase)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { if k.home == nil { k.loadHome() }; if k.pendingHome != nil { k.applyPending() }; if let h = k.home { Backend.shared.prepare(h.quickPicks.filter(k.okSong).map(Kosher.track)) }; mixes.refreshIfNeeded() }
    }
    /// Several searches per category so each chip fills up (dozens of songs, all through the kosher filter),
    /// shown as they arrive. The home feed's own mix for the category goes first.
    static let chipQueries: [String: [String]] = [
        "Shabbos Table": ["shabbos zemiros", "shabbos songs", "zemiros shabbos", "shabbat songs jewish", "kah ribon", "yom zeh mechubad", "shalom aleichem song", "eishes chayil song", "lecha dodi", "shabbos kumzitz"],
        "Chassidic Classics": ["chassidic songs", "chassidish music", "chassidic classics", "hasidic music", "rebbe niggun", "chassidic wedding songs", "chabad niggunim", "breslov songs", "modzitz", "boyan niggun"],
        "Kumzitz": ["kumzitz", "kumzitz live", "jewish kumzitz", "kumzitz medley", "acoustic jewish songs", "slow jewish songs", "kumzitz guitar", "kumzitz niggunim", "shlomo carlebach songs", "ein od milvado kumzitz"],
        "Simcha & Wedding Dance": ["jewish wedding dance", "jewish wedding songs", "simcha dance", "jewish dance music", "chassidic wedding dance", "jewish wedding medley", "freilach", "od yishama", "simcha music live", "jewish party music"],
        "Acapella": ["jewish acapella", "acapella sefira", "a cappella jewish", "maccabeats", "acapella medley jewish", "sefirah acapella", "acapella kumzitz", "shira chadasha acapella", "acapella shabbos", "jewish vocal harmony"],
        "Classic Hits": ["classic jewish music", "jewish music classics", "mbd classics", "avraham fried classics", "old jewish songs", "jewish hits", "best jewish songs", "jewish music 90s", "shwekey hits", "jewish oldies"],
        "Niggunim": ["niggun", "niggunim", "chassidic niggun", "niggun without words", "chabad niggun", "breslov niggun", "niggun medley", "slow niggun", "carlebach niggun", "modzitzer niggun"],
    ]
    func pick(_ i: Int, _ q: String) {
        if chip == i { withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { chip = nil }; return }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { chip = i }; sub = 0; chipSongs = []; chipAlbums = []; chipBusy = true
        let title = KosherHomeFeed.themes.indices.contains(i) ? KosherHomeFeed.themes[i].title : ""
        let queries = Self.chipQueries[title] ?? [q, q + " songs", q + " music"]
        var seen = Set<String>(), seenAlbums = Set<String>()
        // Start with the home feed's mix for this category (already checked and instant).
        if let mix = k.home?.mixes.first(where: { $0.title == title }) {
            chipSongs = mix.songs.filter(k.okSong).map(Kosher.track).filter { seen.insert($0.id).inserted }
        }
        Task {
            await withTaskGroup(of: (Int, SearchResults).self) { g in
                // Albums and singles first (like Spotify's category pages), then songs.
                for (n, query) in queries.enumerated() {
                    g.addTask { @MainActor in (n, (try? await Backend.shared.search(query, "album")) ?? SearchResults()) }
                    g.addTask { @MainActor in (n, (try? await Backend.shared.search(query, "song")) ?? SearchResults()) }
                }
                for await (_, r) in g {
                    guard chip == i else { continue }
                    let songs = r.songs.filter { k.ok($0) && seen.insert($0.id).inserted }
                    let albums = r.albums.filter { k.ok($0) && seenAlbums.insert($0.id).inserted }
                    withAnimation(.easeOut(duration: 0.2)) {
                        chipSongs += songs; chipAlbums += albums
                        if !chipSongs.isEmpty || !chipAlbums.isEmpty { chipBusy = false }
                    }
                }
            }
            guard chip == i else { return }
            chipBusy = false
            Backend.shared.prepare(chipSongs)
        }
    }
    func spChip(_ t: String, _ i: Int) -> some View {
        Button { chip = i } label: {
            Text(t).font(.subheadline).padding(.horizontal, 14).padding(.vertical, 8)
                .background(chip == i ? spGreen : spCard, in: Capsule())
                .foregroundStyle(chip == i ? .black : .white)
        }.buttonStyle(Press())
    }
}

struct SpotifyTile: View {
    let item: KosherFeedItem
    var body: some View {
        let (title, art): (String, String) = {
            switch item {
            case let .song(s): let t = Kosher.track(s); return (t.title, t.thumb)
            case let .album(a): let x = Kosher.album(a); return (x.title, x.thumb)
            case let .artist(a): return (a.title, a.thumbnail ?? "")
            }
        }()
        let _ = { if case let .album(a) = item { Hints.note(Kosher.album(a)) } else if case let .artist(a) = item { Hints.note(ArtistItem(id: a.id, name: a.title, thumb: a.thumbnail ?? "")) } }()
        let isArtist: Bool = { if case .artist = item { return true } else { return false } }()
        let label = HStack(spacing: 8) {
            Group {
                if isArtist { Artwork(url: art, size: 40, round: true).padding(3) }
                else { Artwork(url: art, size: 46).clipShape(RoundedRectangle(cornerRadius: 4)) }
            }
            Text(title).font(.system(size: 12, weight: .bold)).foregroundStyle(.white).lineLimit(2).multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .frame(height: 46).background(spCard, in: RoundedRectangle(cornerRadius: 4)).clipShape(RoundedRectangle(cornerRadius: 4))
        switch item {
        // A song tile opens its album / single page, like Spotify (plays it only if YouTube has no album for it).
        case let .song(s): Button { let t = Kosher.track(s); openAlbum(t) { Player.shared.play(t) } } label: { label }.buttonStyle(Press())
        case let .album(a): NavigationLink(value: Route.album(a.id)) { label }.buttonStyle(Press())
        case let .artist(a): NavigationLink(value: Route.artist(a.id, a.title)) { label }.buttonStyle(Press())
        }
    }
}

/// "New release from …"-style feature card.
struct SpotifyFeature: View {
    let t: Track; let list: [Track]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Picked for you").font(.subheadline).foregroundStyle(spGray).pageEdge()
            Text(t.artistLine).font(.title2.bold()).foregroundStyle(.white).lineLimit(1).pageEdge()
            Button { Player.shared.play(list, at: 0) } label: {
                HStack(alignment: .top, spacing: 0) {
                    Artwork(url: t.thumb, size: 150)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Song").font(.subheadline).foregroundStyle(spGray)
                        Text(t.title).font(.headline).foregroundStyle(.white).lineLimit(2)
                        Text(t.artistLine).font(.subheadline).foregroundStyle(spGray).lineLimit(1)
                        Spacer()
                        HStack {
                            Button { Library.shared.toggleLike(t) } label: {
                                Image(systemName: Library.shared.isLiked(t) ? "checkmark.circle.fill" : "plus.circle").font(.title2)
                                    .foregroundStyle(Library.shared.isLiked(t) ? spGreen : spGray)
                            }.buttonStyle(Press())
                            Spacer()
                            Image(systemName: "play.fill").font(.title3).foregroundStyle(.black)
                                .frame(width: 44, height: 44).background(.white, in: Circle())
                        }
                    }.padding(14)
                }
                .frame(height: 150)
                .background(spCard, in: RoundedRectangle(cornerRadius: 8)).clipShape(RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(Press()).pageEdge()
        }
    }
}

struct SpShelf<Content: View>: View {
    let title: String; @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 20, weight: .bold)).foregroundStyle(.white).pageEdge()
            ScrollView(.horizontal, showsIndicators: false) { LazyHStack(alignment: .top, spacing: 14) { content }.pageEdge() }
        }
    }
}
struct SpSongCard: View {
    let t: Track; let list: [Track]; let i: Int
    var body: some View {
        // Like Spotify: a song tile opens its single / album page (music videos with no album just play).
        Button { openAlbum(t) { Player.shared.play(list, at: i) } } label: {
            VStack(alignment: .leading, spacing: 3) {
                Artwork(url: t.thumb, size: 140).clipShape(RoundedRectangle(cornerRadius: 4))
                Text(t.videoType == "video" ? "Music video" : "Song").font(.system(size: 12)).foregroundStyle(spGray).padding(.top, 6)
                Text(t.title).font(.system(size: 13, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                Text(t.artistLine).font(.system(size: 13)).foregroundStyle(spGray).lineLimit(2)
            }.frame(width: 140, alignment: .leading)
        }.buttonStyle(Press())
        .contextMenu { Button { Player.shared.play(list, at: i) } label: { Label("Play", systemImage: "play.fill") }; TrackMenu(t: t) }
    }
}
struct SpAlbumCard: View {
    let a: AlbumItem
    var body: some View {
        let _ = Hints.note(a)
        NavigationLink(value: Route.album(a.id)) {
            VStack(alignment: .leading, spacing: 3) {
                Artwork(url: a.thumb, size: 140).clipShape(RoundedRectangle(cornerRadius: 4))
                Text(a.kind ?? "Album").font(.system(size: 12)).foregroundStyle(spGray).padding(.top, 6)
                Text(a.title).font(.system(size: 13, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                Text(a.artists.map(\.name).joined(separator: ", ")).font(.system(size: 13)).foregroundStyle(spGray).lineLimit(2)
            }.frame(width: 140, alignment: .leading)
        }.buttonStyle(Press())
    }
}
struct SpArtistCard: View {
    let a: ArtistItem
    var body: some View {
        let _ = Hints.note(a)
        NavigationLink(value: Route.artist(a.id, a.name)) {
            VStack(spacing: 8) {
                Artwork(url: a.thumb, size: 150, round: true)
                Text(a.name).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                Text("Artist").font(.caption).foregroundStyle(spGray)
            }.frame(width: 150)
        }.buttonStyle(Press())
    }
}

// MARK: Bottom bar + mini player

struct SpotifyMini: View {
    @ObservedObject var p = Player.shared
    @ObservedObject var lib = Library.shared
    @ObservedObject var th = Theme.shared
    let open: () -> Void
    var body: some View {
        if let t = p.current {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Artwork(url: t.art, size: 40).clipShape(RoundedRectangle(cornerRadius: 4))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(t.title).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                        Text(p.loading ? "Loading…" : (p.error ?? t.artistLine)).font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Button { lib.toggleLike(t) } label: {
                        Image(systemName: lib.isLiked(t) ? "checkmark.circle.fill" : "plus.circle").font(.system(size: 24))
                            .foregroundStyle(lib.isLiked(t) ? spGreen : .white)
                    }.buttonStyle(Press())
                    Button { p.toggle() } label: {
                        Image(systemName: p.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 24)).foregroundStyle(.white).frame(width: 40, height: 40).contentTransition(.symbolEffect(.replace))
                    }.buttonStyle(Press())
                }
                .padding(.horizontal, 8).padding(.vertical, 8)
                GlidingLine(duration: p.duration).padding(.horizontal, 8).padding(.bottom, 2)
            }
            .background(th.artColor.opacity(0.95), in: RoundedRectangle(cornerRadius: 8))
            .frame(maxWidth: 460)
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
            .simultaneousGesture(DragGesture(minimumDistance: 12).onEnded { v in if v.translation.height < -24 && abs(v.translation.height) > abs(v.translation.width) { open() } })   // swipe up
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: Now playing

struct SpotifyPlayer: View {
    var onClose: (() -> Void)? = nil
    @ObservedObject var p = Player.shared
    @ObservedObject var lib = Library.shared
    @ObservedObject var th = Theme.shared
    @Environment(\.dismiss) private var dismiss
    @LabState private var showQueue = false
    @LabState private var editingQueue = false
    @LabState private var sheetFor: Track?
    @LabState private var showLyrics = false
    @LabState private var pinned = false      // scrolled past the controls: a slim bar with the song stays at the top
    var body: some View {
        GeometryReader { g0 in
            // The Duo's outer screen keeps a system column (clock, battery, Dynamic Island) on the right. It grows and
            // shrinks, so nothing of ours goes in it.
            let inset = g0.safeAreaInsets.trailing
            let rail = onClose == nil && inset >= 40
            let w = g0.size.width
            let g = (size: CGSize(width: w, height: g0.size.height), _x: 0)
            // Short and wide (the Duo's outer screen or an iPhone on its side): artwork on the left, controls on the right.
            let side = g.size.height < 520 && w > g.size.height * 1.15 && !showLyrics && !showQueue && p.current != nil
            // In the card beside the page (the Duo open) nothing may touch the card's round edge or the lyrics card below.
            let panel = onClose != nil
            let art = max(80, min(w - 48, g.size.height * 0.45, g.size.height - (panel ? 398 : 360)))
            HStack(spacing: 0) {
            ScrollView(showLyrics || showQueue ? [] : .vertical, showsIndicators: false) {
            VStack(spacing: 0) {
            VStack(spacing: 0) {
                if !side { header(rail: rail) }

                if showLyrics {
                    LyricsView { showLyrics = false }
                } else if showQueue {
                    queue
                } else if side, let t = p.current {
                    HStack(spacing: 30) {
                        cover(t, min(g.size.height - 44, w * 0.42), video: CGSize(width: w * 0.46, height: g.size.height - 110))
                        VStack(spacing: 0) { header(rail: rail); Spacer(minLength: 0); controls(t); Spacer(minLength: 0) }
                    }
                } else if let t = p.current {
                    Spacer(minLength: 0)
                    cover(t, art, video: CGSize(width: min(w, 640) - (w < 430 ? 32 : 48), height: max(art, 160)))
                    Spacer(minLength: 0)
                    controls(t)
                    Spacer(minLength: panel ? 24 : 0)
                }
            }
            .frame(height: g.size.height - (panel ? 14 : 20))
            // Scroll down for lyrics, like Spotify
            if !showLyrics && !showQueue && p.current != nil {
                VStack(spacing: 14) {
                    SpLyricsCard { withAnimation { showLyrics = true } }
                    SpUpNextCard { withAnimation { showQueue = true } }
                }.padding(.top, 8).padding(.bottom, 40)
            }
            }
            .onGeometryChange(for: Bool.self) { $0.frame(in: .named("player")).minY < -(g.size.height * 0.8) } action: { v in
                withAnimation(.easeInOut(duration: 0.2)) { pinned = v }
            }
            // Pulling down closes the player only from the top of the page, never from the lyrics or the queue.
            .onGeometryChange(for: Bool.self) { $0.frame(in: .named("player")).minY > -4 } action: { PlayerDrag.shared.atTop = $0 }
            // The system already keeps the camera side clear; don't add our margin on top of it.
            .padding(.leading, g0.safeAreaInsets.leading >= 40 ? 4 : w < 430 ? 16 : 24).padding(.trailing, w < 430 ? 16 : side ? 32 : 24)
            .frame(maxWidth: side ? .infinity : 640).frame(maxWidth: .infinity)
            }
            .coordinateSpace(name: "player")
            }
            .overlay(alignment: .top) { if pinned, !showLyrics, !showQueue, let t = p.current { pinnedBar(t).transition(.opacity) } }
        }
        .onChange(of: showLyrics || showQueue, initial: true) { _, v in PlayerDrag.shared.inList = v }
        .background(LinearGradient(colors: showLyrics ? [th.lyricsColor, th.lyricsColor] : [th.artColor, Color(red: 0.07, green: 0.07, blue: 0.07)], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        .preferredColorScheme(.dark)
    }
    @ViewBuilder func cover(_ t: Track, _ size: CGFloat, video: CGSize) -> some View {
        if p.videoOn { VideoCover(t: t, width: video.width, maxHeight: video.height) }
        else { Artwork(url: t.art, size: size).clipShape(RoundedRectangle(cornerRadius: 8)).compositingGroup().shadow(color: .black.opacity(0.4), radius: 20, y: 8) }
    }
    /// Like Spotify: the arrow at the top left of the card, the three dots at the top right, what it's playing from between
    /// them. The touch areas are 44 pt, but the icons line up with the edges of everything below.
    @ViewBuilder func header(rail: Bool) -> some View {
        ZStack {
            VStack(spacing: 1) {
                if !rail { Text("PLAYING FROM ARTIST").font(.system(size: 10, weight: .semibold)).tracking(1).foregroundStyle(.white.opacity(0.8)) }
                Text((rail ? p.current?.album?.name : nil) ?? p.current?.artists.first?.name ?? "").font(rail ? .system(size: 16, weight: .bold) : .subheadline.weight(.bold)).lineLimit(1)
                    .onTapGesture { if let t = p.current { Nav.shared.openArtist(of: t) } }
            }
            .padding(.horizontal, 48)
            HStack {
                Button { if let onClose { onClose() } else { dismiss() } } label: {
                    Image(systemName: "chevron.down").font(.system(size: 21, weight: .semibold)).frame(width: 44, height: 44, alignment: .leading)
                }.buttonStyle(Press()).accessibilityLabel("Close")
                Spacer(minLength: 0)
                Button { sheetFor = p.current } label: {
                    Image(systemName: "ellipsis").font(.system(size: 21, weight: .bold)).frame(width: 44, height: 44, alignment: .trailing)
                }.buttonStyle(Press()).accessibilityLabel("More")
                    .trackSheet($sheetFor, beside: onClose != nil ? .leading : nil, onLyrics: { withAnimation { showLyrics = true } }, onQueue: { withAnimation { showQueue = true } })
            }
        }
        .foregroundStyle(.white).padding(.top, rail ? 14 : onClose != nil ? 20 : 8).padding(.bottom, 4)
        // On the Duo's outer screen the card is close to the edge: a little more room around the buttons.
        .padding(.horizontal, rail ? 8 : 0)
    }
    /// Title, seek bar and buttons.
    @ViewBuilder func controls(_ t: Track) -> some View {
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.title).font(.title2.bold()).lineLimit(1)
                            Text(t.artistLine).font(.body).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                                .onTapGesture { Nav.shared.openArtist(of: t) }
                        }
                        Spacer()
                        Button { lib.toggleLike(t) } label: {
                            Image(systemName: lib.isLiked(t) ? "checkmark.circle.fill" : "plus.circle").font(.system(size: 28))
                                .foregroundStyle(lib.isLiked(t) ? spGreen : .white)
                        }.buttonStyle(Press())
                    }.foregroundStyle(.white).padding(.top, 22)
                    // Thin seek bar with a dot
                    SpSeekBar(duration: p.duration).padding(.top, 14)
                    HStack {
                        Button { p.shuffle.toggle() } label: { Image(systemName: "shuffle").font(.system(size: 22)).foregroundStyle(p.shuffle ? spGreen : .white) }
                        Spacer()
                        Button { p.previous() } label: { Image(systemName: "backward.end.fill").font(.system(size: 30)) }
                        Spacer()
                        Button { p.toggle() } label: {
                            ZStack {
                                Circle().fill(.white).frame(width: 66, height: 66)
                                if p.loading { ProgressView().tint(.black) } else {
                                    Image(systemName: p.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 28)).foregroundStyle(.black).contentTransition(.symbolEffect(.replace))
                                }
                            }
                        }
                        Spacer()
                        Button { p.next() } label: { Image(systemName: "forward.end.fill").font(.system(size: 30)) }
                        Spacer()
                        Button { p.cycleRepeat() } label: { Image(systemName: p.repeatOne ? "repeat.1" : "repeat").font(.system(size: 22)).foregroundStyle(p.repeatOne || p.repeatAll ? spGreen : .white) }
                    }.buttonStyle(Press()).foregroundStyle(.white).padding(.top, 10)
                    HStack(spacing: 24) {
                        HStack(spacing: 18) { AirPlayButton().frame(width: 30, height: 30); DevicesButton() }
                        Spacer()
                        ShareLink(item: URL(string: "https://music.youtube.com/watch?v=\(t.id)")!) { Image(systemName: "square.and.arrow.up").font(.system(size: 18)) }
                        Button { withAnimation { showQueue = true } } label: { Image(systemName: "list.bullet").font(.system(size: 18)) }.buttonStyle(Press())
                    }.foregroundStyle(.white).padding(.top, 18)
    }
    func pinnedBar(_ t: Track) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(t.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(t.artistLine).font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
                Spacer(minLength: 8)
                LikeButton(t: t)
                Button { p.toggle() } label: {
                    Image(systemName: p.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 22)).frame(width: 40, height: 44).contentTransition(.symbolEffect(.replace))
                }.buttonStyle(Press())
            }.padding(.horizontal, 16)
            GlidingLine(duration: p.duration)
        }
        .foregroundStyle(.white).padding(.top, 14)
        .background(th.artColor.ignoresSafeArea(edges: .top))
    }
    var queue: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 16) {
                Text("Queue").font(.title3.bold())
                Spacer()
                if p.queue.count > 1 {
                    Button("Clear") { withAnimation { p.clearQueue() } }.font(.subheadline.weight(.semibold)).foregroundStyle(spGray)
                    Button(editingQueue ? "Done editing" : "Edit") { withAnimation { editingQueue.toggle() } }.font(.subheadline.weight(.semibold)).foregroundStyle(spGray)
                }
                Button("Done") { withAnimation { showQueue = false; editingQueue = false } }.font(.subheadline.weight(.bold)).foregroundStyle(.white)
            }
            List {
                ForEach(Array(p.queue.enumerated()), id: \.offset) { i, t in
                    HStack(spacing: 12) {
                        Artwork(url: t.thumb, size: 48).clipShape(RoundedRectangle(cornerRadius: 4))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.title).font(.subheadline.weight(.semibold)).foregroundStyle(i == p.index ? spGreen : .white).lineLimit(1)
                            Text(t.artistLine).font(.caption).foregroundStyle(spGray).lineLimit(1)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { if !editingQueue { p.jump(to: i) } }
                    .deleteDisabled(i == p.index)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0))
                }
                .onDelete { idx in idx.sorted(by: >).forEach(p.removeFromQueue) }
                .onMove { from, to in p.moveInQueue(from: from, to: to) }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, .constant(editingQueue ? .active : .inactive))
        }.foregroundStyle(.white)
    }
}


/// Your account's initial at the top left (like Spotify); tap it for your account.
struct SpProfileDot: View {
    @LabState private var show = false
    var body: some View {
        Button { show = true } label: { AccountAvatar(size: 32) }.buttonStyle(Press())
            .sheet(isPresented: $show) { AccountDetails() }
    }
}

/// "New release from <artist>" with the big release card, like Spotify's home.
struct SpotifyNewRelease: View {
    let a: AlbumItem
    func playAlbum() {
        Task { if let p = try? await Backend.shared.album(a.id) { let s = p.songs.filter(Kosher.shared.ok); if !s.isEmpty { Player.shared.play(s) } } }
    }
    var body: some View {
        let _ = Hints.note(a)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Artwork(url: a.thumb, size: 56, round: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("New release from").font(.subheadline).foregroundStyle(spGray)
                    Text(a.artists.first?.name ?? "").font(.title2.bold()).foregroundStyle(.white).lineLimit(1)
                }
            }.pageEdge()
            NavigationLink(value: Route.album(a.id)) {
                GeometryReader { g in
                    HStack(spacing: 0) {
                        Artwork(url: a.thumb, size: g.size.height)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(a.kind ?? "Album").font(.subheadline).foregroundStyle(spGray)
                            Text(a.title).font(.headline.bold()).foregroundStyle(.white).lineLimit(2)
                            Text(a.artists.map(\.name).joined(separator: ", ")).font(.subheadline).foregroundStyle(spGray).lineLimit(2)
                            Spacer()
                            HStack {
                                Spacer()
                                Button { playAlbum() } label: {
                                    Image(systemName: "play.fill").font(.title3).foregroundStyle(.black)
                                        .frame(width: 44, height: 44).background(.white, in: Circle())
                                }.buttonStyle(Press())
                            }
                        }.padding(14)
                    }
                }
                .frame(height: 170)
                .background(spCard, in: RoundedRectangle(cornerRadius: 8)).clipShape(RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(Press()).pageEdge()
        }
    }
}

/// Floating tab pill in Liquid Glass, like Spotify's on the Duo. Upright at the side on wide screens, lying along the
/// bottom on a normal iPhone; both behave the same: tap a tab, or hold (or slide) and the glass grows, shows the names
/// and a lens follows your finger.
struct SpotifyRail: View {
    @Binding var tab: AppTab
    var upright = true
    @LabState private var held = false
    @LabState private var finger: CGFloat = 0
    @LabState private var hold: Task<Void, Never>?
    let items: [(AppTab, String)] = [(.home, "Home"), (.search, "Search"), (.library, "Library")]
    // Upright sizes measured from Spotify on the Duo. "along" is the direction the tabs run, "thick" the other one.
    let restStep: CGFloat, heldStep: CGFloat, restThick: CGFloat, heldThick: CGFloat, lens: CGSize, dot: CGSize
    init(tab: Binding<AppTab>, upright: Bool = true) {
        _tab = tab; self.upright = upright
        restStep = upright ? 50 : 78; heldStep = upright ? 58 : 84
        restThick = upright ? 47 : 52; heldThick = upright ? 76 : 70
        lens = upright ? CGSize(width: 90, height: 85) : CGSize(width: 104, height: 84)
        dot = upright ? CGSize(width: 41, height: 54) : CGSize(width: 76, height: 46)
    }
    var step: CGFloat { held ? heldStep : restStep }
    var thick: CGFloat { held ? heldThick : restThick }
    var along: CGFloat { step * CGFloat(items.count) + 8 }
    var slot: CGFloat { upright ? 90 : 88 }      // room for the lens
    var sel: Int? { items.firstIndex { $0.0 == tab } }
    func index(_ a: CGFloat) -> Int { max(0, min(items.count - 1, Int(a / step))) }
    var under: Int? { held ? index(finger) : sel }
    var lensCenter: CGFloat {
        held ? min(max(step / 2, finger), step * (CGFloat(items.count) - 0.5)) : step * (CGFloat(sel ?? 0) + 0.5)
    }
    func size(_ a: CGFloat, _ t: CGFloat) -> CGSize { upright ? CGSize(width: t, height: a) : CGSize(width: a, height: t) }
    func move(_ a: CGFloat) -> CGSize { upright ? CGSize(width: 0, height: a) : CGSize(width: a, height: 0) }

    var body: some View {
        let stack = upright ? AnyLayout(VStackLayout(spacing: 13)) : AnyLayout(HStackLayout(spacing: 12))
        stack {
            pill
            Button { if tab != .settings { Haptics.tab() }; withAnimation(.spring(response: 0.36, dampingFraction: 0.82)) { tab = .settings } } label: {
                Image(systemName: tab == .settings ? "gearshape.fill" : "gearshape").font(.system(size: 20)).foregroundStyle(.white)
                    .frame(width: restThick, height: restThick)
                    .modifier(Glass(shape: Circle()))
            }.buttonStyle(Press())
        }
    }
    var pill: some View {
        let box = size(along, slot), lensAlong = upright ? lens.height : lens.width, dotAlong = upright ? dot.height : dot.width
        return ZStack(alignment: upright ? .top : .leading) {
            // 1+2. pill and lens are ONE piece of real Liquid Glass (iOS 26): the lens grows out of the pill,
            // bends what's behind it and gets its rainbow edge from the system, like Spotify. Dark dot at rest.
            RailGlass(held: held, pill: size(along, thick), lens: lens, box: box, lensOffset: move(4 + lensCenter - lensAlong / 2), upright: upright)
            Capsule().fill(Color.black.opacity(0.55)).frame(width: dot.width, height: dot.height)
                .offset(move(4 + lensCenter - dotAlong / 2))
                .opacity(held || sel == nil ? 0 : 1)
            // 3. the icons, on top so the glass never bends them
            let row = upright ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
            row {
                ForEach(Array(items.enumerated()), id: \.offset) { i, it in
                    let on = i == under, cell = size(step, thick)
                    VStack(spacing: 3) {
                        SpTabIcon(tab: it.0, filled: on).frame(width: 22, height: 22)
                        if held { Text(it.1).font(.system(size: 13, weight: .semibold)).lineLimit(1).fixedSize().transition(.opacity.combined(with: .scale(scale: 0.8))) }
                    }
                    .foregroundStyle(.white)
                    .scaleEffect(held && on ? 1.12 : 1)
                    .frame(width: cell.width, height: cell.height)
                    .accessibilityElement(children: .ignore).accessibilityLabel(it.1).accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction { pick(it.0) }
                }
            }.padding(upright ? .top : .leading, 4)
        }
        .frame(width: box.width, height: box.height, alignment: upright ? .top : .leading)
        .padding(.vertical, upright ? 0 : -(slot - restThick) / 2)   // lying down, the grown glass may spill over, not push things
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { v in
                let a = (upright ? v.location.y : v.location.x) - 4
                if hold == nil && !held {
                    hold = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 130_000_000)
                        if !Task.isCancelled { grow(at: a) }
                    }
                }
                if !held && abs(upright ? v.translation.height : v.translation.width) > 6 { hold?.cancel(); grow(at: a) }
                if held {
                    if index(a) != index(finger) { Haptics.tab() }
                    finger = a
                }
            }
            .onEnded { v in
                hold?.cancel(); hold = nil
                pick(items[held ? index(finger) : index((upright ? v.location.y : v.location.x) - 4)].0)
            })
        .animation(.interactiveSpring(response: 0.2, dampingFraction: 0.72), value: finger)
    }
    private func grow(at a: CGFloat) {
        finger = sel.map { heldStep * (CGFloat($0) + 0.5) } ?? a * heldStep / restStep
        withAnimation(.spring(response: 0.32, dampingFraction: 0.62)) { held = true; RailState.shared.held = true }
    }
    private func pick(_ t: AppTab) {
        if t != tab { Haptics.tab() } else { Haptics.tab(); Nav.shared.again(t.rawValue) }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) { tab = t; held = false; RailState.shared.held = false }
    }
}

/// Spotify's own bottom bar, for normal iPhones (the Duo keeps the glass pill): icons with their names under them on
/// the dark fade, white for the page you're on, grey for the others. Settings sits where Spotify has "Create".
/// Tapping the page you're already on takes it back to the top, as before.
struct SpotifyTabBar: View {
    @Binding var tab: AppTab
    let items: [(AppTab, String)] = [(.home, "Home"), (.search, "Search"), (.library, "Your Library"), (.settings, "Settings")]
    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.0.rawValue) { t, name in
                Button {
                    Haptics.tab()
                    if t == tab { Nav.shared.again(t.rawValue) } else { tab = t }
                } label: {
                    VStack(spacing: 5) {
                        SpTabIcon(tab: t, filled: tab == t).frame(width: 24, height: 24)
                        Text(name).font(.system(size: 11, weight: tab == t ? .semibold : .medium)).lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .opacity(tab == t ? 1 : 0.62)
                    .frame(maxWidth: .infinity).padding(.vertical, 4).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8).padding(.top, 4)
    }
}

/// Lets the mini player move aside while the pill is held wide.
@MainActor final class RailState: ObservableObject {
    static let shared = RailState()
    @Published var held = false
}

/// The tab pill's glass. On iOS 26 the pill and the lens share a GlassEffectContainer, so the lens morphs out of the
/// pill and refracts the page behind it (the rainbow fringe and shimmer are the real glass reacting to what's under it).
struct RailGlass: View {
    let held: Bool; let pill: CGSize, lens: CGSize, box: CGSize, lensOffset: CGSize, upright: Bool
    var body: some View {
        if #available(iOS 26.0, *) { RailGlass26(held: held, pill: pill, lens: lens, box: box, lensOffset: lensOffset, upright: upright) }
        else {
            ZStack(alignment: upright ? .top : .leading) {
                Capsule().fill(.ultraThinMaterial).overlay(Capsule().stroke(.white.opacity(0.14), lineWidth: 0.7)).frame(width: pill.width, height: pill.height)
                if held {
                    RoundedRectangle(cornerRadius: 40, style: .continuous).fill(.white.opacity(0.14))
                        .overlay(RoundedRectangle(cornerRadius: 40, style: .continuous).stroke(.white.opacity(0.25), lineWidth: 0.7))
                        .frame(width: lens.width, height: lens.height).offset(lensOffset)
                }
            }.frame(width: box.width, height: box.height, alignment: upright ? .top : .leading)
        }
    }
}
@available(iOS 26.0, *)
struct RailGlass26: View {
    let held: Bool; let pill: CGSize, lens: CGSize, box: CGSize, lensOffset: CGSize, upright: Bool
    @Namespace private var ns
    var body: some View {
        GlassEffectContainer(spacing: 18) {
            ZStack(alignment: upright ? .top : .leading) {
                Color.clear.frame(width: pill.width, height: pill.height)
                    .glassEffect(held ? .clear : .regular, in: Capsule())
                    .glassEffectID("pill", in: ns)
                if held {
                    Color.clear.frame(width: lens.width, height: lens.height)
                        .glassEffect(.clear.interactive(), in: RoundedRectangle(cornerRadius: 40, style: .continuous))
                        .glassEffectID("lens", in: ns)
                        .offset(lensOffset)
                }
            }
            .frame(width: box.width, height: box.height, alignment: upright ? .top : .leading)
        }
    }
}

/// Tab icons drawn like Spotify's (its Library icon is two bars and a leaning book).
struct SpTabIcon: View {
    let tab: AppTab; let filled: Bool
    var body: some View {
        switch tab {
        case .library:
            Canvas { c, sz in
                let w = sz.width, h = sz.height, lw: CGFloat = 2.2
                var bars = Path()
                bars.move(to: CGPoint(x: w * 0.12, y: h * 0.1)); bars.addLine(to: CGPoint(x: w * 0.12, y: h * 0.92))
                bars.move(to: CGPoint(x: w * 0.36, y: h * 0.1)); bars.addLine(to: CGPoint(x: w * 0.36, y: h * 0.92))
                c.stroke(bars, with: .color(.white), style: StrokeStyle(lineWidth: lw, lineCap: .round))
                var book = Path()
                book.move(to: CGPoint(x: w * 0.56, y: h * 0.92)); book.addLine(to: CGPoint(x: w * 0.56, y: h * 0.1))
                book.addLine(to: CGPoint(x: w * 0.72, y: h * 0.1)); book.addLine(to: CGPoint(x: w * 0.92, y: h * 0.28))
                book.addLine(to: CGPoint(x: w * 0.92, y: h * 0.92)); book.closeSubpath()
                if filled { c.fill(book, with: .color(.white)) }
                c.stroke(book, with: .color(.white), style: StrokeStyle(lineWidth: lw, lineJoin: .round))
            }
        case .home: Image(systemName: filled ? "house.fill" : "house").font(.system(size: 21, weight: .semibold))
        case .search: Image(systemName: "magnifyingglass").font(.system(size: 21, weight: filled ? .bold : .medium))
        default: Image(systemName: filled ? "gearshape.fill" : "gearshape").font(.system(size: 21))
        }
    }
}

/// Liquid Glass on iOS 26+, frosted material before that.
struct Glass<S: Shape>: ViewModifier {
    let shape: S
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: shape)
        } else {
            content.background(.ultraThinMaterial, in: shape).overlay(shape.stroke(.white.opacity(0.12)))
        }
    }
}

/// Spotify-style Browse tiles shown on Search before typing.
struct SpotifyBrowse: View {
    @ObservedObject var k = Kosher.shared
    func art(_ i: Int) -> String? {
        guard let h = k.home else { return nil }
        let pics = h.quickPicks.map { Kosher.track($0).thumb } + h.latestReleases.map { Kosher.album($0).thumb }
        return pics.isEmpty ? nil : pics[(i * 3) % pics.count]
    }
    let colors: [Color] = [Color(red: 0.86, green: 0.15, blue: 0.53), Color(red: 0.12, green: 0.45, blue: 0.33), Color(red: 0.12, green: 0.2, blue: 0.4),
                           Color(red: 0.46, green: 0.11, blue: 0.86), Color(red: 0.86, green: 0.2, blue: 0.2), Color(red: 0.47, green: 0.47, blue: 0.47),
                           Color(red: 0.9, green: 0.45, blue: 0.1), Color(red: 0.05, green: 0.45, blue: 0.75)]
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Browse all").font(.system(size: 20, weight: .bold)).foregroundStyle(.white).padding(.top, 6)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
                ForEach(Array(KosherHomeFeed.themes.enumerated()), id: \.offset) { i, t in
                    NavigationLink(value: Route.theme(t.title, t.query)) {
                        ZStack(alignment: .topLeading) {
                            colors[i % colors.count]
                            Text(t.title).font(.headline.bold()).foregroundStyle(.white).padding(12)
                            Group {
                                if let a = art(i) { Artwork(url: a, size: 64).clipShape(RoundedRectangle(cornerRadius: 4)).shadow(radius: 4) }
                                else { Image(systemName: "music.note").font(.system(size: 44, weight: .bold)).foregroundStyle(.white.opacity(0.35)) }
                            }
                            .rotationEffect(.degrees(25)).offset(x: 14, y: 10)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        }
                        .frame(height: 96).clipShape(RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(Press())
                }
            }
        }.pageEdge()
    }
}


/// What plays next, under the lyrics.
struct SpUpNextCard: View {
    @ObservedObject var p = Player.shared
    let open: () -> Void
    var body: some View {
        if p.queue.indices.contains(p.index + 1), !p.shuffle {
            let t = p.queue[p.index + 1]
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Up next").font(.headline.bold()); Spacer()
                    Button("Open queue", action: open).font(.subheadline.weight(.semibold)).foregroundStyle(spGreen).buttonStyle(Press())
                }
                Button { p.next() } label: {
                    HStack(spacing: 12) {
                        Artwork(url: t.art, size: 52)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(t.title).font(.system(size: 16)).lineLimit(1)
                            Text(t.artistLine).font(.system(size: 13)).foregroundStyle(spGray).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }.buttonStyle(Press())
            }
            .foregroundStyle(.white).padding(16).background(spCard, in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

/// The lyrics card under the Spotify-style player: follows the song, tap to open full screen.
struct SpLyricsCard: View {
    @ObservedObject var p = Player.shared
    @ObservedObject var s = LyricsStore.shared
    @ObservedObject var th = Theme.shared
    @LabState private var line = 0
    let open: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Lyrics").font(.headline.bold())
                if let r = s.current { Text("· \(r.source)").font(.subheadline.weight(.semibold)).opacity(0.7).lineLimit(1) }
                Spacer()
                Image(systemName: "arrow.up.left.and.arrow.down.right").font(.subheadline.weight(.bold))
                    .frame(width: 32, height: 32).background(.black.opacity(0.25), in: Circle())
            }
            content
        }
        .foregroundStyle(.white)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(th.lyricsColor, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .onAppear { if let t = p.current { s.load(t) } }
        .onChange(of: p.current?.id) { _ in if let t = p.current { s.load(t) } }
    }
    @ViewBuilder var content: some View {
        if s.loading { ProgressView().tint(.white).frame(maxWidth: .infinity, minHeight: 120) }
        else if let r = s.current {      // the same lyrics as the big view and the name above
            if let syn = r.synced, case let lines = LRC.parse(syn), !lines.isEmpty {
                let cur = max(0, line)
                let lo = max(0, min(cur - 1, lines.count - 8))
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(lo..<min(lines.count, lo + 8), id: \.self) { i in
                        Text(lines[i].text.isEmpty ? "♪" : lines[i].text).font(.title3.bold())
                            .foregroundStyle(i <= cur ? Color.white : Color.black)
                            .multilineTextAlignment(.leading)
                    }
                }.animation(.easeInOut(duration: 0.3), value: cur)
                .onReceive(p.clock.$time) { t in let c = SyncedLyrics.line(lines, t + LyricsStore.shared.shift); if c != line { line = c } }
            } else {
                Text((r.plain ?? "").split(separator: "\n").prefix(8).joined(separator: "\n")).font(.title3.bold()).lineSpacing(6)
            }
        } else {
            Text("No lyrics for this song.").font(.subheadline).foregroundStyle(.white.opacity(0.75))
        }
    }
}


struct SpotifyLibrary: View {
    @ObservedObject var lib = Library.shared
    @LabState private var filter: Int?          // 0 playlists, 1 artists, 2 downloaded
    @LabState private var grid = true
    @LabState private var searching = false
    @LabState private var q = ""
    @LabState private var order = UserDefaults.standard.integer(forKey: "sort.library")   // 0 recents, 1 alphabetical, 2 creator
    static let orders = ["Recents", "Alphabetical", "Creator"]
    enum Entry: Identifiable { case liked, downloads, playlist(Playlist), artist(ArtistItem), album(AlbumItem)
        var id: String { switch self { case .liked: return "liked"; case .downloads: return "dl"; case let .playlist(p): return p.id; case let .artist(a): return a.id; case let .album(a): return "al-" + a.id } }
        var title: String { switch self { case .liked: return "Liked Songs"; case .downloads: return "Downloaded"; case let .playlist(p): return p.name; case let .artist(a): return a.name; case let .album(a): return a.title } }
    }
    /// Downloaded in full (the green arrow under its name, like Spotify).
    func downloaded(_ e: Entry) -> Bool {
        switch e {
        case .downloads: return true
        case let .album(a): return lib.isDownloaded(album: a.id)
        case .liked: return !lib.liked.isEmpty && lib.liked.allSatisfy(lib.isDownloaded)
        case let .playlist(p): return !p.tracks.isEmpty && p.tracks.allSatisfy(lib.isDownloaded)
        case .artist: return false
        }
    }
    var entries: [Entry] {
        var e: [Entry] = []
        if filter == nil || filter == 0 { e.append(.liked) }
        if filter == nil || filter == 2 { e.append(.downloads) }
        if filter == 2 { if downloaded(.liked) { e.append(.liked) }; e += lib.playlists.filter { downloaded(.playlist($0)) }.map { .playlist($0) } }
        if filter == nil || filter == 0 { e += lib.playlists.map { .playlist($0) } }
        if filter == nil || filter == 2 { e += lib.albums.map { .album($0) } + lib.partAlbums.map { .album($0.album) } }
        if filter == nil || filter == 1 { e += lib.followed.map { .artist($0) } }
        if order != 0 {
            // Liked Songs and Downloaded stay pinned on top, like Spotify.
            let pinned = e.filter { $0.id == "liked" || $0.id == "dl" }
            let rest = e.filter { p in !pinned.contains { $0.id == p.id } }
            let key: (Entry) -> String = order == 1 ? { $0.title } : { creator($0) + "\u{1}" + $0.title }
            e = pinned + rest.sorted { key($0).localizedStandardCompare(key($1)) == .orderedAscending }
        }
        return q.isEmpty ? e : e.filter { $0.title.localizedCaseInsensitiveContains(q) }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    SpProfileDot()
                    Text("Library").font(.title.bold())
                    Spacer()
                    Button { withAnimation { searching.toggle(); if !searching { q = "" } } } label: { Image(systemName: "magnifyingglass").font(.title2) }
                    Button { let p = lib.newPlaylist("My Playlist #\(lib.playlists.count + 1)"); Nav.shared.open(.playlist(p.id)) } label: { Image(systemName: "plus").font(.title2) }
                }.foregroundStyle(.white).pageEdge()
                if searching {
                    TextField("Search in Library", text: $q).textFieldStyle(.plain).padding(10)
                        .background(spCard, in: RoundedRectangle(cornerRadius: 6)).pageEdge()
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if filter != nil {
                            Button { withAnimation { filter = nil } } label: { Image(systemName: "xmark").font(.subheadline.bold()).frame(width: 34, height: 34).background(spCard, in: Circle()) }.buttonStyle(Press())
                        }
                        ForEach(Array(["Playlists", "Artists", "Downloaded"].enumerated()), id: \.offset) { i, t in
                            if filter == nil || filter == i {
                                Button { withAnimation { filter = filter == i ? nil : i } } label: {
                                    Text(t).font(.subheadline).padding(.horizontal, 14).padding(.vertical, 8)
                                        .background(filter == i ? spGreen : spCard, in: Capsule()).foregroundStyle(filter == i ? .black : .white)
                                }.buttonStyle(Press())
                            }
                        }
                    }.pageEdge()
                }.foregroundStyle(.white)
                HStack {
                    Menu {
                        Picker("Sort by", selection: Binding(get: { order }, set: { v in withAnimation { order = v }; UserDefaults.standard.set(v, forKey: "sort.library") })) {
                            ForEach(Array(Self.orders.enumerated()), id: \.offset) { i, t in Text(t).tag(i) }
                        }
                    } label: { Label(Self.orders[min(order, Self.orders.count - 1)], systemImage: "arrow.up.arrow.down").font(.subheadline) }
                    Spacer()
                    Button { withAnimation { grid.toggle() } } label: { Image(systemName: grid ? "list.bullet" : "square.grid.2x2") }
                }.foregroundStyle(.white).pageEdge()
                SpotifyImportRow().pageEdge()
                if grid {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 14, alignment: .top)], spacing: 18) {
                        ForEach(entries) { e in NavigationLink(value: route(e)) { cell(e, big: true) }.buttonStyle(Press()).holdPlaylist(own(e)) }
                    }.pageEdge()
                } else {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(entries) { e in NavigationLink(value: route(e)) { cell(e, big: false) }.buttonStyle(Press()).holdPlaylist(own(e)) }
                    }.pageEdge()
                }
            }.padding(.top, 14).padding(.bottom, 110).id("top")
        }
        .modifier(ToTop(tab: .library))
        .background(spBase)
        .toolbar(.hidden, for: .navigationBar)
    }
    func own(_ e: Entry) -> Playlist? { if case let .playlist(p) = e { p } else { nil } }
    func route(_ e: Entry) -> Route {
        switch e { case .liked: return .liked; case .downloads: return .downloads; case let .playlist(p): return .playlist(p.id); case let .artist(a): Hints.note(a); return .artist(a.id, a.name); case let .album(a): Hints.note(a); return .album(a.id) }
    }
    /// Who made it, for "Creator" order: your own playlists come first (empty), then artists and albums by artist name.
    func creator(_ e: Entry) -> String {
        switch e {
        case .liked, .downloads, .playlist: return ""
        case let .artist(a): return a.name
        case let .album(a): return a.artists.first?.name ?? ""
        }
    }
    func subtitle(_ e: Entry) -> String {
        switch e {
        case .liked: return "Playlist • \(lib.liked.count) songs"
        case .downloads: return "\(lib.downloads.count) songs"
        case let .playlist(p): return "Playlist • \(p.tracks.count) songs"
        case .artist: return "Artist"
        case let .album(a):
            let part = lib.partAlbums.first { $0.album.id == a.id }.map { "\($0.count) downloaded" }
            return (["Album"] + [a.artists.map(\.name).joined(separator: ", "), part ?? ""].filter { !$0.isEmpty }).joined(separator: " • ")
        }
    }
    @ViewBuilder func art(_ e: Entry, _ size: CGFloat) -> some View {
        switch e {
        case .liked:
            LinearGradient(colors: [Color(red: 0.27, green: 0.13, blue: 0.95), Color(red: 0.6, green: 0.75, blue: 0.95)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay(Image(systemName: "heart.fill").font(.system(size: size * 0.32)).foregroundStyle(.white)).frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: 4))
        case .downloads:
            LinearGradient(colors: [Color(red: 0.05, green: 0.45, blue: 0.3), spGreen], startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay(Image(systemName: "arrow.down.circle.fill").font(.system(size: size * 0.32)).foregroundStyle(.white)).frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: 4))
        case let .playlist(p):
            let arts = Array(p.tracks.map(\.thumb).prefix(4))
            if arts.count >= 4 {
                VStack(spacing: 0) {
                    HStack(spacing: 0) { Artwork(url: arts[0], size: size / 2); Artwork(url: arts[1], size: size / 2) }
                    HStack(spacing: 0) { Artwork(url: arts[2], size: size / 2); Artwork(url: arts[3], size: size / 2) }
                }.frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: 4))
            } else if let a = arts.first { Artwork(url: a, size: size).clipShape(RoundedRectangle(cornerRadius: 4)) }
            else { spCard.overlay(Image(systemName: "music.note").font(.system(size: size * 0.3)).foregroundStyle(spGray)).frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: 4)) }
        case let .artist(a): Artwork(url: a.thumb, size: size, round: true)
        case let .album(a): Artwork(url: a.thumb, size: size).clipShape(RoundedRectangle(cornerRadius: 4))
        }
    }
    var dlMark: some View { Image(systemName: "arrow.down.circle.fill").font(.system(size: 11)).foregroundStyle(spGreen) }
    @ViewBuilder func cell(_ e: Entry, big: Bool) -> some View {
        if big {
            GeometryReader { g in
                VStack(alignment: .leading, spacing: 6) {
                    art(e, g.size.width)
                    Text(e.title).font(.subheadline).foregroundStyle(.white).lineLimit(1)
                    HStack(spacing: 4) { if downloaded(e) { dlMark }; Text(subtitle(e)).font(.caption).foregroundStyle(spGray).lineLimit(1) }
                }
            }.aspectRatio(0.72, contentMode: .fit)
        } else {
            HStack(spacing: 12) {
                art(e, 64)
                VStack(alignment: .leading, spacing: 3) {
                    Text(e.title).font(.body).foregroundStyle(.white).lineLimit(1)
                    HStack(spacing: 4) { if downloaded(e) { dlMark }; Text(subtitle(e)).font(.caption).foregroundStyle(spGray).lineLimit(1) }
                }
                Spacer()
            }.contentShape(Rectangle())
        }
    }
}


struct SpChipLabel: View {
    let text: String; let on: Bool
    var body: some View {
        Text(text).font(.system(size: 13)).padding(.horizontal, 13).padding(.vertical, 7)
            .foregroundStyle(on ? .black : .white)
            .background { if on { Capsule().fill(spGreen) } }
            .modifier(Glass(shape: Capsule()))
    }
}


/// Spotify-style album page: colour from the cover fading to black, left-aligned details, green play.
struct SpotifyAlbum: View {
    let id: String
    var song: Track? = nil       // opened from a song: its album is looked up
    @ObservedObject var k = Kosher.shared
    @ObservedObject var lib = Library.shared
    @ObservedObject var now = NowID.shared
    @ObservedObject var dates = ReleaseDates.shared
    @LabState private var page: AlbumPage?
    @LabState private var pageId = ""
    @LabState private var failed = false
    @LabState private var tint = Color(red: 0.25, green: 0.25, blue: 0.25)
    @Environment(\.horizontalSizeClass) private var hsc
    /// A page already in memory.
    var ready: AlbumPage? { page ?? (song.map { Backend.shared.knownAlbum($0) } ?? id).flatMap { Backend.shared.cachedAlbum($0) } }
    /// Cover, name and artist from the tile you tapped, shown while the songs load (like Spotify).
    var known: AlbumPage? {
        if let t = song { return AlbumPage(title: t.album?.name ?? "", artists: t.artists, year: "", thumb: t.art, songs: []) }
        return Hints.albums[id].map { AlbumPage(title: $0.title, artists: $0.artists, year: $0.year ?? "", thumb: $0.thumb, songs: [], kind: $0.kind) }
    }
    var body: some View {
        ScrollView {
            if let p = ready { content(p) }
            else if let p = known { content(p, loading: true) }
            else if failed { retry.padding(.top, 80).frame(maxWidth: .infinity) }
            else { ProgressView().padding(.top, 120).frame(maxWidth: .infinity) }
        }
        .background(LinearGradient(colors: [tint, tint.opacity(0.5), spBase, spBase], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        .background(spBase)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .task { if let t = (ready ?? known)?.thumb { await colour(t) } }
        .task { await load() }
    }
    var retry: some View {
        VStack(spacing: 12) {
            Text("Couldn't load this album.").foregroundStyle(spGray)
            Button { Task { await load() } } label: { SpChipLabel(text: "Try again", on: false) }.buttonStyle(Press())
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
            Task { await dates.find(real, p) }
            if !hadCover { await colour(p.thumb) }
        } catch { if !Task.isCancelled { failed = true } }
    }
    @ViewBuilder func content(_ p: AlbumPage, loading: Bool = false) -> some View {
        let id = self.id.isEmpty ? pageId : self.id
        let item = AlbumItem(id: id, title: p.title, artists: p.artists, year: p.year, thumb: p.thumb, kind: p.kind)
        let songs = k.ok(item) ? p.songs.filter(k.ok) : []
        let artSize: CGFloat = hsc == .regular ? 300 : 250
        VStack(alignment: .leading, spacing: 14) {
            Artwork(url: p.thumb, size: artSize).clipShape(RoundedRectangle(cornerRadius: 4))
                .shadow(color: .black.opacity(0.55), radius: 22, y: 12)
                .frame(maxWidth: .infinity).padding(.top, 10)
            if p.title.isEmpty { RoundedRectangle(cornerRadius: 5).fill(.white.opacity(0.13)).frame(width: 200, height: 24).padding(.top, 12).padding(.bottom, 3) }
            else { Text(p.title).font(.system(size: 24, weight: .bold)).foregroundStyle(.white).padding(.top, 10) }
            if let a = p.artists.first {
                Button { if !a.id.isEmpty { Nav.shared.open(.artist(a.id, a.name)) } } label: {
                    HStack(spacing: 8) {
                        Artwork(url: p.thumb, size: 26, round: true)
                        Text(p.artists.map(\.name).joined(separator: ", ")).font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                    }
                }.buttonStyle(Press())
            }
            Text([p.label, dates.text(id, p)].filter { !$0.isEmpty }.joined(separator: " • ")).font(.system(size: 13)).foregroundStyle(spGray)
            HStack(spacing: 22) {
                Button { songs.forEach { if !lib.isLiked($0) { lib.toggleLike($0) } } } label: {
                    let all = !songs.isEmpty && songs.allSatisfy(lib.isLiked)
                    Image(systemName: all ? "checkmark.circle.fill" : "plus.circle").font(.system(size: 26)).foregroundStyle(all ? spGreen : spGray)
                }
                Button { lib.toggleDownload(album: item, songs: songs) } label: {
                    let on = lib.isDownloaded(album: id)
                    Image(systemName: on ? "arrow.down.circle.fill" : "arrow.down.circle").font(.system(size: 26)).foregroundStyle(on ? spGreen : spGray)
                }
                ShareLink(item: URL(string: "https://music.youtube.com/browse/\(id)")!) { Image(systemName: "square.and.arrow.up").font(.system(size: 22)).foregroundStyle(spGray) }
                Spacer()
                Button { Player.shared.shuffle = true; Player.shared.play(songs.shuffled()) } label: {
                    Image(systemName: "shuffle").font(.system(size: 24)).foregroundStyle(Player.shared.shuffle ? spGreen : spGray)
                }
                Button { Player.shared.shuffle = false; Player.shared.play(songs) } label: {
                    Image(systemName: "play.fill").font(.system(size: 22)).foregroundStyle(.black)
                        .frame(width: 54, height: 54).background(spGreen, in: Circle())
                }
            }.buttonStyle(Press()).disabled(songs.isEmpty)
            LazyVStack(alignment: .leading, spacing: 18) {
                ForEach(Array(songs.enumerated()), id: \.offset) { i, t in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(t.title).font(.system(size: 16)).foregroundStyle(now.playing(t.id) ? spGreen : .white).lineLimit(1)
                            Text(t.artistLine).font(.system(size: 13)).foregroundStyle(spGray).lineLimit(1)
                        }
                        Spacer()
                        Menu { TrackMenu(t: t) } label: { Image(systemName: "ellipsis").foregroundStyle(spGray).padding(8) }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { Player.shared.play(songs, at: i) }
                }
                if loading { if failed { retry.frame(maxWidth: .infinity).padding(.top, 20) } else { SkeletonRows() } }
                else if songs.isEmpty { Text("No kosher songs on this album.").foregroundStyle(spGray) }
            }.padding(.top, 8)
        }
        .pageEdge().padding(.bottom, 120)
        .frame(maxWidth: 720).frame(maxWidth: .infinity)
    }
}


// MARK: - Spotify-style list pages (Liked Songs, Downloaded, Recents, playlists, Home categories)

struct SpotifySongList: View {
    let songs: [Track]
    var playlist: Playlist? = nil
    /// While set, tapping a row ticks it instead of playing it.
    var picked: Binding<Set<String>>? = nil
    @ObservedObject var now = NowID.shared
    @ObservedObject var lib = Library.shared
    var body: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            ForEach(Array(songs.enumerated()), id: \.offset) { i, t in
                HStack(spacing: 12) {
                    if let picked {
                        let on = picked.wrappedValue.contains(t.id)
                        Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 22))
                            .foregroundStyle(on ? spGreen : spGray).transition(.move(edge: .leading).combined(with: .opacity))
                    }
                    Artwork(url: t.art, size: 48).clipShape(RoundedRectangle(cornerRadius: 3))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(t.title).font(.system(size: 16)).foregroundStyle(now.playing(t.id) ? spGreen : .white).lineLimit(1)
                        HStack(spacing: 4) {
                            if lib.isDownloaded(t) { Image(systemName: "arrow.down.circle.fill").font(.system(size: 11)).foregroundStyle(spGreen) }
                            Text(t.artistLine).font(.system(size: 13)).foregroundStyle(spGray).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    if picked != nil {
                        EmptyView()
                    } else if let p = playlist {
                        Menu {
                            TrackMenu(t: t)
                            Button(role: .destructive) { lib.remove(t, from: p) } label: { Label("Remove from this playlist", systemImage: "minus.circle") }
                        } label: { Image(systemName: "ellipsis").foregroundStyle(spGray).frame(width: 36, height: 36) }
                    } else {
                        MoreButton(t: t)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    if let picked {
                        if picked.wrappedValue.contains(t.id) { picked.wrappedValue.remove(t.id) } else { picked.wrappedValue.insert(t.id) }
                        Haptics.tab()
                    } else { Player.shared.play(songs, at: i) }
                }
            }
        }
    }
}

/// The "…" on a song row.
struct MoreButton: View {
    let t: Track
    @LabState private var item: Track?
    @Environment(\.pageEdge) private var edge
    var body: some View {
        Button { item = t } label: { Image(systemName: "ellipsis").foregroundStyle(spGray).frame(width: 36, height: 36).contentShape(Rectangle()) }.buttonStyle(Press())
            .trackSheet($item, beside: edge > 16 ? .trailing : nil)   // these buttons sit on the right, so the menu opens to their left
    }
}

/// How a song list is ordered. Each page remembers its own choice.
enum SongSort: String, CaseIterable {
    case added, title, artist, album
    var label: String { switch self { case .added: return "Recently added"; case .title: return "Title"; case .artist: return "Artist"; case .album: return "Album" } }
    func apply(_ songs: [Track]) -> [Track] {
        let key: (Track) -> String
        switch self {
        case .added: return songs
        case .title: key = { $0.title }
        case .artist: key = { $0.artistLine }
        case .album: key = { $0.album?.name ?? "" }
        }
        // Ties keep the list's own order (so an album's songs stay in track order).
        return songs.enumerated().sorted { x, y in
            let r = key(x.element).localizedStandardCompare(key(y.element))
            return r == .orderedSame ? x.offset < y.offset : r == .orderedAscending
        }.map(\.element)
    }
}

/// Header + actions shared by the list pages.
struct SpotifyListShell<Art: View>: View {
    let title: String; let subtitle: String; let tint: Color; let songs: [Track]
    var playlist: Playlist? = nil
    var extra: AnyView? = nil
    /// Set to let the page be sorted; the choice is saved under this name.
    var sortKey: String? = nil
    /// Set to let several songs be picked and taken off the page at once.
    var removal: (label: String, run: @MainActor ([Track]) -> Void)? = nil
    @ViewBuilder let art: () -> Art
    @ObservedObject var lib = Library.shared
    @Environment(\.horizontalSizeClass) private var hsc
    @LabState private var sortChoice: SongSort?
    @LabState private var picked: Set<String>?
    @LabState private var confirming = false
    var sort: SongSort {
        sortChoice ?? sortKey.flatMap { UserDefaults.standard.string(forKey: "sort." + $0) }.flatMap(SongSort.init) ?? .added
    }
    var shown: [Track] { sort.apply(songs) }
    var body: some View {
        let shown = shown
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                art().frame(width: hsc == .regular ? 240 : 210, height: hsc == .regular ? 240 : 210)
                    .clipShape(RoundedRectangle(cornerRadius: 4)).shadow(color: .black.opacity(0.5), radius: 20, y: 10)
                    .frame(maxWidth: .infinity).padding(.top, 14)
                Text(title).font(.system(size: 24, weight: .bold)).foregroundStyle(.white).padding(.top, 8)
                Text(subtitle).font(.system(size: 13)).foregroundStyle(spGray)
                HStack(spacing: 22) {
                    Button { songs.forEach(lib.download) } label: {
                        let all = !songs.isEmpty && songs.allSatisfy(lib.isDownloaded)
                        Image(systemName: all ? "arrow.down.circle.fill" : "arrow.down.circle").font(.system(size: 26)).foregroundStyle(all ? spGreen : spGray)
                    }
                    if let extra { extra }
                    if let key = sortKey {
                        Menu {
                            Picker("Sort by", selection: Binding(get: { sort }, set: { v in
                                withAnimation(.easeOut(duration: 0.2)) { sortChoice = v }
                                UserDefaults.standard.set(v.rawValue, forKey: "sort." + key)
                            })) {
                                ForEach(SongSort.allCases, id: \.self) { Text($0.label).tag($0) }
                            }
                        } label: { Image(systemName: "arrow.up.arrow.down").font(.system(size: 22)).foregroundStyle(sort == .added ? spGray : spGreen).frame(width: 30, height: 30) }
                    }
                    Spacer()
                    Button { Player.shared.shuffle = true; Player.shared.play(songs.shuffled()) } label: {
                        Image(systemName: "shuffle").font(.system(size: 24)).foregroundStyle(Player.shared.shuffle ? spGreen : spGray)
                    }
                    Button { Player.shared.shuffle = false; Player.shared.play(shown) } label: {
                        Image(systemName: "play.fill").font(.system(size: 22)).foregroundStyle(.black)
                            .frame(width: 54, height: 54).background(spGreen, in: Circle())
                    }
                }.buttonStyle(Press()).disabled(songs.isEmpty)
                SpotifySongList(songs: shown, playlist: playlist, picked: picked == nil ? nil : Binding(get: { picked ?? [] }, set: { picked = $0 })).padding(.top, 6)
                if songs.isEmpty { Text("Nothing here yet.").foregroundStyle(spGray).padding(.top, 20) }
            }
            .pageEdge().padding(.bottom, 120)
            .frame(maxWidth: 720).frame(maxWidth: .infinity)
        }
        .background(LinearGradient(colors: [tint, tint.opacity(0.45), spBase, spBase], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        .background(spBase)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if removal != nil, !songs.isEmpty {
                    if let sel = picked {
                        Button(sel.count == songs.count ? "None" : "All") { picked = sel.count == songs.count ? [] : Set(songs.map(\.id)) }
                        Button(role: .destructive) { confirming = true } label: { Image(systemName: "trash") }
                            .tint(.red).disabled(sel.isEmpty)
                        Button("Done") { withAnimation { picked = nil } }.bold()
                    } else {
                        Button("Select") { withAnimation { picked = [] } }
                    }
                }
            }
        }
        .confirmationDialog(removalTitle, isPresented: $confirming, titleVisibility: .visible) {
            if let removal, let sel = picked {
                Button(removal.label, role: .destructive) {
                    removal.run(songs.filter { sel.contains($0.id) })
                    withAnimation { picked = nil }
                }
            }
        }
        .onChange(of: songs.count) { if songs.isEmpty { picked = nil } }
    }
    var removalTitle: String {
        let n = picked?.count ?? 0
        return n == 1 ? "1 song selected" : "\(n) songs selected"
    }
}

struct SpotifyListPage: View {
    enum Kind { case liked, downloads, recent }
    let kind: Kind
    @ObservedObject var lib = Library.shared
    var body: some View {
        let songs = kind == .liked ? lib.liked : kind == .downloads ? lib.downloads : lib.recent
        let title = kind == .liked ? "Liked Songs" : kind == .downloads ? "Downloaded" : "Recently played"
        let tint = kind == .liked ? Color(red: 0.3, green: 0.2, blue: 0.75) : kind == .downloads ? Color(red: 0.05, green: 0.4, blue: 0.25) : Color(red: 0.3, green: 0.3, blue: 0.33)
        let removal: (label: String, run: @MainActor ([Track]) -> Void)? = switch kind {
            case .liked: ("Remove from Liked Songs", { lib.unlike($0) })
            case .downloads: ("Remove downloads", { lib.removeDownloads($0) })
            case .recent: nil
        }
        SpotifyListShell(title: title, subtitle: "\(songs.count) songs", tint: tint, songs: songs,
                         sortKey: kind == .recent ? nil : kind == .liked ? "liked" : "downloads", removal: removal) {
            switch kind {
            case .liked: LinearGradient(colors: [Color(red: 0.27, green: 0.13, blue: 0.95), Color(red: 0.6, green: 0.75, blue: 0.95)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay(Image(systemName: "heart.fill").font(.system(size: 70)).foregroundStyle(.white))
            case .downloads: LinearGradient(colors: [Color(red: 0.05, green: 0.45, blue: 0.3), spGreen], startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay(Image(systemName: "arrow.down.circle.fill").font(.system(size: 70)).foregroundStyle(.white))
            case .recent: LinearGradient(colors: [Color(red: 0.35, green: 0.35, blue: 0.4), Color(red: 0.15, green: 0.15, blue: 0.18)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay(Image(systemName: "clock.arrow.circlepath").font(.system(size: 64)).foregroundStyle(.white))
            }
        }
    }
}

struct SpotifyPlaylistPage: View {
    let id: String
    @ObservedObject var lib = Library.shared
    @LabState private var asking = false
    @LabState private var adding = false
    @LabState private var renaming = false
    @LabState private var newName = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        if let p = lib.playlists.first(where: { $0.id == id }) {
            SpotifyListShell(title: p.name, subtitle: "Playlist • \(p.tracks.count) songs", tint: Color(red: 0.32, green: 0.3, blue: 0.36), songs: p.tracks, playlist: p,
                             extra: AnyView(HStack(spacing: 22) {
                                Button { adding = true } label: { Image(systemName: "plus.circle").font(.system(size: 26)).foregroundStyle(spGray) }
                                Menu {
                                    Button { newName = p.name; renaming = true } label: { Label("Rename", systemImage: "pencil") }
                                    if !SpotifyImport.shared.missing(from: p.id).isEmpty { Button { asking = true } label: { Label("What's missing from Spotify", systemImage: "questionmark.circle") } }
                                    Button(role: .destructive) { lib.deletePlaylist(p); dismiss() } label: { Label("Delete playlist", systemImage: "trash") }
                                } label: { Image(systemName: "ellipsis").font(.system(size: 22)).foregroundStyle(spGray).frame(width: 30, height: 30) }
                             }),
                             sortKey: "playlist." + p.id, removal: ("Remove from this playlist", { lib.remove($0, from: p) })) {
                let arts = Array(p.tracks.map(\.thumb).prefix(4))
                if arts.count >= 4 {
                    VStack(spacing: 0) {
                        HStack(spacing: 0) { Artwork(url: arts[0], size: 105); Artwork(url: arts[1], size: 105) }
                        HStack(spacing: 0) { Artwork(url: arts[2], size: 105); Artwork(url: arts[3], size: 105) }
                    }.scaleEffect(1.15)
                } else if let a = arts.first { Artwork(url: a, size: 240) }
                else { spCard.overlay(Image(systemName: "music.note").font(.system(size: 60)).foregroundStyle(spGray)) }
            }
            .sheet(isPresented: $adding) { AddSongsSheet(playlistId: p.id) }
            .sheet(isPresented: $asking) { NavigationStack { SpotifyMissingView(id: p.id, name: p.name) }.preferredColorScheme(.dark) }
            .alert("Rename playlist", isPresented: $renaming) {
                TextField("Name", text: $newName)
                Button("Save") { if let i = lib.playlists.firstIndex(where: { $0.id == id }), !newName.isEmpty { lib.playlists[i].name = newName } }
                Button("Cancel", role: .cancel) {}
            }
        }
    }
}

struct SpotifyThemePage: View {
    let title: String; let query: String
    @LabState private var songs: [Track] = []
    @LabState private var loaded = false
    @LabState private var tint = Color(red: 0.3, green: 0.3, blue: 0.33)
    var body: some View {
        SpotifyListShell(title: title, subtitle: loaded ? "\(songs.count) songs" : "Loading…", tint: tint, songs: songs) {
            if let a = songs.first?.thumb { Artwork(url: a, size: 240) } else { spCard }
        }
        .task {
            guard !loaded else { return }
            await loadThemeSongs(title: title, query: query) { more in withAnimation(.easeOut(duration: 0.25)) { songs += more } }
            loaded = true
            Backend.shared.prepare(songs)
            if let a = songs.first?.thumb, let c = await Theme.shared.deepColor(a) { withAnimation { tint = c } }
        }
    }
}


/// A category page's songs: all of the category's searches at once (the same ones as the Home chips), through the kosher
/// filter, no repeats, handed over as each search comes back. One search alone left some categories with 2 songs.
@MainActor func loadThemeSongs(title: String, query: String, _ add: @escaping ([Track]) -> Void) async {
    let queries = SpotifyHome.chipQueries[title] ?? [query, query + " songs", query + " music"]
    var seen = Set<String>()
    await withTaskGroup(of: SearchResults.self) { g in
        for q in queries { g.addTask { @MainActor in (try? await Backend.shared.search(q, "song")) ?? SearchResults() } }
        for await r in g {
            let more = Kosher.shared.filter(r).songs.filter { seen.insert($0.id).inserted }
            if !more.isEmpty { add(more) }
        }
    }
}

/// Opens the single/album page a song belongs to, at once; the page finds the album itself. Music videos play in the player card.
@MainActor func openAlbum(_ t: Track, orElse: @escaping () -> Void) {
    if t.videoType == "video" { Player.shared.watch(t) } else { Nav.shared.open(.songAlbum(t)) }
}
