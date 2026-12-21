import SwiftUI

// MARK: Artist page (Apple Music theme)
//
// Laid out like an artist page in the Music app: the round photo over a wash of the photo's own colour, the name,
// ⓘ / play / ☆, then Latest Release, Top Songs, Essential Albums, Albums, Singles & EPs, Live Albums, Music Videos
// and Similar Artists. Every shelf is made from what YouTube Music really has for the artist, after the kosher
// filter; a shelf with nothing real in it is left out (no Apple editorial notes, playlists or TV links).
// "Essential Albums" is the album holding most of the artist's top songs, and only shows when that's two or more.

struct AMArtistPage: View {
    let id: String; let name: String
    @ObservedObject var k = Kosher.shared
    @ObservedObject var lib = Library.shared
    @ObservedObject var prefs = Prefs.shared
    @ObservedObject var now = NowID.shared
    @LabState private var page: ArtistPage?
    @LabState private var failed = false
    @LabState private var tint = Color(white: 0.22)
    @LabState private var about = false

    var body: some View {
        GeometryReader { g in
            let sz = AMSize(width: g.size.width), card = sz.card(height: g.size.height)
            ScrollView {
                if let p = page ?? Backend.shared.cachedArtist(id) { content(p, width: g.size.width, card: card) }
                else if let h = Hints.artists[id], !failed { content(ArtistPage(name: h.name, thumb: h.thumb, songs: [], albums: [], artists: []), width: g.size.width, card: card, loading: true) }
                else if failed { Text("Couldn't load this artist.").foregroundStyle(.secondary).padding(.top, 120).frame(maxWidth: .infinity) }
                else { ProgressView().padding(.top, 160).frame(maxWidth: .infinity) }
            }
            .background(
                LinearGradient(colors: [tint, tint.opacity(0.55), amInk], startPoint: .top, endPoint: .init(x: 0.5, y: 0.9))
                    .ignoresSafeArea()
            )
        }
        .background(amInk)
        .navigationTitle("").navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .task {
            if page == nil, let c = Backend.shared.cachedArtist(id) { page = c }
            if page == nil { do { let got = try await Backend.shared.artist(id); withAnimation(.easeOut(duration: 0.25)) { page = got }; Backend.shared.prepare(page?.songs.filter(Kosher.shared.ok) ?? []) } catch { if !Task.isCancelled { failed = true }; return } }
            if let t = page?.thumb ?? Hints.artists[id]?.thumb, let c = await Theme.shared.deepColor(t) { withAnimation(.easeOut(duration: 0.4)) { tint = c } }
            if let p = page, p.pendingVideos != nil { let more = await Backend.shared.artistMore(id, p); withAnimation(.easeOut(duration: 0.25)) { page = more } }
        }
        .sheet(isPresented: $about) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(page?.name ?? name).font(.title2.bold())
                    Text(page?.about ?? "").font(.body).foregroundStyle(.secondary)
                }.padding(24)
            }.presentationDetents([.medium, .large]).preferredColorScheme(.dark)
        }
    }

    static let liveWords = /(?i)\blive\b|לייב|הופעה|בהופעה/

    @ViewBuilder func content(_ p: ArtistPage, width: CGFloat, card: CGFloat, loading: Bool = false) -> some View {
        let me = ArtistItem(id: id, name: p.name.isEmpty ? name : p.name, thumb: p.thumb)
        let songs = p.songs.filter(k.ok)
        let all = p.albums.map { a -> AlbumItem in var a = a; if a.artists.isEmpty { a.artists = [ArtistRef(name: me.name, id: id)] }; return a }.filter(k.ok)
        let isLive = { (a: AlbumItem) in a.title.contains(Self.liveWords) }
        let live = all.filter(isLive)
        let albums = all.filter { ($0.kind ?? "Album") == "Album" && !isLive($0) }
        let singles = all.filter { ($0.kind ?? "Album") != "Album" && !isLive($0) }
        let latest = all.max { ($0.year ?? "") < ($1.year ?? "") }
        let essential: AlbumItem? = {
            var count: [String: Int] = [:]
            for t in songs.prefix(10) { if let a = t.album?.id, !a.isEmpty { count[a, default: 0] += 1 } }
            guard let best = count.max(by: { $0.value < $1.value }), best.value >= 2 else { return nil }
            return albums.first { $0.id == best.key }
        }()
        let videos = prefs.musicVideos ? (p.videos ?? []).map { v -> Track in var v = v; if v.artists.isEmpty { v.artists = [ArtistRef(name: me.name, id: id)] }; return v }.filter(k.ok) : []
        let similar = p.artists.filter { $0.id != id && k.ok($0) }
        let photo = min(240, max(170, width * 0.46))

        VStack(alignment: .leading, spacing: 30) {
            // Header
            VStack(spacing: 14) {
                AMCover(url: p.thumb, size: photo, round: true).shadow(color: .black.opacity(0.35), radius: 18, y: 8)
                Text(me.name).font(.system(size: 32, weight: .bold)).foregroundStyle(.white).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.6)
                HStack(spacing: 22) {
                    circle("info", size: 50, dim: (p.about ?? "").isEmpty) { about = true }.disabled((p.about ?? "").isEmpty)
                    Button { Player.shared.shuffle = false; Player.shared.play(songs) } label: {
                        Image(systemName: "play.fill").font(.system(size: 30, weight: .bold)).foregroundStyle(.black)
                            .frame(width: 70, height: 70).background(.white, in: Circle())
                    }.buttonStyle(Press()).disabled(songs.isEmpty).accessibilityLabel("Play")
                    circle(lib.isFollowing(id) ? "star.fill" : "star", size: 50) { lib.toggleFollow(me) }
                        .accessibilityLabel(lib.isFollowing(id) ? "Unfollow" : "Follow")
                }
            }.frame(maxWidth: .infinity).padding(.top, 20)

            if loading {
                SkeletonRows(count: 5).pageEdge()
            } else if songs.isEmpty && all.isEmpty {
                Text("No kosher music found for this artist.").foregroundStyle(.secondary).frame(maxWidth: .infinity)
            } else {
                // Latest Release + Top Songs side by side when there's room (as on the Duo open), else stacked.
                let wide = width >= 700
                let latestView = latest.map { a in latestRelease(a, cover: wide ? 190 : 150) }
                let top = topSongs(songs, me.name, columns: wide ? 1 : (width >= 560 ? 2 : 1), rows: 4)
                if wide {
                    HStack(alignment: .top, spacing: 30) {
                        if let latestView { latestView.frame(width: min(420, width * 0.38), alignment: .leading) }
                        top.frame(maxWidth: .infinity, alignment: .leading)
                    }.pageEdge()
                } else {
                    if let latestView { latestView.pageEdge() }
                    top.pageEdge()
                }

                if let e = essential {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Essential Albums").font(.title3.bold()).foregroundStyle(.white)
                        let w = min(320, width * 0.62)
                        NavigationLink(value: Route.album(e.id)) {
                            VStack(alignment: .leading, spacing: 2) {
                                AMCover(url: e.thumb, size: w).padding(.bottom, 6)
                                Text(e.title).font(.subheadline.weight(.medium)).foregroundStyle(.white).lineLimit(1)
                                Text(e.year ?? "").font(.subheadline).foregroundStyle(.secondary)
                            }.frame(width: w, alignment: .leading)
                        }.buttonStyle(Press())
                    }.pageEdge()
                }
                shelf("Albums", albums, card)
                shelf("Singles & EPs", singles, card)
                shelf("Live Albums", live, card)
                if !videos.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Music Videos").font(.title3.bold()).foregroundStyle(.white).pageEdge()
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: 12) { ForEach(Array(videos.enumerated()), id: \.offset) { _, v in videoCard(v, width: min(320, width * 0.7)) } }.pageEdge()
                        }
                    }
                }
                if !similar.isEmpty {
                    AMShelf(title: "Similar Artists", all: similar.count > 6 ? similar.map { .artist($0) } : nil) {
                        ForEach(similar.prefix(12)) { AMArtistCard(a: $0, width: card) }
                    }
                }
            }
        }.padding(.bottom, amBottom + 40)
    }

    func circle(_ symbol: String, size: CGFloat, dim: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 20, weight: .semibold)).foregroundStyle(.white.opacity(dim ? 0.35 : 1))
                .frame(width: size, height: size).background(.white.opacity(0.14), in: Circle())
        }.buttonStyle(Press())
    }

    func latestRelease(_ a: AlbumItem, cover: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Latest Release").font(.title3.bold()).foregroundStyle(.white)
            NavigationLink(value: Route.album(a.id)) {
                HStack(alignment: .center, spacing: 14) {
                    AMCover(url: a.thumb, size: cover)
                    VStack(alignment: .leading, spacing: 4) {
                        if let y = a.year, !y.isEmpty { Text(y).font(.subheadline).foregroundStyle(.secondary) }
                        Text(a.kind == "Album" || a.kind == nil ? a.title : "\(a.kind!) - \(a.title)")
                            .font(.headline).foregroundStyle(.white).lineLimit(3).multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(Press())
        }
    }

    func topSongs(_ songs: [Track], _ artist: String, columns: Int, rows: Int) -> some View {
        let shown = Array(songs.prefix(columns * rows))
        return VStack(alignment: .leading, spacing: 6) {
            if songs.count > shown.count {
                NavigationLink(value: Route.allSongs(artist, songs)) {
                    HStack(spacing: 4) {
                        Text("Top Songs").font(.title3.bold()).foregroundStyle(.white)
                        Image(systemName: "chevron.right").font(.subheadline.weight(.bold)).foregroundStyle(.secondary)
                    }
                }.buttonStyle(Press())
            } else {
                Text("Top Songs").font(.title3.bold()).foregroundStyle(.white)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 20, alignment: .top), count: columns), alignment: .leading, spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.offset) { i, t in songRow(t, songs, i) }
            }
        }
    }

    func songRow(_ t: Track, _ list: [Track], _ i: Int) -> some View {
        HStack(spacing: 12) {
            Button { Player.shared.play(list, at: i) } label: {
                HStack(spacing: 12) {
                    AMCover(url: t.thumb, size: 52)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.title).font(.body).foregroundStyle(now.playing(t.id) ? amAccent : Color.white).lineLimit(1)
                        if let a = t.album?.name, !a.isEmpty { Text(a).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(Press())
            Menu { TrackMenu(t: t) } label: {
                Image(systemName: "ellipsis").font(.system(size: 16, weight: .bold)).foregroundStyle(.white.opacity(0.8)).frame(width: 34, height: 44).contentShape(Rectangle())
            }
        }
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.1)).frame(height: 0.5).padding(.leading, 64) }
    }

    @ViewBuilder func shelf(_ title: String, _ list: [AlbumItem], _ card: CGFloat) -> some View {
        if !list.isEmpty {
            let sorted = list.sorted { ($0.year ?? "") > ($1.year ?? "") }
            AMShelf(title: title, all: sorted.count > 4 ? sorted.map { .album($0) } : nil) {
                ForEach(sorted.prefix(12)) { a in
                    NavigationLink(value: Route.album(a.id)) {
                        VStack(alignment: .leading, spacing: 2) {
                            AMCover(url: a.thumb, size: card).padding(.bottom, 6)
                            Text(a.title).font(.subheadline.weight(.medium)).foregroundStyle(.white).lineLimit(1)
                            Text(a.year ?? "").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }.frame(width: card, alignment: .leading)
                    }.buttonStyle(Press())
                }
            }
        }
    }

    func videoCard(_ t: Track, width: CGFloat) -> some View {
        Button { Player.shared.watch(t) } label: {
            VStack(alignment: .leading, spacing: 4) {
                RemoteImage(url: artURL("https://i.ytimg.com/vi/\(t.id)/hqdefault.jpg")) { $0.resizable().scaledToFill() } placeholder: { amCard }
                    .frame(width: width, height: width * 9 / 16).clipShape(RoundedRectangle(cornerRadius: amRadius, style: .continuous))
                Text(t.title).font(.subheadline.weight(.medium)).foregroundStyle(.white).lineLimit(1)
                Text(t.artistLine).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }.frame(width: width, alignment: .leading)
        }.buttonStyle(Press()).contextMenu { TrackMenu(t: t) }
    }
}

// MARK: Home's "We Recommend" guide card

/// A big card for one kosher artist, a different one each day (from the artists you follow and the home page's
/// artists), opening their page. Like Apple Music's "A Guide to …" cards, but made only from the real artist page.
struct AMGuideCard: View {
    let a: ArtistItem; let width: CGFloat
    @LabState private var tint = Color(white: 0.3)
    var body: some View {
        NavigationLink(value: Route.artist(a.id, a.name)) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("A Guide to").font(.title3.bold()).foregroundStyle(.white)
                    Text(a.name).font(.title3.bold()).foregroundStyle(.white.opacity(0.75)).lineLimit(2)
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                RemoteImage(url: artURL(a.thumb, 544)) { $0.resizable().scaledToFill() } placeholder: { amCard }
                    .frame(width: width - 28, height: width * 0.62).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 2) {
                    Text("We Recommend").font(.subheadline).foregroundStyle(.white.opacity(0.7))
                    Text("A Guide to \(a.name)").font(.headline).foregroundStyle(.white).lineLimit(2)
                    Text("Top songs, albums and more.").font(.subheadline).foregroundStyle(.white.opacity(0.7)).lineLimit(2)
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: width, height: width * 4 / 3)
            .background(LinearGradient(colors: [tint.opacity(0.9), tint.opacity(0.55)], startPoint: .top, endPoint: .bottom))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(Press())
        .task { if let c = await Theme.shared.deepColor(a.thumb) { withAnimation(.easeOut(duration: 0.3)) { tint = c } } }
    }
}
