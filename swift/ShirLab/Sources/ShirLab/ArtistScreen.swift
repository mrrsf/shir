import SwiftUI

/// Small app preferences that aren't part of the kosher filter.
@MainActor final class Prefs: ObservableObject {
    static let shared = Prefs()
    private let d = UserDefaults.standard
    @Published var musicVideos: Bool { didSet { d.set(musicVideos, forKey: "musicVideos"); Kosher.shared.objectWillChange.send() } }
    /// Shir's logo in the corner of its own mixes, stations and playlists.
    @Published var cornerLogo: Bool { didSet { d.set(cornerLogo, forKey: "cornerLogo") } }
    /// Asked once on a new phone, before anything else.
    @Published var themeChosen: Bool { didSet { d.set(themeChosen, forKey: "themeChosen") } }
    @Published var onboarded: Bool { didSet { d.set(onboarded, forKey: "onboarded") } }
    /// Seconds one song fades into the next; 0 = no fade (gapless).
    @Published var crossfade: Double { didSet { d.set(crossfade, forKey: "crossfade") } }
    init() {
        crossfade = d.object(forKey: "crossfade") as? Double ?? 0
        musicVideos = d.object(forKey: "musicVideos") as? Bool ?? true
        cornerLogo = d.object(forKey: "cornerLogo") as? Bool ?? true
        onboarded = d.bool(forKey: "onboarded")
        themeChosen = d.bool(forKey: "themeChosen") || d.bool(forKey: "onboarded")
    }
}

struct PillButton: View {
    let title: String; var icon: String? = nil; let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                if let icon { Image(systemName: icon) }
            }
            .font(.subheadline.weight(.bold))
            .padding(.horizontal, 20).padding(.vertical, 10)
            .overlay(Capsule().stroke(.secondary, lineWidth: 1))
        }.buttonStyle(Press()).frame(maxWidth: .infinity)
    }
}

struct Chip: View {
    let title: String; let on: Bool; let action: () -> Void
    @ObservedObject var th = Theme.shared
    var body: some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(Capsule().fill(on ? th.accent : th.container))
                .foregroundStyle(on ? th.onAccent : .primary)
        }.buttonStyle(Press())
    }
}

enum ReleaseFilter: String, CaseIterable { case all = "All", albums = "Albums", singles = "Singles & EPs" }

func releases(_ list: [AlbumItem], _ f: ReleaseFilter) -> [AlbumItem] {
    // Newest first, whatever kind it is; within a year the order YouTube gives (by date).
    let list = list.enumerated().sorted { ($1.element.year ?? "", $0.offset) < ($0.element.year ?? "", $1.offset) }.map(\.element)
    switch f {
    case .all: return list
    case .albums: return list.filter { ($0.kind ?? "Album") == "Album" }
    case .singles: return list.filter { ($0.kind ?? "Album") != "Album" }
    }
}

struct ReleaseRow: View {
    let a: AlbumItem; var latest = false
    var body: some View {
        let _ = Hints.note(a)
        NavigationLink(value: Route.album(a.id)) {
            HStack(spacing: 14) {
                Artwork(url: a.thumb, size: 72)
                VStack(alignment: .leading, spacing: 3) {
                    if latest { Text("Latest release").font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
                    Text(a.title).font(.headline).lineLimit(2).multilineTextAlignment(.leading)
                    Text([a.kind ?? "Album", a.year ?? ""].filter { !$0.isEmpty }.joined(separator: " • "))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }.contentShape(Rectangle())
        }.buttonStyle(Press())
    }
}

struct VideoCard: View {
    let t: Track; let list: [Track]; let i: Int
    var body: some View {
        Button { Player.shared.watch(t) } label: {
            VStack(alignment: .leading, spacing: 6) {
                RemoteImage(url: artURL("https://i.ytimg.com/vi/\(t.id)/mqdefault.jpg")) { $0.resizable().scaledToFill() } placeholder: { Theme.shared.container }
                    .frame(width: 260, height: 146).clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(Image(systemName: "play.circle.fill").font(.largeTitle).foregroundStyle(.white.opacity(0.9)))
                Text(t.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                if let p = t.plays { Text("\(p) views").font(.caption).foregroundStyle(.secondary) }
            }.frame(width: 260, alignment: .leading)
        }.buttonStyle(Press())
    }
}

struct DiscographyView: View {
    let name: String; let albums: [AlbumItem]
    @LabState private var f = ReleaseFilter.all
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                HStack { ForEach(ReleaseFilter.allCases, id: \.self) { x in Chip(title: x.rawValue, on: f == x) { f = x } } }
                ForEach(releases(albums, f)) { ReleaseRow(a: $0) }
            }.padding(20).padding(.bottom, 90)
        }
        .background(Theme.shared.surface)
        .navigationTitle("\(name) – Discography").navigationBarTitleDisplayMode(.inline)
    }
}

struct AllSongsView: View {
    let name: String; let songs: [Track]
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(Array(songs.enumerated()), id: \.offset) { i, t in TrackRow(t: t, list: songs, i: i).id(t.id) }
            }.padding(20).padding(.bottom, 90)
        }
        .background(Theme.shared.surface)
        .navigationTitle("\(name) – Songs").navigationBarTitleDisplayMode(.inline)
    }
}

/// No dimmed bar over the top of a page that starts with a picture (iOS 26 puts one over anything under the bar).
struct NoTopEdge: ViewModifier {
    let hidden: Bool
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) { content.scrollEdgeEffectHidden(hidden, for: .top) } else { content }
    }
}

/// Whether the big name has scrolled away. Watched only by the bar, so the page isn't drawn again while it scrolls.
@MainActor final class ArtistBarState: ObservableObject { @Published var past = false }
/// The singer's name at the top once the big one is gone. In line with the back button, or right at the top where the bars are at the side.
struct ArtistBar: View {
    @ObservedObject var state: ArtistBarState
    let name: String
    var body: some View {
        GeometryReader { g in
            let top = g.safeAreaInsets.top, bare = top < 44, h = bare ? 50 + top : top
            ZStack(alignment: .bottom) {
                LinearGradient(stops: [.init(color: Theme.shared.surface, location: 0), .init(color: Theme.shared.surface.opacity(0.92), location: 0.7), .init(color: Theme.shared.surface.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
                    .frame(height: h + 22).padding(.horizontal, -400).offset(y: 22)
                Text(name).font(.headline).foregroundStyle(.white).lineLimit(1).padding(.horizontal, bare ? 24 : 70).frame(maxWidth: .infinity).frame(height: 44)
            }
            .frame(height: h, alignment: .bottom).offset(y: -top)
            .opacity(state.past ? 1 : 0).animation(.easeOut(duration: 0.18), value: state.past)
        }
        .allowsHitTesting(false).accessibilityHidden(!state.past)
    }
}

struct ArtistView: View {
    let id: String; let name: String
    @ObservedObject var k = Kosher.shared
    @ObservedObject var lib = Library.shared
    @ObservedObject var th = Theme.shared
    @ObservedObject var prefs = Prefs.shared
    @LabState private var page: ArtistPage?
    @LabState private var failed = false
    @LabState private var more = false
    @LabState private var rel = ReleaseFilter.all
    @Environment(\.horizontalSizeClass) private var hsc
    var headerH: CGFloat { hsc == .regular ? 460 : 380 }
    /// The Duo's status column: the picture runs on under it.
    @LabState private var side: CGFloat = 0
    /// The big name has scrolled away, so the bar says it.
    @LabState private var bar = ArtistBarState()
    @LabState private var tab = "Music"
    private var sp: Bool { th.style == .spotify }

    var body: some View {
        ScrollView {
            if let p = page ?? Backend.shared.cachedArtist(id) { content(p) }
            else if let h = Hints.artists[id], !failed { content(ArtistPage(name: h.name, thumb: h.thumb, songs: [], albums: [], artists: []), loading: true) }
            else if failed { Text("Couldn't load this artist.").foregroundStyle(.secondary).padding(.top, 80).frame(maxWidth: .infinity) }
            else { ProgressView().padding(.top, 120).frame(maxWidth: .infinity) }
        }
        .coordinateSpace(name: "artistScroll")
        .ignoresSafeArea(.container, edges: .top)
        .modifier(NoTopEdge(hidden: true))
        .scrollClipDisabled()
        .background(th.surface)
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.trailing } action: { side = $0 }
        // The name and shade at the top are Shir's own: changing the system's title or edge while the page scrolled left the
        // taps a row away from what was on the screen.
        .overlay(alignment: .top) { ArtistBar(state: bar, name: name) }
        .navigationTitle("").navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .task {
            if page == nil, let c = Backend.shared.cachedArtist(id) { page = c }
            if page == nil { do { let got = try await Backend.shared.artist(id); withAnimation(.easeOut(duration: 0.25)) { page = got }; Backend.shared.prepare(page?.songs.filter(Kosher.shared.ok) ?? []) } catch { if !Task.isCancelled { failed = true }; return } }
            if let p = page, p.pendingVideos != nil { let more = await Backend.shared.artistMore(id, p); withAnimation(.easeOut(duration: 0.25)) { page = more } }
        }
    }

    @ViewBuilder func content(_ p: ArtistPage, loading: Bool = false) -> some View {
        let me = ArtistItem(id: id, name: p.name.isEmpty ? name : p.name, thumb: p.thumb)
        let songs = p.songs.filter(k.ok)
        // Albums on an artist page come without artist names; they are this artist's.
        let albums = p.albums.map { a -> AlbumItem in var a = a; if a.artists.isEmpty { a.artists = [ArtistRef(name: me.name, id: id)] }; return a }.filter(k.ok)
        let newest = albums.max { ($0.year ?? "") < ($1.year ?? "") }
        let shownRel: [AlbumItem] = {
            var l = releases(albums, rel)
            if rel == .all, let n = newest, let ix = l.firstIndex(of: n) { l.remove(at: ix); l.insert(n, at: 0) }
            return Array(l.prefix(4))
        }()
        let videos = prefs.musicVideos ? (p.videos ?? []).map { v -> Track in var v = v; if v.artists.isEmpty { v.artists = [ArtistRef(name: me.name, id: id)] }; return v }.filter(k.ok) : []
        let related = p.artists.filter { $0.id != id && k.ok($0) }

        VStack(alignment: .leading, spacing: 26) {
            if sp { SpArtistHeader(name: me.name, thumb: p.thumb, height: headerH, side: side)
                .onGeometryChange(for: Bool.self) { $0.frame(in: .named("artistScroll")).maxY < 90 } action: { bar.past = $0 } }
            else { GeometryReader { g in
                let pull = max(0, g.frame(in: .named("artistScroll")).minY)
                RemoteImage(url: artURL(p.thumb, 1080)) { img in
                    // Keep the top of the photo (where the face is) instead of the middle.
                    img.resizable().scaledToFill().frame(width: g.size.width + side, height: headerH + pull, alignment: .top)
                } placeholder: { th.container }
                    .frame(width: g.size.width + side, height: headerH + pull, alignment: .top).clipped()
                    .overlay(LinearGradient(colors: [.clear, th.surface.opacity(0.35), th.surface], startPoint: .center, endPoint: .bottom))
                    .overlay(alignment: .bottomLeading) {
                        Text(me.name).font(.system(size: 44, weight: .heavy)).lineLimit(2).minimumScaleFactor(0.6)
                            .shadow(color: .black.opacity(0.5), radius: 8).pageEdge().padding(.bottom, 10)
                    }
                    .offset(y: -pull)
            }.frame(height: headerH)
            .onGeometryChange(for: Bool.self) { $0.frame(in: .named("artistScroll")).maxY < 90 } action: { bar.past = $0 }
            }

            HStack(spacing: 14) {
                Button { lib.toggleFollow(me) } label: {
                    Text(lib.isFollowing(id) ? "Following" : "Follow").font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .overlay(Capsule().stroke(lib.isFollowing(id) ? th.accent : .secondary, lineWidth: 1))
                        .foregroundStyle(lib.isFollowing(id) ? th.accent : .primary)
                }.buttonStyle(Press())
                if sp {
                    Menu {
                        Button { songs.prefix(20).forEach(Player.shared.addToQueue) } label: { Label("Add popular songs to queue", systemImage: "text.append") }
                        Button { lib.toggleFollow(me) } label: { Label(lib.isFollowing(id) ? "Unfollow" : "Follow", systemImage: "person.badge.plus") }
                        ShareLink(item: artistLink(id)) { Label("Share", systemImage: "square.and.arrow.up") }
                    } label: { Image(systemName: "ellipsis").font(.system(size: 20)).foregroundStyle(.secondary).frame(width: 32, height: 32) }
                }
                Spacer()
                Button { Player.shared.shuffle = true; Player.shared.play(songs.shuffled()) } label: {
                    Image(systemName: "shuffle").font(.title2.weight(.semibold)).foregroundStyle(Player.shared.shuffle ? th.accent : .secondary)
                }.buttonStyle(Press()).disabled(songs.isEmpty)
                Button { Player.shared.shuffle = false; Player.shared.play(songs) } label: {
                    Image(systemName: "play.fill").font(.system(size: 26, weight: .bold))
                        .frame(width: 60, height: 60).background(th.accent, in: Circle()).foregroundStyle(th.onAccent)
                }.buttonStyle(Press()).disabled(songs.isEmpty)
            }.pageEdge()

            if sp, !loading {
                HStack(spacing: 22) {
                    ForEach(["Music"] + (videos.isEmpty ? [] : ["Video"]) + ((p.about ?? "").isEmpty ? [] : ["About"]), id: \.self) { t in
                        Button { withAnimation(.easeOut(duration: 0.2)) { tab = t }; Haptics.tab() } label: {
                            Text(t).font(.system(size: 16, weight: tab == t ? .bold : .regular)).foregroundStyle(tab == t ? .white : spGray).padding(.bottom, 6)
                                .overlay(alignment: .bottom) { if tab == t { Rectangle().fill(spGreen).frame(height: 2) } }
                        }.buttonStyle(Press())
                    }
                }.pageEdge().padding(.top, -10)
                if tab == "Music" {
                    let liked = lib.liked.filter { $0.artists.contains { $0.id == id || $0.name == me.name } }.filter(k.ok)
                    if !liked.isEmpty {
                        NavigationLink(value: Route.allSongs("You liked: " + me.name, liked)) {
                            HStack(spacing: 14) {
                                Artwork(url: p.thumb, size: 46, round: true).overlay(alignment: .bottomTrailing) { Image(systemName: "heart.fill").font(.system(size: 10)).foregroundStyle(.white).frame(width: 19, height: 19).background(spGreen, in: Circle()).overlay(Circle().stroke(spBase, lineWidth: 2)).offset(x: 3, y: 2) }
                                VStack(alignment: .leading, spacing: 3) { Text("You liked").font(.system(size: 16)).foregroundStyle(.white); Text("\(liked.count) song\(liked.count == 1 ? "" : "s") • \(me.name)").font(.system(size: 13)).foregroundStyle(spGray) }
                                Spacer()
                            }.contentShape(Rectangle())
                        }.buttonStyle(Press()).pageEdge()
                    }
                }
            }
            if sp, !loading, tab == "Video" { SmoothGrid(minimum: 260, across: 16, down: 20) { ForEach(Array(videos.enumerated()), id: \.offset) { i, v in VideoCard(t: v, list: videos, i: i) } }.pageEdge() }
            if sp, !loading, tab == "About" { Text(p.about ?? "").font(.system(size: 16)).foregroundStyle(.white.opacity(0.85)).lineSpacing(4).pageEdge() }
            if !sp || loading || tab == "Music" {
            if loading {
                SkeletonRows(count: 5).pageEdge()
            } else if songs.isEmpty {
                Text("No kosher songs found for this artist.").foregroundStyle(.secondary).pageEdge()
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Popular").font(.title2.bold())
                    ForEach(Array(songs.prefix(more ? 10 : 5).enumerated()), id: \.offset) { i, t in
                        HStack(spacing: 14) {
                            Text("\(i + 1)").font(.body.monospacedDigit()).foregroundStyle(.secondary).frame(width: 22)
                            TrackRow(t: t, list: songs, i: i).id(t.id)
                        }
                    }
                    if songs.count > 5 { PillButton(title: more ? "Show less" : "Show more") { withAnimation { more.toggle() } }.padding(.top, 6) }
                }.pageEdge()
            }

            if !albums.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Popular releases").font(.title2.bold())
                    HStack { ForEach(ReleaseFilter.allCases, id: \.self) { f in Chip(title: f.rawValue, on: rel == f) { rel = f } } }
                    ForEach(shownRel) { a in ReleaseRow(a: a, latest: rel == .all && a == newest) }
                    NavigationLink(value: Route.discography(me.name, albums)) {
                        Text("See discography").font(.subheadline.weight(.bold))
                            .padding(.horizontal, 20).padding(.vertical, 10)
                            .overlay(Capsule().stroke(.secondary, lineWidth: 1))
                    }.buttonStyle(Press()).frame(maxWidth: .infinity)
                }.pageEdge()
            }

            if songs.count > 10 {
                NavigationLink(value: Route.allSongs(me.name, songs)) {
                    HStack(spacing: 6) { Text("See all \(songs.count) songs"); Image(systemName: "chevron.right") }
                        .font(.subheadline.weight(.bold))
                        .padding(.horizontal, 20).padding(.vertical, 10)
                        .overlay(Capsule().stroke(.secondary, lineWidth: 1))
                }.buttonStyle(Press()).frame(maxWidth: .infinity)
            }

            if !videos.isEmpty {
                Shelf(title: "Music videos") { ForEach(Array(videos.enumerated()), id: \.offset) { i, v in VideoCard(t: v, list: videos, i: i) } }
            }
            if !related.isEmpty { Shelf(title: "Fans also like") { ForEach(related.prefix(12)) { ArtistCard(a: $0) } } }
            }
        }.padding(.bottom, 90)
    }
}

// MARK: - Welcome screen for new users

struct OnboardingView: View {
    @ObservedObject var k = Kosher.shared
    @ObservedObject var prefs = Prefs.shared
    @ObservedObject var th = Theme.shared
    @LabState private var step = 0
    var body: some View {
        ZStack {
            LinearGradient(colors: [th.accent.opacity(0.35), th.surface, th.surface], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            VStack(spacing: 24) {
                Spacer()
                if step == 0 {
                    Image(systemName: "music.note.house.fill").font(.system(size: 84)).foregroundStyle(th.accent)
                    Text("Welcome to Shir").font(.system(size: 38, weight: .heavy))
                    Text("Jewish music you can trust. Every artist is checked against a kosher list, so you can just press play.")
                        .font(.title3).multilineTextAlignment(.center).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 14) {
                        feature("checkmark.shield.fill", "Kosher filter", "Only approved artists show up – in search, home and radio.")
                        feature("text.quote", "Lyrics", "Synced lyrics from many sources when they exist.")
                        feature("arrow.down.circle.fill", "Downloads", "Save songs to play with no signal.")
                    }.padding(.top, 8)
                } else {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 64)).foregroundStyle(th.accent)
                    Text("Your settings").font(.system(size: 34, weight: .heavy))
                    Text("You can change these any time in Settings.").foregroundStyle(.secondary)
                    VStack(spacing: 0) {
                        Toggle(isOn: $k.femaleMusic) { label("Female Music", "Show songs by female vocalists.") }.padding()
                        Divider()
                        Toggle(isOn: $prefs.musicVideos) { label("Music videos", "Show music videos in search and artist pages.") }.padding()
                    }
                    .background(th.container, in: RoundedRectangle(cornerRadius: 20))
                }
                Spacer()
                Button {
                    if step == 0 { withAnimation { step = 1 } } else { withAnimation { prefs.onboarded = true } }
                } label: {
                    Text(step == 0 ? "Continue" : "Get started").font(.headline)
                        .frame(maxWidth: .infinity).padding(.vertical, 16)
                        .background(th.accent, in: Capsule()).foregroundStyle(th.onAccent)
                }.buttonStyle(Press())
            }
            .frame(maxWidth: 520).padding(28)
        }
    }
    func feature(_ icon: String, _ t: String, _ s: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title2).foregroundStyle(th.accent).frame(width: 34)
            VStack(alignment: .leading, spacing: 2) { Text(t).font(.headline); Text(s).font(.subheadline).foregroundStyle(.secondary) }
        }
    }
    func label(_ t: String, _ s: String) -> some View {
        VStack(alignment: .leading, spacing: 2) { Text(t).font(.headline); Text(s).font(.caption).foregroundStyle(.secondary) }
    }
}
