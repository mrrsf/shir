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
    @LabState private var chip: Int?
    @LabState private var chipSongs: [Track] = []
    @LabState private var chipAlbums: [AlbumItem] = []
    @LabState private var chipBusy = false
    @LabState private var sub = 0     // 0 all, 1 songs, 2 albums
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Profile dot + filter chips
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        SpProfileDot()
                        Button { withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { chip = nil } } label: { SpChipLabel(text: "All", on: chip == nil) }.buttonStyle(.plain)
                        ForEach(Array(KosherHomeFeed.themes.enumerated()), id: \.offset) { i, t in
                            if chip == i {
                                // Spotify-style: the picked chip grows attached sub-filters
                                HStack(spacing: 0) {
                                    Button { pick(i, t.query) } label: {
                                        Text(t.title).font(.system(size: 14)).padding(.horizontal, 14).padding(.vertical, 7)
                                            .background(spGreen, in: Capsule()).foregroundStyle(.black)
                                    }.buttonStyle(.plain)
                                    ForEach(Array(["Songs", "Albums"].enumerated()), id: \.offset) { j, label in
                                        Button { withAnimation { sub = sub == j + 1 ? 0 : j + 1 } } label: {
                                            Text(label).font(.system(size: 14)).padding(.horizontal, 12).padding(.vertical, 7)
                                                .background(sub == j + 1 ? Color.white.opacity(0.25) : .clear, in: Capsule())
                                                .foregroundStyle(.white)
                                        }.buttonStyle(.plain)
                                    }
                                }
                                .modifier(Glass(shape: Capsule()))
                                .transition(.scale(scale: 0.9).combined(with: .opacity))
                            } else if chip == nil {
                                Button { pick(i, t.query) } label: { SpChipLabel(text: t.title, on: false) }.buttonStyle(.plain)
                            }
                        }
                    }.padding(.horizontal, 16).padding(.vertical, 4)
                }
                .padding(.top, 10).padding(.bottom, -8)
                if chip != nil {
                    if chipBusy { ProgressView().frame(maxWidth: .infinity).padding(.top, 40) }
                    if !chipAlbums.isEmpty && sub != 1 { SpShelf(title: "Albums") { ForEach(chipAlbums) { SpAlbumCard(a: $0) } } }
                    if !chipSongs.isEmpty && sub != 2 {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Songs").font(.title2.bold()).foregroundStyle(.white)
                            ForEach(Array(chipSongs.enumerated()), id: \.offset) { i, t in TrackRow(t: t, list: chipSongs, i: i).id(t.id) }
                        }.padding(.horizontal, 16)
                    }
                } else if let h = k.home {
                    // 2-column grid of recent / speed dial items
                    let tiles = Array(h.speedDial.filter(k.okItem).prefix(8))
                    if !tiles.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 165), spacing: 8)], spacing: 8) {
                            ForEach(tiles, id: \.id) { SpotifyTile(item: $0) }
                        }.padding(.horizontal, 16)
                    }
                    let picks = h.quickPicks.filter(k.okSong).map(Kosher.track)
                    if !lib.recent.isEmpty {
                        let list = Array(lib.recent.prefix(15))
                        SpShelf(title: "Jump back in") { ForEach(Array(list.enumerated()), id: \.offset) { i, t in SpSongCard(t: t, list: list, i: i) } }
                    }
                    if let a = h.latestReleases.filter(k.okAlbum).map(Kosher.album).first { SpotifyNewRelease(a: a) }
                    else if let first = picks.first { SpotifyFeature(t: first, list: picks) }
                    if !h.latestReleases.isEmpty { SpShelf(title: "New releases for you") { ForEach(h.latestReleases.filter(k.okAlbum).map(Kosher.album)) { SpAlbumCard(a: $0) } } }
                    if picks.count > 1 { SpShelf(title: "Made for you") { ForEach(Array(picks.prefix(15).enumerated()), id: \.offset) { i, t in SpSongCard(t: t, list: picks, i: i) } } }
                    if !h.topSongs.isEmpty {
                        let list = h.topSongs.filter(k.okSong).map(Kosher.track)
                        SpShelf(title: "Top songs") { ForEach(Array(list.enumerated()), id: \.offset) { i, t in SpSongCard(t: t, list: list, i: i) } }
                    }
                    if !h.featuredAlbums.isEmpty { SpShelf(title: "Popular albums") { ForEach(h.featuredAlbums.filter(k.okAlbum).map(Kosher.album)) { SpAlbumCard(a: $0) } } }
                    ForEach(Array(h.mixes.enumerated()), id: \.offset) { _, m in
                        let list = m.songs.filter(k.okSong).map(Kosher.track)
                        SpShelf(title: m.title) { ForEach(Array(list.enumerated()), id: \.offset) { i, t in SpSongCard(t: t, list: list, i: i) } }
                    }
                    ForEach(Array(h.sections.enumerated()), id: \.offset) { _, s in
                        let songs = s.items.filter(k.okItem).compactMap { if case let .song(x) = $0 { return Kosher.track(x) } else { return nil } }
                        SpShelf(title: s.title) {
                            ForEach(s.items.filter(k.okItem), id: \.id) { item in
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
            }.padding(.vertical, 8).padding(.bottom, 100)
        }
        .refreshable { await k.refreshNow() }
        .background(spBase)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { if k.home == nil { k.loadHome() }; if k.pendingHome != nil { k.applyPending() }; if let h = k.home { Backend.shared.prepare(h.quickPicks.filter(k.okSong).map(Kosher.track)) } }
    }
    func pick(_ i: Int, _ q: String) {
        if chip == i { withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { chip = nil }; return }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { chip = i }; sub = 0; chipSongs = []; chipAlbums = []; chipBusy = true
        Task {
            let r = (try? await Backend.shared.search(q, nil)) ?? SearchResults()
            guard chip == i else { return }
            let more = (try? await Backend.shared.search(q, "song")) ?? SearchResults()
            var seen = Set<String>()
            chipSongs = (r.songs + more.songs).filter { k.ok($0) && seen.insert($0.id).inserted }
            chipAlbums = r.albums.filter(k.ok)
            chipBusy = false
            Backend.shared.prepare(chipSongs)
        }
    }
    func spChip(_ t: String, _ i: Int) -> some View {
        Button { chip = i } label: {
            Text(t).font(.subheadline).padding(.horizontal, 14).padding(.vertical, 8)
                .background(chip == i ? spGreen : spCard, in: Capsule())
                .foregroundStyle(chip == i ? .black : .white)
        }.buttonStyle(.plain)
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
        case let .song(s): Button {
            Task {
                if let id = try? await Backend.shared.call("songAlbum", [s.id], as: String?.self), !id.isEmpty { Nav.shared.open(.album(id)) }
                else { Player.shared.play(Kosher.track(s)) }
            }
        } label: { label }.buttonStyle(.plain)
        case let .album(a): NavigationLink(value: Route.album(a.id)) { label }.buttonStyle(.plain)
        case let .artist(a): NavigationLink(value: Route.artist(a.id, a.title)) { label }.buttonStyle(.plain)
        }
    }
}

/// "New release from …"-style feature card.
struct SpotifyFeature: View {
    let t: Track; let list: [Track]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Picked for you").font(.subheadline).foregroundStyle(spGray).padding(.horizontal, 16)
            Text(t.artistLine).font(.title2.bold()).foregroundStyle(.white).lineLimit(1).padding(.horizontal, 16)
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
                            }.buttonStyle(.plain)
                            Spacer()
                            Image(systemName: "play.fill").font(.title3).foregroundStyle(.black)
                                .frame(width: 44, height: 44).background(.white, in: Circle())
                        }
                    }.padding(14)
                }
                .frame(height: 150)
                .background(spCard, in: RoundedRectangle(cornerRadius: 8)).clipShape(RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(.plain).padding(.horizontal, 16)
        }
    }
}

struct SpShelf<Content: View>: View {
    let title: String; @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 20, weight: .bold)).foregroundStyle(.white).padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) { LazyHStack(alignment: .top, spacing: 14) { content }.padding(.horizontal, 16) }
        }
    }
}
struct SpSongCard: View {
    let t: Track; let list: [Track]; let i: Int
    var body: some View {
        Button { Player.shared.play(list, at: i) } label: {
            VStack(alignment: .leading, spacing: 3) {
                Artwork(url: t.thumb, size: 140).clipShape(RoundedRectangle(cornerRadius: 4))
                Text(t.videoType == "video" ? "Music video" : "Song").font(.system(size: 12)).foregroundStyle(spGray).padding(.top, 6)
                Text(t.title).font(.system(size: 13, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                Text(t.artistLine).font(.system(size: 13)).foregroundStyle(spGray).lineLimit(2)
            }.frame(width: 140, alignment: .leading)
        }.buttonStyle(.plain)
    }
}
struct SpAlbumCard: View {
    let a: AlbumItem
    var body: some View {
        NavigationLink(value: Route.album(a.id)) {
            VStack(alignment: .leading, spacing: 3) {
                Artwork(url: a.thumb, size: 140).clipShape(RoundedRectangle(cornerRadius: 4))
                Text(a.kind ?? "Album").font(.system(size: 12)).foregroundStyle(spGray).padding(.top, 6)
                Text(a.title).font(.system(size: 13, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                Text(a.artists.map(\.name).joined(separator: ", ")).font(.system(size: 13)).foregroundStyle(spGray).lineLimit(2)
            }.frame(width: 140, alignment: .leading)
        }.buttonStyle(.plain)
    }
}
struct SpArtistCard: View {
    let a: ArtistItem
    var body: some View {
        NavigationLink(value: Route.artist(a.id, a.name)) {
            VStack(spacing: 8) {
                Artwork(url: a.thumb, size: 150, round: true)
                Text(a.name).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                Text("Artist").font(.caption).foregroundStyle(spGray)
            }.frame(width: 150)
        }.buttonStyle(.plain)
    }
}

// MARK: Bottom bar + mini player

struct SpotifyNavBar: View {
    @Binding var tab: AppTab
    @Namespace private var ns
    @LabState private var barW: CGFloat = 300
    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases, id: \.rawValue) { t in
                Button { if t == tab { Nav.shared.paths[t.rawValue] = [] } else { Haptics.tab() }; withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) { tab = t } } label: {
                    VStack(spacing: 3) {
                        Image(systemName: icon(t, tab == t)).font(.system(size: 20, weight: tab == t ? .bold : .regular))
                        Text(label(t)).font(.system(size: 10, weight: .medium)).lineLimit(1)
                    }
                    .foregroundStyle(tab == t ? Color.white : spGray)
                    .frame(maxWidth: .infinity).padding(.vertical, 7)
                    .background { if tab == t { Capsule().fill(.white.opacity(0.14)).matchedGeometryEffect(id: "sel", in: ns) } }
                    .contentShape(Capsule())
                }.buttonStyle(.plain)
            }
        }
        .padding(5)
        .background(GeometryReader { g in Color.clear.onAppear { barW = g.size.width }.onChange(of: g.size.width) { _, w in barW = w } })
        .simultaneousGesture(DragGesture(minimumDistance: 8)
            .onChanged { v in
                let n = AppTab.allCases.count, i = Int(v.location.x / max(1, barW) * CGFloat(n))
                let t = AppTab.allCases[max(0, min(n - 1, i))]
                if tab != t { withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { tab = t } }
            })
        .modifier(Glass(shape: Capsule()))
        .padding(.horizontal, 14).padding(.bottom, 2)
    }
    func icon(_ t: AppTab, _ on: Bool) -> String {
        switch t {
        case .home: return on ? "house.fill" : "house"
        case .search: return "magnifyingglass"
        case .library: return "books.vertical" + (on ? ".fill" : "")
        case .settings: return on ? "gearshape.fill" : "gearshape"
        }
    }
    func label(_ t: AppTab) -> String { t == .library ? "Your Library" : t.title }
}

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
                    }.buttonStyle(.plain)
                    Button { p.toggle() } label: {
                        Image(systemName: p.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 24)).foregroundStyle(.white).frame(width: 40, height: 40)
                    }.buttonStyle(.plain)
                }
                .padding(.horizontal, 8).padding(.vertical, 8)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.25))
                        Capsule().fill(.white).frame(width: g.size.width * CGFloat(p.duration > 0 ? min(1, p.time / p.duration) : 0))
                    }
                }.frame(height: 2).padding(.horizontal, 8).padding(.bottom, 2)
            }
            .background(th.artColor.opacity(0.95), in: RoundedRectangle(cornerRadius: 8))
            .frame(maxWidth: 460)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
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
    @LabState private var dragging: Double?
    func fmt(_ s: Double) -> String { let s = Int(max(0, s)); return String(format: "%d:%02d", s / 60, s % 60) }
    var body: some View {
        GeometryReader { g0 in
            // Full-screen player on a wide/outer screen (iPhone Duo): like Spotify, the close and … buttons sit in a
            // column on the right where the tab pill normally is, and the player keeps to the left of it.
            // The Duo's outer screen keeps a system column (clock, battery) on the right: the buttons go there, under the clock.
            let inset = g0.safeAreaInsets.trailing
            let rail = onClose == nil && inset >= 40
            let w = g0.size.width
            let g = (size: CGSize(width: w, height: g0.size.height), _x: 0)
            let art = min(w - 48, g.size.height * 0.45)
            HStack(spacing: 0) {
            ScrollView(showLyrics || showQueue ? [] : .vertical, showsIndicators: false) {
            VStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack {
                    if !rail { Button { if let onClose { onClose() } else { dismiss() } } label: { Image(systemName: "chevron.down").font(.system(size: 20, weight: .semibold)) } }
                    Spacer()
                    VStack(spacing: 1) {
                        if !rail { Text("PLAYING FROM ARTIST").font(.system(size: 10, weight: .semibold)).tracking(1).foregroundStyle(.white.opacity(0.8)) }
                        Text((rail ? p.current?.album?.name : nil) ?? p.current?.artists.first?.name ?? "").font(rail ? .system(size: 16, weight: .bold) : .subheadline.weight(.bold)).lineLimit(1)
                            .onTapGesture { if let t = p.current { Nav.shared.openArtist(of: t) } }
                    }
                    Spacer()
                    if !rail { Button { sheetFor = p.current } label: { Image(systemName: "ellipsis").font(.system(size: 20, weight: .bold)).frame(width: 30, height: 30) }.buttonStyle(.plain)
                        .trackSheet($sheetFor, onLyrics: { withAnimation { showLyrics = true } }, onQueue: { withAnimation { showQueue = true } }) }
                }
                .foregroundStyle(.white).padding(.top, rail ? 22 : 14).padding(.bottom, 10)

                if showLyrics {
                    LyricsView { showLyrics = false }
                } else if showQueue {
                    queue
                } else if let t = p.current {
                    Spacer(minLength: 0)
                    Artwork(url: t.art, size: art).clipShape(RoundedRectangle(cornerRadius: 8)).shadow(color: .black.opacity(0.4), radius: 20, y: 8).drawingGroup()
                    Spacer(minLength: 0)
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
                        }.buttonStyle(.plain)
                    }.foregroundStyle(.white).padding(.top, 22)
                    // Thin seek bar with a dot
                    VStack(spacing: 4) {
                        GeometryReader { sg in
                            let total = max(1, p.duration), cur = dragging ?? p.time
                            let x = sg.size.width * CGFloat(min(1, cur / total))
                            ZStack(alignment: .leading) {
                                Capsule().fill(.white.opacity(0.3)).frame(height: 4)
                                Capsule().fill(.white).frame(width: x, height: 4)
                                Circle().fill(.white).frame(width: 12, height: 12).offset(x: x - 6)
                            }
                            .frame(maxHeight: .infinity)
                            .contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance: 0)
                                .onChanged { v in dragging = Double(max(0, min(1, v.location.x / sg.size.width))) * total }
                                .onEnded { _ in if let d = dragging { p.seek(d) }; dragging = nil })
                        }.frame(height: 20)
                        HStack { Text(fmt(dragging ?? p.time)); Spacer(); Text("-" + fmt(max(0, p.duration - (dragging ?? p.time)))) }
                            .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.7))
                    }.padding(.top, 14)
                    HStack {
                        Button { p.shuffle.toggle() } label: { Image(systemName: "shuffle").font(.system(size: 22)).foregroundStyle(p.shuffle ? spGreen : .white) }
                        Spacer()
                        Button { p.previous() } label: { Image(systemName: "backward.end.fill").font(.system(size: 30)) }
                        Spacer()
                        Button { p.toggle() } label: {
                            ZStack {
                                Circle().fill(.white).frame(width: 66, height: 66)
                                if p.loading { ProgressView().tint(.black) } else {
                                    Image(systemName: p.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 28)).foregroundStyle(.black)
                                }
                            }
                        }
                        Spacer()
                        Button { p.next() } label: { Image(systemName: "forward.end.fill").font(.system(size: 30)) }
                        Spacer()
                        Button { p.repeatOne.toggle() } label: { Image(systemName: p.repeatOne ? "repeat.1" : "repeat").font(.system(size: 22)).foregroundStyle(p.repeatOne ? spGreen : .white) }
                    }.buttonStyle(.plain).foregroundStyle(.white).padding(.top, 10)
                    HStack(spacing: 24) {
                        AirPlayButton().frame(width: 30, height: 30)
                        Spacer()
                        ShareLink(item: URL(string: "https://music.youtube.com/watch?v=\(t.id)")!) { Image(systemName: "square.and.arrow.up").font(.system(size: 18)) }
                        Button { withAnimation { showQueue = true } } label: { Image(systemName: "list.bullet").font(.system(size: 18)) }.buttonStyle(.plain)
                    }.foregroundStyle(.white).padding(.top, 18)
                    Spacer(minLength: 0)
                }
            }
            .frame(height: g.size.height - 20)
            // Scroll down for lyrics, like Spotify
            if !showLyrics && !showQueue && p.current != nil {
                SpLyricsCard { withAnimation { showLyrics = true } }.padding(.top, 8).padding(.bottom, 40)
            }
            }
            .padding(.horizontal, w < 430 ? 16 : 24)
            .frame(maxWidth: 640).frame(maxWidth: .infinity)
            }
            }
            .overlay(alignment: .topTrailing) {
                if rail {
                    VStack(spacing: 14) {
                        Button { if let onClose { onClose() } else { dismiss() } } label: {
                            Image(systemName: "chevron.down").font(.system(size: 22, weight: .semibold)).foregroundStyle(.white)
                                .frame(width: 52, height: 52).modifier(Glass(shape: Circle()))
                        }.buttonStyle(.plain)
                        Button { sheetFor = p.current } label: {
                            Image(systemName: "ellipsis").font(.system(size: 20, weight: .bold)).foregroundStyle(.white)
                                .frame(width: 52, height: 52).modifier(Glass(shape: Circle()))
                        }.buttonStyle(.plain)
                        .trackSheet($sheetFor, onLyrics: { withAnimation { showLyrics = true } }, onQueue: { withAnimation { showQueue = true } })
                    }
                    .frame(width: inset).offset(x: inset).padding(.top, 150)
                }
            }
        }
        .background(LinearGradient(colors: [th.artColor, Color(red: 0.07, green: 0.07, blue: 0.07)], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        .preferredColorScheme(.dark)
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


struct SpProfileDot: View {
    var body: some View {
        Button { NotificationCenter.default.post(name: .init("shirOpenSettings"), object: nil) } label: {
            Text("S").font(.system(size: 15, weight: .bold)).foregroundStyle(.black)
                .frame(width: 32, height: 32).background(spGreen, in: Circle())
        }.buttonStyle(.plain)
    }
}

/// "New release from <artist>" with the big release card, like Spotify's home.
struct SpotifyNewRelease: View {
    let a: AlbumItem
    func playAlbum() {
        Task { if let p = try? await Backend.shared.album(a.id) { let s = p.songs.filter(Kosher.shared.ok); if !s.isEmpty { Player.shared.play(s) } } }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Artwork(url: a.thumb, size: 56, round: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("New release from").font(.subheadline).foregroundStyle(spGray)
                    Text(a.artists.first?.name ?? "").font(.title2.bold()).foregroundStyle(.white).lineLimit(1)
                }
            }.padding(.horizontal, 16)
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
                                }.buttonStyle(.plain)
                            }
                        }.padding(14)
                    }
                }
                .frame(height: 170)
                .background(spCard, in: RoundedRectangle(cornerRadius: 8)).clipShape(RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(.plain).padding(.horizontal, 16)
        }
    }
}

/// Floating vertical tab pill in Liquid Glass, like Spotify on iOS 26: the selected bubble glides between tabs.
struct SpotifyRail: View {
    @Binding var tab: AppTab
    @LabState private var held = false
    @LabState private var fingerY: CGFloat = 0
    @LabState private var hold: Task<Void, Never>?
    let items: [(AppTab, String)] = [(.home, "Home"), (.search, "Search"), (.library, "Library")]
    // Measured from Spotify on the Duo: resting 47 pt wide, 50 pt per tab; held 76 pt wide, 58 pt per tab.
    var itemH: CGFloat { held ? 58 : 50 }
    var width: CGFloat { held ? 76 : 47 }
    var sel: Int { items.firstIndex { $0.0 == tab } ?? 0 }
    func index(_ y: CGFloat) -> Int { max(0, min(items.count - 1, Int(y / itemH))) }
    var under: Int { held ? index(fingerY) : sel }
    var lensCenter: CGFloat {
        held ? min(max(itemH / 2, fingerY), itemH * (CGFloat(items.count) - 0.5)) : itemH * (CGFloat(sel) + 0.5)
    }
    var body: some View {
        VStack(alignment: .center, spacing: 13) {
            ZStack(alignment: .top) {
                // 1+2. pill and lens are ONE piece of real Liquid Glass (iOS 26): the lens grows out of the pill,
                // bends what's behind it and gets its rainbow edge from the system, like Spotify. Dark dot at rest.
                RailGlass(held: held, width: width, height: itemH * CGFloat(items.count) + 8, lensY: 4 + lensCenter - 85 / 2)
                Capsule().fill(Color.black.opacity(0.55)).frame(width: 41, height: 54)
                    .offset(y: 4 + lensCenter - 27)
                    .opacity(held ? 0 : 1)
                // 3. the icons, on top so the glass never bends them
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.offset) { i, it in
                        let on = i == under
                        VStack(spacing: 3) {
                            SpTabIcon(tab: it.0, filled: on).frame(width: 22, height: 22)
                            if held { Text(it.1).font(.system(size: 13, weight: .semibold)).lineLimit(1).fixedSize().transition(.opacity.combined(with: .scale(scale: 0.8))) }
                        }
                        .foregroundStyle(.white)
                        .scaleEffect(held && on ? 1.12 : 1)
                        .frame(width: width, height: itemH)
                    }
                }.padding(.top, 4)
            }
            .frame(width: 90, height: itemH * CGFloat(items.count) + 8, alignment: .top)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    let y = v.location.y - 4
                    if hold == nil && !held {
                        hold = Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 130_000_000)
                            if !Task.isCancelled { fingerY = itemH * (CGFloat(sel) + 0.5) * 58 / 50; withAnimation(.spring(response: 0.32, dampingFraction: 0.62)) { held = true; RailState.shared.held = true } }
                        }
                    }
                    if !held && abs(v.translation.height) > 6 { hold?.cancel(); withAnimation(.spring(response: 0.32, dampingFraction: 0.62)) { held = true; RailState.shared.held = true } }
                    if held {
                        if index(y) != index(fingerY) { Haptics.tab() }
                        fingerY = y
                    }
                }
                .onEnded { v in
                    hold?.cancel(); hold = nil
                    let t = items[held ? index(fingerY) : index(v.location.y - 4)].0
                    if t != tab { Haptics.tab() } else { Nav.shared.paths[t.rawValue] = [] }
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) { tab = t; held = false; RailState.shared.held = false }
                })
            .animation(.interactiveSpring(response: 0.2, dampingFraction: 0.72), value: fingerY)
            Button { withAnimation(.spring(response: 0.36, dampingFraction: 0.82)) { tab = .settings } } label: {
                Image(systemName: tab == .settings ? "gearshape.fill" : "gearshape").font(.system(size: 20)).foregroundStyle(.white)
                    .frame(width: 47, height: 47)
                    .modifier(Glass(shape: Circle()))
            }.buttonStyle(.plain)
        }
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
    let held: Bool; let width: CGFloat; let height: CGFloat; let lensY: CGFloat
    var body: some View {
        if #available(iOS 26.0, *) { RailGlass26(held: held, width: width, height: height, lensY: lensY) }
        else {
            ZStack(alignment: .top) {
                Capsule().fill(.ultraThinMaterial).frame(width: width, height: height)
                if held { RoundedRectangle(cornerRadius: 40, style: .continuous).fill(.white.opacity(0.14)).frame(width: 90, height: 85).offset(y: lensY) }
            }.frame(width: 90, alignment: .top)
        }
    }
}
@available(iOS 26.0, *)
struct RailGlass26: View {
    let held: Bool; let width: CGFloat; let height: CGFloat; let lensY: CGFloat
    @Namespace private var ns
    var body: some View {
        GlassEffectContainer(spacing: 18) {
            ZStack(alignment: .top) {
                Color.clear.frame(width: width, height: height)
                    .glassEffect(held ? .clear : .regular, in: Capsule())
                    .glassEffectID("pill", in: ns)
                if held {
                    Color.clear.frame(width: 90, height: 85)
                        .glassEffect(.clear.interactive(), in: RoundedRectangle(cornerRadius: 40, style: .continuous))
                        .glassEffectID("lens", in: ns)
                        .offset(y: lensY)
                }
            }
            .frame(width: 90, height: height, alignment: .top)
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
        default: Image(systemName: "gearshape").font(.system(size: 21))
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
                    }.buttonStyle(.plain)
                }
            }
        }.padding(.horizontal, 16)
    }
}


/// The lyrics card under the Spotify-style player: follows the song, tap to open full screen.
struct SpLyricsCard: View {
    @ObservedObject var p = Player.shared
    @ObservedObject var s = LyricsStore.shared
    @ObservedObject var th = Theme.shared
    let open: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Lyrics").font(.headline.bold())
                Spacer()
                Image(systemName: "arrow.up.left.and.arrow.down.right").font(.subheadline.weight(.bold))
                    .frame(width: 32, height: 32).background(.black.opacity(0.25), in: Circle())
            }
            content
        }
        .foregroundStyle(.white)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(th.artColor.opacity(0.95), in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .onAppear { if let t = p.current { s.load(t) } }
        .onChange(of: p.current?.id) { _ in if let t = p.current { s.load(t) } }
    }
    @ViewBuilder var content: some View {
        if s.loading { ProgressView().tint(.white).frame(maxWidth: .infinity, minHeight: 120) }
        else if let r = s.results.first {
            if let syn = r.synced, case let lines = LRC.parse(syn), !lines.isEmpty {
                let cur = lines.lastIndex { $0.t <= p.time + 0.3 } ?? 0
                let lo = max(0, min(cur - 1, lines.count - 8))
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(lo..<min(lines.count, lo + 8), id: \.self) { i in
                        Text(lines[i].text.isEmpty ? "♪" : lines[i].text).font(.title3.bold())
                            .foregroundStyle(i <= cur ? Color.white : Color.black.opacity(0.55))
                            .multilineTextAlignment(.leading)
                    }
                }.animation(.easeInOut(duration: 0.3), value: cur)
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
    enum Entry: Identifiable { case liked, downloads, playlist(Playlist), artist(ArtistItem)
        var id: String { switch self { case .liked: return "liked"; case .downloads: return "dl"; case let .playlist(p): return p.id; case let .artist(a): return a.id } }
        var title: String { switch self { case .liked: return "Liked Songs"; case .downloads: return "Downloaded"; case let .playlist(p): return p.name; case let .artist(a): return a.name } }
    }
    var entries: [Entry] {
        var e: [Entry] = []
        if filter == nil || filter == 0 { e.append(.liked) }
        if filter == nil || filter == 2 { e.append(.downloads) }
        if filter == nil || filter == 0 { e += lib.playlists.map { .playlist($0) } }
        if filter == nil || filter == 1 { e += lib.followed.map { .artist($0) } }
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
                }.foregroundStyle(.white).padding(.horizontal, 16)
                if searching {
                    TextField("Search in Library", text: $q).textFieldStyle(.plain).padding(10)
                        .background(spCard, in: RoundedRectangle(cornerRadius: 6)).padding(.horizontal, 16)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if filter != nil {
                            Button { withAnimation { filter = nil } } label: { Image(systemName: "xmark").font(.subheadline.bold()).frame(width: 34, height: 34).background(spCard, in: Circle()) }.buttonStyle(.plain)
                        }
                        ForEach(Array(["Playlists", "Artists", "Downloaded"].enumerated()), id: \.offset) { i, t in
                            if filter == nil || filter == i {
                                Button { withAnimation { filter = filter == i ? nil : i } } label: {
                                    Text(t).font(.subheadline).padding(.horizontal, 14).padding(.vertical, 8)
                                        .background(filter == i ? spGreen : spCard, in: Capsule()).foregroundStyle(filter == i ? .black : .white)
                                }.buttonStyle(.plain)
                            }
                        }
                    }.padding(.horizontal, 16)
                }.foregroundStyle(.white)
                HStack {
                    Label("Recents", systemImage: "arrow.up.arrow.down").font(.subheadline)
                    Spacer()
                    Button { withAnimation { grid.toggle() } } label: { Image(systemName: grid ? "list.bullet" : "square.grid.2x2") }
                }.foregroundStyle(.white).padding(.horizontal, 16)
                if grid {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 14, alignment: .top)], spacing: 18) {
                        ForEach(entries) { e in NavigationLink(value: route(e)) { cell(e, big: true) }.buttonStyle(.plain) }
                    }.padding(.horizontal, 16)
                } else {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(entries) { e in NavigationLink(value: route(e)) { cell(e, big: false) }.buttonStyle(.plain) }
                    }.padding(.horizontal, 16)
                }
            }.padding(.top, 8).padding(.bottom, 110)
        }
        .background(spBase)
        .toolbar(.hidden, for: .navigationBar)
    }
    func route(_ e: Entry) -> Route {
        switch e { case .liked: return .liked; case .downloads: return .downloads; case let .playlist(p): return .playlist(p.id); case let .artist(a): return .artist(a.id, a.name) }
    }
    func subtitle(_ e: Entry) -> String {
        switch e {
        case .liked: return "Playlist • \(lib.liked.count) songs"
        case .downloads: return "\(lib.downloads.count) songs"
        case let .playlist(p): return "Playlist • \(p.tracks.count) songs"
        case .artist: return "Artist"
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
        }
    }
    @ViewBuilder func cell(_ e: Entry, big: Bool) -> some View {
        if big {
            GeometryReader { g in
                VStack(alignment: .leading, spacing: 6) {
                    art(e, g.size.width)
                    Text(e.title).font(.subheadline).foregroundStyle(.white).lineLimit(1)
                    Text(subtitle(e)).font(.caption).foregroundStyle(spGray).lineLimit(1)
                }
            }.aspectRatio(0.72, contentMode: .fit)
        } else {
            HStack(spacing: 12) {
                art(e, 64)
                VStack(alignment: .leading, spacing: 3) {
                    Text(e.title).font(.body).foregroundStyle(.white).lineLimit(1)
                    Text(subtitle(e)).font(.caption).foregroundStyle(spGray).lineLimit(1)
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
    @ObservedObject var k = Kosher.shared
    @ObservedObject var lib = Library.shared
    @ObservedObject var now = NowID.shared
    @LabState private var page: AlbumPage?
    @LabState private var failed = false
    @LabState private var tint = Color(red: 0.25, green: 0.25, blue: 0.25)
    @Environment(\.horizontalSizeClass) private var hsc
    var body: some View {
        ScrollView {
            if let p = page { content(p) }
            else if failed { Text("Couldn't load this album.").foregroundStyle(spGray).padding(.top, 80).frame(maxWidth: .infinity) }
            else { ProgressView().padding(.top, 120).frame(maxWidth: .infinity) }
        }
        .background(
            LinearGradient(colors: [tint, tint.opacity(0.5), spBase, spBase], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
                .animation(.easeInOut(duration: 0.5), value: page?.title)
        )
        .background(spBase)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .task {
            if page == nil {
                do {
                    let p = try await Backend.shared.album(id); page = p
                    Backend.shared.prepare(p.songs.filter(k.ok))
                    if let c = await Theme.shared.deepColor(p.thumb) { withAnimation(.easeInOut(duration: 0.5)) { tint = c } }
                } catch { failed = true }
            }
        }
    }
    @ViewBuilder func content(_ p: AlbumPage) -> some View {
        let item = AlbumItem(id: id, title: p.title, artists: p.artists, year: p.year, thumb: p.thumb)
        let songs = k.ok(item) ? p.songs.filter(k.ok) : []
        let artSize: CGFloat = hsc == .regular ? 300 : 250
        VStack(alignment: .leading, spacing: 14) {
            Artwork(url: p.thumb, size: artSize).clipShape(RoundedRectangle(cornerRadius: 4))
                .shadow(color: .black.opacity(0.55), radius: 22, y: 12)
                .frame(maxWidth: .infinity).padding(.top, 10)
            Text(p.title).font(.system(size: 24, weight: .bold)).foregroundStyle(.white).padding(.top, 10)
            if let a = p.artists.first {
                Button { if !a.id.isEmpty { Nav.shared.open(.artist(a.id, a.name)) } } label: {
                    HStack(spacing: 8) {
                        Artwork(url: p.thumb, size: 26, round: true)
                        Text(p.artists.map(\.name).joined(separator: ", ")).font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                    }
                }.buttonStyle(.plain)
            }
            Text(["Album", p.year].filter { !$0.isEmpty }.joined(separator: " • ")).font(.system(size: 13)).foregroundStyle(spGray)
            HStack(spacing: 22) {
                Button { songs.forEach { if !lib.isLiked($0) { lib.toggleLike($0) } } } label: {
                    let all = !songs.isEmpty && songs.allSatisfy(lib.isLiked)
                    Image(systemName: all ? "checkmark.circle.fill" : "plus.circle").font(.system(size: 26)).foregroundStyle(all ? spGreen : spGray)
                }
                Button { songs.forEach(lib.download) } label: {
                    let all = !songs.isEmpty && songs.allSatisfy(lib.isDownloaded)
                    Image(systemName: all ? "arrow.down.circle.fill" : "arrow.down.circle").font(.system(size: 26)).foregroundStyle(all ? spGreen : spGray)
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
            }.buttonStyle(.plain).disabled(songs.isEmpty)
            LazyVStack(alignment: .leading, spacing: 18) {
                ForEach(Array(songs.enumerated()), id: \.offset) { i, t in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(t.title).font(.system(size: 16)).foregroundStyle(now.id == t.id ? spGreen : .white).lineLimit(1)
                            Text(t.artistLine).font(.system(size: 13)).foregroundStyle(spGray).lineLimit(1)
                        }
                        Spacer()
                        Menu { TrackMenu(t: t) } label: { Image(systemName: "ellipsis").foregroundStyle(spGray).padding(8) }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { Player.shared.play(songs, at: i) }
                }
                if songs.isEmpty { Text("No kosher songs on this album.").foregroundStyle(spGray) }
            }.padding(.top, 8)
        }
        .padding(.horizontal, 18).padding(.bottom, 120)
        .frame(maxWidth: 720).frame(maxWidth: .infinity)
    }
}


// MARK: - Spotify-style list pages (Liked Songs, Downloaded, Recents, playlists, Home categories)

struct SpotifySongList: View {
    let songs: [Track]
    var playlist: Playlist? = nil
    @LabState private var sheetFor: Track?
    @ObservedObject var now = NowID.shared
    @ObservedObject var lib = Library.shared
    var body: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            ForEach(Array(songs.enumerated()), id: \.offset) { i, t in
                HStack(spacing: 12) {
                    Artwork(url: t.art, size: 48).clipShape(RoundedRectangle(cornerRadius: 3))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(t.title).font(.system(size: 16)).foregroundStyle(now.id == t.id ? spGreen : .white).lineLimit(1)
                        HStack(spacing: 4) {
                            if lib.isDownloaded(t) { Image(systemName: "arrow.down.circle.fill").font(.system(size: 11)).foregroundStyle(spGreen) }
                            Text(t.artistLine).font(.system(size: 13)).foregroundStyle(spGray).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    if let p = playlist {
                        Menu {
                            TrackMenu(t: t)
                            Button(role: .destructive) { lib.remove(t, from: p) } label: { Label("Remove from this playlist", systemImage: "minus.circle") }
                        } label: { Image(systemName: "ellipsis").foregroundStyle(spGray).frame(width: 36, height: 36) }
                    } else {
                        Button { sheetFor = t } label: { Image(systemName: "ellipsis").foregroundStyle(spGray).frame(width: 36, height: 36) }.buttonStyle(.plain)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { Player.shared.play(songs, at: i) }
            }
        }
        .trackSheet($sheetFor)
    }
}

/// Header + actions shared by the list pages.
struct SpotifyListShell<Art: View>: View {
    let title: String; let subtitle: String; let tint: Color; let songs: [Track]
    var playlist: Playlist? = nil
    var extra: AnyView? = nil
    @ViewBuilder let art: () -> Art
    @ObservedObject var lib = Library.shared
    @Environment(\.horizontalSizeClass) private var hsc
    var body: some View {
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
                    Spacer()
                    Button { Player.shared.shuffle = true; Player.shared.play(songs.shuffled()) } label: {
                        Image(systemName: "shuffle").font(.system(size: 24)).foregroundStyle(Player.shared.shuffle ? spGreen : spGray)
                    }
                    Button { Player.shared.shuffle = false; Player.shared.play(songs) } label: {
                        Image(systemName: "play.fill").font(.system(size: 22)).foregroundStyle(.black)
                            .frame(width: 54, height: 54).background(spGreen, in: Circle())
                    }
                }.buttonStyle(.plain).disabled(songs.isEmpty)
                SpotifySongList(songs: songs, playlist: playlist).padding(.top, 6)
                if songs.isEmpty { Text("Nothing here yet.").foregroundStyle(spGray).padding(.top, 20) }
            }
            .padding(.horizontal, 18).padding(.bottom, 120)
            .frame(maxWidth: 720).frame(maxWidth: .infinity)
        }
        .background(LinearGradient(colors: [tint, tint.opacity(0.45), spBase, spBase], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        .background(spBase)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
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
        SpotifyListShell(title: title, subtitle: "\(songs.count) songs", tint: tint, songs: songs) {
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
                                    Button(role: .destructive) { lib.deletePlaylist(p); dismiss() } label: { Label("Delete playlist", systemImage: "trash") }
                                } label: { Image(systemName: "ellipsis").font(.system(size: 22)).foregroundStyle(spGray).frame(width: 30, height: 30) }
                             })) {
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
            let r = (try? await Backend.shared.search(query, "song")) ?? SearchResults()
            songs = Kosher.shared.filter(r).songs; loaded = true
            Backend.shared.prepare(songs)
            if let a = songs.first?.thumb, let c = await Theme.shared.deepColor(a) { withAnimation { tint = c } }
        }
    }
}
