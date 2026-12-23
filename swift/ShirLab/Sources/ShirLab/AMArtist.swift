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
        NavigationLink(value: Route.guide(a.id, a.name)) {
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
                    Text("The story so far, in songs and albums.").font(.subheadline).foregroundStyle(.white.opacity(0.7)).lineLimit(2)
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: width, height: width * 4 / 3)
            .background(LinearGradient(colors: [tint.opacity(0.9), tint.opacity(0.55)], startPoint: .top, endPoint: .bottom))
            .overlay(alignment: .topTrailing) { ShirMark() }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(Press())
        .task { if let c = await Theme.shared.deepColor(a.thumb) { withAnimation(.easeOut(duration: 0.3)) { tint = c } } }
    }
}

// MARK: "A Guide to …" page
//
// Apple Music's guides are written by its editors. Shir doesn't make facts up, so its guide is built from what's
// real: the artist's own bio on YouTube Music (usually from Wikipedia), split into chapters, and the artist's
// releases in order of year, each chapter with the songs and albums from those years. The chapter headings only
// name the years; nothing is claimed that the bio and the release dates don't say.

struct AMGuidePage: View {
    let id: String; let name: String
    @ObservedObject var k = Kosher.shared
    @ObservedObject var now = NowID.shared
    @ObservedObject var store = GuideStore.shared
    @LabState private var page: ArtistPage?
    @LabState private var failed = false
    @LabState private var tint = Color(white: 0.25)
    @LabState private var open: Set<Int> = []

    var body: some View {
        GeometryReader { g in
            let card = AMSize(width: g.size.width).card(height: g.size.height)
            ScrollView {
                if let p = page { content(p, width: g.size.width, card: card) }
                else if failed { Text("Couldn't load this guide.").foregroundStyle(.secondary).padding(.top, 120).frame(maxWidth: .infinity) }
                else { ProgressView().padding(.top, 160).frame(maxWidth: .infinity) }
            }
        }
        .background(amInk)
        .navigationTitle("").navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .task {
            GuideStore.shared.load()
            do {
                var p = try await Backend.shared.artist(id)
                withAnimation(.easeOut(duration: 0.25)) { page = p }
                if let c = await Theme.shared.deepColor(p.thumb) { withAnimation(.easeOut(duration: 0.4)) { tint = c } }
                if p.pendingVideos != nil { p = await Backend.shared.artistMore(id, p); withAnimation { page = p } }
            } catch { if !Task.isCancelled { failed = true } }
        }
    }

    struct Chapter { var years: String; var text: String?; var songs: [Track]; var albums: [AlbumItem] }

    /// The bio in paragraphs (or, for one long paragraph, groups of about three sentences), without its source line.
    static func paragraphs(_ about: String) -> [String] {
        let body = about.replacingOccurrences(of: #"\s*(From Wikipedia.*|Wikipedia)$"#, with: "", options: .regularExpression)
        var paras = body.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.count > 40 }
        if paras.count <= 1, let one = paras.first {
            var sentences: [String] = []
            one.enumerateSubstrings(in: one.startIndex..., options: .bySentences) { s, _, _, _ in if let s { sentences.append(s.trimmingCharacters(in: .whitespaces)) } }
            paras = stride(from: 0, to: sentences.count, by: 3).map { sentences[$0 ..< min(sentences.count, $0 + 3)].joined(separator: " ") }
        }
        return paras
    }

    /// Releases in up to four chapters by year, oldest first, each with its songs (from the top songs) and albums.
    static func chapters(_ albums: [AlbumItem], _ songs: [Track], _ paras: [String]) -> [Chapter] {
        let dated = albums.filter { Int($0.year ?? "") != nil }.sorted { ($0.year ?? "") < ($1.year ?? "") }
        guard !dated.isEmpty else { return [] }
        let n = min(4, max(1, dated.count / 2))
        let per = Int((Double(dated.count) / Double(n)).rounded(.up))
        var out: [Chapter] = []
        for (ci, start) in stride(from: 0, to: dated.count, by: per).enumerated() {
            let part = Array(dated[start ..< min(dated.count, start + per)])
            let ids = Set(part.map(\.id))
            let first = part.first?.year ?? "", last = part.last?.year ?? ""
            out.append(Chapter(years: first == last ? first : "\(first)–\(last)",
                               text: ci + 1 < paras.count ? paras[ci + 1] : nil,
                               songs: songs.filter { ids.contains($0.album?.id ?? "") },
                               albums: part.reversed()))
        }
        return out
    }

    /// A written guide's chapters: its text, the songs it names (matched to the artist's songs by title) and the
    /// releases from its years.
    static func chapters(_ g: WrittenGuide, _ albums: [AlbumItem], _ songs: [Track]) -> [Chapter] {
        g.chapters.map { c in
            let want = c.songs.map(GuideStore.key).filter { !$0.isEmpty }
            let picked = songs.filter { t in let k = GuideStore.key(t.title); return want.contains { k == $0 || k.hasPrefix($0) || $0.hasPrefix(k) && k.count > 3 } }
            var inYears: [AlbumItem] = []
            if let y = c.years { let r = y.split(separator: "-").compactMap { Int($0) }
                if r.count == 2 { inYears = albums.filter { Int($0.year ?? "").map { (r[0]...r[1]).contains($0) } ?? false }.sorted { ($0.year ?? "") > ($1.year ?? "") } } }
            let albumSongs = songs.filter { t in inYears.contains { $0.id == t.album?.id } && !picked.contains(t) }
            return Chapter(years: c.title, text: c.text, songs: Array((picked + albumSongs).prefix(6)), albums: inYears)
        }
    }

    @ViewBuilder func content(_ p: ArtistPage, width: CGFloat, card: CGFloat) -> some View {
        let artist = p.name.isEmpty ? name : p.name
        let songs = p.songs.filter(k.ok)
        let albums = p.albums.map { a -> AlbumItem in var a = a; if a.artists.isEmpty { a.artists = [ArtistRef(name: artist, id: id)] }; return a }.filter(k.ok)
        let written = GuideStore.shared.guide(for: artist) ?? GuideStore.shared.guide(for: name)
        let paras = written.map { [$0.intro] + $0.chapters.map(\.text) } ?? Self.paragraphs(p.about ?? "")
        let chapters = written.map { Self.chapters($0, albums, songs) } ?? Self.chapters(albums, songs, paras)
        let similar = p.artists.filter { $0.id != id && k.ok($0) }

        VStack(alignment: .leading, spacing: 28) {
            // Cover: the photo on its own colour, then the title.
            VStack(spacing: 0) {
                RemoteImage(url: artURL(p.thumb, 1080)) { $0.resizable().scaledToFill() } placeholder: { amCard }
                    .frame(width: min(width - 48, 560), height: min(width - 48, 560) * 0.56, alignment: .top)
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .padding(.vertical, 28)
            }.frame(maxWidth: .infinity).background(LinearGradient(colors: [tint, tint.opacity(0.6)], startPoint: .top, endPoint: .bottom))

            VStack(alignment: .leading, spacing: 14) {
                Text("A Guide to \(artist)").font(.system(size: 34, weight: .bold)).foregroundStyle(.white)
                if let intro = paras.first { Text(intro).font(.title3).foregroundStyle(.white.opacity(0.9)) }
                Button { Player.shared.shuffle = false; Player.shared.play(songs) } label: {
                    Label("Play the Essentials", systemImage: "play.fill").font(.headline).foregroundStyle(.black)
                        .padding(.horizontal, 20).padding(.vertical, 12).background(.white, in: Capsule())
                }.buttonStyle(Press()).disabled(songs.isEmpty)
            }.pageEdge()

            if !songs.isEmpty {
                section("The Essentials", text: nil, songs: Array(songs.prefix(10)), all: songs, albums: [], card: card, width: width)
            }
            ForEach(Array(chapters.enumerated()), id: \.offset) { i, c in
                section(c.years, text: c.text, songs: c.songs, all: songs, albums: c.albums, card: card, width: width, index: i)
            }
            // Any bio left over after the chapters.
            if paras.count > chapters.count + 1 {
                VStack(alignment: .leading, spacing: 10) {
                    Text("More About \(artist)").font(.title2.bold()).foregroundStyle(.white)
                    ForEach(Array(paras.dropFirst(chapters.count + 1).enumerated()), id: \.offset) { _, t in Text(t).font(.body).foregroundStyle(.white.opacity(0.85)) }
                }.pageEdge()
            }
            if !(p.videos ?? []).isEmpty, Prefs.shared.musicVideos {
                let v = (p.videos ?? []).filter(k.ok)
                if !v.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Music Videos").font(.title2.bold()).foregroundStyle(.white).pageEdge()
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 12) { ForEach(v, id: \.id) { t in AMArtistPage(id: id, name: name).videoCard(t, width: min(320, width * 0.7)) } }.pageEdge()
                        }
                    }
                }
            }
            if !similar.isEmpty {
                AMShelf(title: "Go Deeper: Similar Artists") { ForEach(similar.prefix(12)) { AMArtistCard(a: $0, width: card) } }
            }
            NavigationLink(value: Route.artist(id, artist)) {
                HStack { Text("Go to \(artist)'s page"); Spacer(); Image(systemName: "chevron.right") }
                    .font(.headline).foregroundStyle(.white).padding(16).background(amCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }.buttonStyle(Press()).pageEdge()
            if written != nil {
                Text("Written for Shir from Wikipedia and interviews.").font(.footnote).foregroundStyle(.secondary).pageEdge()
            } else if !(p.about ?? "").isEmpty {
                Text("Written parts are \(artist)'s bio on YouTube Music.").font(.footnote).foregroundStyle(.secondary).pageEdge()
            }
        }.padding(.bottom, amBottom + 40)
    }

    @ViewBuilder func section(_ title: String, text: String?, songs: [Track], all: [Track], albums: [AlbumItem], card: CGFloat, width: CGFloat, index: Int = -1) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.bold()).foregroundStyle(.white).pageEdge()
            if let text {
                VStack(alignment: .leading, spacing: 4) {
                    Text(text).font(.body).foregroundStyle(.white.opacity(0.85)).lineLimit(open.contains(index) ? nil : 6)
                    if text.count > 320 && !open.contains(index) {
                        Button("MORE") { withAnimation { _ = open.insert(index) } }.font(.footnote.weight(.bold)).foregroundStyle(.white)
                    }
                }.pageEdge()
            }
            if !songs.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 20, alignment: .top), count: width >= 700 ? 2 : 1), alignment: .leading, spacing: 0) {
                    ForEach(Array(songs.enumerated()), id: \.offset) { _, t in
                        AMArtistPage(id: id, name: name).songRow(t, songs, songs.firstIndex(of: t) ?? 0)
                    }
                }.pageEdge()
            }
            if !albums.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(albums) { a in
                            NavigationLink(value: Route.album(a.id)) {
                                VStack(alignment: .leading, spacing: 2) {
                                    AMCover(url: a.thumb, size: card).padding(.bottom, 6)
                                    Text(a.title).font(.subheadline.weight(.medium)).foregroundStyle(.white).lineLimit(1)
                                    Text([a.kind ?? "Album", a.year ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                }.frame(width: card, alignment: .leading)
                            }.buttonStyle(Press())
                        }
                    }.pageEdge()
                }
            }
        }
    }
}

// MARK: Written guides

/// "A Guide to …" write-ups, researched and written for Shir (from Wikipedia and interviews), kept in guides.json on
/// shirmusic.web.app so new guides arrive without an app update. The app only shows a guide card for an artist who
/// has one. Each chapter lists song titles to show and the years whose releases belong to it.
struct WrittenGuide: Codable { var names: [String]; var intro: String; var chapters: [Chapter]
    struct Chapter: Codable { var title: String; var years: String?; var text: String; var songs: [String] } }

@MainActor final class GuideStore: ObservableObject {
    static let shared = GuideStore()
    @Published private(set) var guides: [WrittenGuide] = []
    private var loaded = false
    private let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("guides.json")
    init() { if let d = try? Data(contentsOf: cache), let g = try? JSONDecoder().decode(Box.self, from: d) { guides = g.guides } }
    struct Box: Codable { var guides: [WrittenGuide] }
    func load() {
        guard !loaded else { return }; loaded = true
        Task {
            guard let u = URL(string: "https://shirmusic.web.app/guides.json"),
                  let (d, r) = try? await URLSession.shared.data(from: u), (r as? HTTPURLResponse)?.statusCode == 200,
                  let g = try? JSONDecoder().decode(Box.self, from: d) else { return }
            try? d.write(to: cache); guides = g.guides
        }
    }
    static func key(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
    func guide(for name: String) -> WrittenGuide? { let k = Self.key(name); return guides.first { $0.names.contains { Self.key($0) == k } } }
}
