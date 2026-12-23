import SwiftUI
import ShirKosher

enum Route: Hashable { case album(AlbumItem), artist(ArtistItem), everything(ArtistItem), mix(Mix), list(String, [Track], playlist: Bool) }

// MARK: Pieces

struct Heading: View { var t: String; init(_ t: String) { self.t = t }
    var body: some View { Text(t).font(.apple(24, .semibold)).tracking(-0.4).foregroundStyle(UI.ink).padding(.top, 22).frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader) } }
struct Pill: View { var title: String; var icon: String? = nil; var filled = true; var on = true; var action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) { if let icon { Image(systemName: icon).font(.apple(14, .semibold)) }; Text(title).monospacedDigit() }.font(.apple(17)).tracking(-0.37).lineLimit(1)
                .foregroundStyle(filled ? (on ? .white : UI.soft) : UI.link).padding(.horizontal, 22).padding(.vertical, 11).frame(minHeight: 44)
                .background { if filled { Capsule().fill(on ? UI.fill : UI.off) } else { Capsule().stroke(UI.link, lineWidth: 1) } }
        }.buttonStyle(Press()).disabled(!on)
    }
}
struct AddAll: View { var picks: [Pick]; var title: String? = nil
    @ObservedObject var sync = Sync.shared
    var body: some View {
        let all = sync.hasAll(picks.map(\.track))
        Pill(title: all ? "Added" : title ?? (picks.count == 1 ? "Add song" : "Add all \(picks.count) songs"), icon: all ? "checkmark" : nil, filled: !all, on: !sync.running && !picks.isEmpty) {
            if all { sync.removeSongs(picks.map(\.track)) } else { sync.add(picks) }
        }
    }
}
struct SongRow: View { var pick: Pick; var lead = 0; var note: String? = nil; var art = true
    @ObservedObject var sync = Sync.shared
    var body: some View {
        let on = sync.has(pick.track)
        Button { if on { sync.removeSong(pick.track) } else { sync.add([pick]) } } label: {
            HStack(spacing: 14) {
                if lead > 0 { Text("\(lead)").font(.apple(17)).monospacedDigit().foregroundStyle(UI.soft).frame(width: 26) } else if art { Art(thumb: pick.track.art, size: 48) }
                VStack(alignment: .leading, spacing: 3) {
                    Text(pick.track.title).font(.apple(17)).tracking(-0.37).foregroundStyle(UI.ink).lineLimit(1)
                    Text(note ?? pick.track.artistLine).font(.apple(14)).tracking(-0.22).foregroundStyle(UI.soft).lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: on ? "checkmark.circle.fill" : "plus").font(.apple(on ? 22 : 18)).foregroundStyle(UI.link).frame(width: 32, height: 44)
            }.padding(.vertical, 4).contentShape(Rectangle())
        }.buttonStyle(Press()).disabled(sync.running)
        .overlay(alignment: .bottom) { UI.line.frame(height: 0.5).padding(.leading, lead > 0 ? 40 : art ? 62 : 0) }
        .accessibilityLabel("\(pick.track.title), \(pick.track.artistLine)").accessibilityValue(on ? "Added" : "Not added").accessibilityHint(on ? "Takes it off the list" : "Adds it to the list")
    }
}
struct Art: View { var thumb: String; var size: CGFloat; var round = false
    var body: some View {
        RemoteImage(url: artURL(thumb, size > 100 ? 544 : 160)) { $0.resizable().scaledToFill() } placeholder: { ZStack { UI.card; Image(systemName: round ? "music.mic" : "music.note").font(.system(size: size * 0.3)).foregroundStyle(UI.soft) } }
            .frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: round ? size / 2 : size > 100 ? 11 : 6, style: .continuous)).accessibilityHidden(true)
    }
}
/// A playlist's cover: four of its songs' covers, or its name while they're being found.
struct MixArt: View { var mix: Mix; var songs: [Track]; var size: CGFloat
    var body: some View {
        var seen = Set<String>(); let a = songs.map(\.art).filter { seen.insert(String($0.prefix { $0 != "=" })).inserted }
        Group {
            if a.count >= 4 { VStack(spacing: 0) { ForEach(0..<2, id: \.self) { r in HStack(spacing: 0) { ForEach(0..<2, id: \.self) { c in cell(a[r * 2 + c], size / 2) } } } } }
            else if let f = a.first { cell(f, size) }
            else { ZStack(alignment: .bottomLeading) { UI.card; Text(mix.title).font(.apple(size * 0.13, .semibold)).tracking(-0.4).foregroundStyle(UI.ink).padding(14) } }
        }.frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous)).accessibilityHidden(true)
    }
    private func cell(_ u: String, _ s: CGFloat) -> some View { RemoteImage(url: artURL(u, 300)) { $0.resizable().scaledToFill() } placeholder: { UI.card }.frame(width: s, height: s).clipped() }
}
struct Shelf<C: View>: View { @ViewBuilder var c: () -> C
    var body: some View { ScrollView(.horizontal, showsIndicators: false) { LazyHStack(alignment: .top, spacing: 16) { c() }.padding(.horizontal, 20) }.padding(.horizontal, -20) } }
struct ShelfTile<A: View>: View { var title: String; var sub: String; var width: CGFloat = 156; var center = false; @ViewBuilder var art: () -> A
    var body: some View {
        VStack(alignment: center ? .center : .leading, spacing: 3) {
            art().padding(.bottom, 6)
            Text(title).font(.apple(14, .semibold)).tracking(-0.22).foregroundStyle(UI.ink).lineLimit(2).multilineTextAlignment(center ? .center : .leading)
            if !sub.isEmpty { Text(sub).font(.apple(14)).tracking(-0.22).foregroundStyle(UI.soft).lineLimit(1) }
        }.frame(width: width, alignment: center ? .center : .leading)
    }
}
struct Canvas<C: View>: View { @ViewBuilder var c: () -> C       // a page: scrolls, readable width on big screens, send bar underneath
    var body: some View {
        ScrollView { LazyVStack(alignment: .leading, spacing: 0) { c() }.padding(.horizontal, 20).padding(.bottom, 24).frame(maxWidth: 900).frame(maxWidth: .infinity) }
            .background(UI.bg.ignoresSafeArea()).safeAreaInset(edge: .bottom) { SendBar() }
    }
}
struct Wait: View { var t: String; var body: some View { HStack(spacing: 10) { ProgressView(); Text(t).font(.apple(17)).foregroundStyle(UI.soft) }.frame(maxWidth: .infinity).padding(.vertical, 30) } }

// MARK: Music

struct MusicTab: View {
    @ObservedObject var nav = Nav.shared
    @ObservedObject var acct = Account.shared
    @ObservedObject var kosher = Kosher.shared
    @ObservedObject var backend = Backend.shared
    @ObservedObject var suggest = Suggest.shared
    @LabState var q = ""
    @LabState private var asked = ""
    @LabState private var r: SearchResults?
    @LabState private var busy = false
    @LabState private var failed = false
    @LabState private var deeper = false
    private var typed: String { q.trimmingCharacters(in: .whitespaces) }
    var body: some View {
        NavigationStack(path: $nav.path) {
            Canvas { if typed.isEmpty { home } else { results } }
                .scrollDismissesKeyboard(.immediately)
                .navigationTitle("Music")
                .searchable(text: $q, placement: .navigationBarDrawer(displayMode: .always), prompt: "Songs, albums or singers").autocorrectionDisabled()
                .onSubmit(of: .search) { Task { await search(q) } }
                .task(id: q) { try? await Task.sleep(nanoseconds: 450_000_000); if !Task.isCancelled { await search(q) } }
                .refreshable { await acct.refresh(); await suggest.plays() }
                .navigationDestination(for: Route.self) { r in
                    switch r { case let .artist(a): ArtistView(c: Catalog.of(a)); case let .everything(a): EverythingView(c: Catalog.of(a)); default: ListPage(route: r) }
                }
                .onAppear { suggest.start() }
                .onChange(of: nav.query) { _, n in q = n }
        }
    }
    @ViewBuilder private var home: some View {
        DeviceChip().padding(.top, 8)
        if !suggest.forYou.isEmpty { Heading("From your listening").padding(.bottom, 12); Shelf { ForEach(suggest.forYou) { mix($0) } } }
        Heading("Suggested playlists").padding(.bottom, 12)
        Shelf { ForEach(Suggest.themes) { mix($0) } }
        Heading("Singers’ essentials").padding(.bottom, 12)
        Shelf { ForEach(suggest.essentials) { mix($0) } }
        let l = acct.lib, liked = l.liked.filter(kosher.ok), down = l.downloads.filter(kosher.ok), lists = l.playlists.map { ($0, $0.tracks.filter(kosher.ok)) }.filter { !$0.1.isEmpty }
        if !liked.isEmpty || !down.isEmpty || !lists.isEmpty {
            Heading("Your Shir library").padding(.bottom, 6)
            if !liked.isEmpty { listRow("Liked songs", "heart", liked, false) }
            if !down.isEmpty { listRow("Downloaded in Shir", "arrow.down.circle", down, false) }
            ForEach(lists, id: \.0.id) { p, t in listRow(p.name, "music.note.list", t, true) }
        } else if acct.loading { Wait(t: "Getting your Shir library…") }
        let f = l.followed.filter(kosher.ok)
        if !f.isEmpty {
            Heading("Singers you follow").padding(.bottom, 12)
            Shelf { ForEach(f) { a in NavigationLink(value: Route.artist(a)) { ShelfTile(title: a.name, sub: "", width: 112, center: true) { Art(thumb: a.thumb, size: 112, round: true) } }.buttonStyle(Press()) } }
        }
    }
    private func mix(_ m: Mix) -> some View {
        NavigationLink(value: Route.mix(m)) { ShelfTile(title: m.title, sub: m.sub) { MixArt(mix: m, songs: { if case let .played(t) = m.kind { t } else { suggest.ready[m.id] ?? [] } }(), size: 156) } }.buttonStyle(Press())
    }
    private func listRow(_ n: String, _ icon: String, _ t: [Track], _ p: Bool) -> some View {
        NavigationLink(value: Route.list(n, t, playlist: p)) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.apple(20)).foregroundStyle(UI.link).frame(width: 30)
                Text(n).font(.apple(17)).tracking(-0.37).foregroundStyle(UI.ink).lineLimit(1); Spacer()
                Text("\(t.count)").font(.apple(17)).monospacedDigit().foregroundStyle(UI.soft); Image(systemName: "chevron.right").font(.apple(13, .semibold)).foregroundStyle(UI.soft)
            }.frame(minHeight: 52).contentShape(Rectangle())
        }.buttonStyle(Press()).overlay(alignment: .bottom) { UI.line.frame(height: 0.5).padding(.leading, 44) }.accessibilityLabel("\(n), \(UI.songs(t.count))")
    }
    @ViewBuilder private var results: some View {
        if asked != typed { ForEach(kosher.suggest(typed).prefix(4), id: \.self) { n in Button { q = n } label: { HStack(spacing: 14) { Image(systemName: "magnifyingglass").foregroundStyle(UI.soft); Text(n).foregroundStyle(UI.ink); Spacer() }.font(.apple(17)).frame(minHeight: 48).contentShape(Rectangle()) }.buttonStyle(Press()) } }
        if let r, !r.songs.isEmpty || !r.albums.isEmpty || !r.artists.isEmpty {
            if !r.artists.isEmpty { Heading("Singers").padding(.bottom, 12); Shelf { ForEach(r.artists) { a in NavigationLink(value: Route.artist(a)) { ShelfTile(title: a.name, sub: "", width: 112, center: true) { Art(thumb: a.thumb, size: 112, round: true) } }.buttonStyle(Press()) } } }
            if !r.albums.isEmpty { Heading("Albums").padding(.bottom, 12); AlbumShelf(list: r.albums, singer: true) }
            if deeper { HStack(spacing: 10) { ProgressView(); Text("Looking for more…").font(.apple(14)).foregroundStyle(UI.soft) }.padding(.top, 16) }
            if !r.songs.isEmpty { Heading("Songs").padding(.bottom, 6); ForEach(r.songs) { SongRow(pick: Pick(track: $0, album: $0.album?.name ?? "")) } }
        } else if failed { Empty(icon: "wifi.exclamationmark", title: "Couldn't search", text: "Check this iPhone's internet, then try again.") }
        else if busy || deeper || !backend.ready || asked != typed { Wait(t: "Searching…") }
        else { Empty(icon: "magnifyingglass", title: "Nothing kosher found", text: "Try the singer's name, or check the spelling.") }
    }
    /// Every word typed (or its beginning) is in the name; small words don't count.
    static func fits(_ name: String, _ q: String) -> Bool {
        func words(_ s: String) -> [String] {
            String(String.UnicodeScalarView(s.lowercased().decomposedStringWithCanonicalMapping.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? $0 : CharacterSet.nonBaseCharacters.contains($0) ? "\u{200B}" : " " }))
                .replacingOccurrences(of: "\u{200B}", with: "").split(separator: " ").map(String.init).filter { !["the", "of", "a", "and", "vol", "volume"].contains($0) }
        }
        let w = words(name), t = words(q); return !t.isEmpty && t.allSatisfy { x in w.contains { $0.hasPrefix(x) } }
    }
    static func ranked(_ l: [AlbumItem], _ q: String) -> [AlbumItem] {
        let k = songKey(q); func score(_ a: AlbumItem) -> Int { songKey(a.title) == k ? 0 : fits(a.title, q) ? 1 : 2 }
        return l.enumerated().sorted { (score($0.element), $0.offset) < (score($1.element), $1.offset) }.map(\.element)
    }
    private func search(_ s: String) async {
        let s = s.trimmingCharacters(in: .whitespaces); guard s.count > 1 else { r = nil; asked = ""; return }
        guard s != asked || failed else { return }
        busy = true; failed = false; defer { if s == typed { busy = false } }
        await kosher.settled()
        do {
            async let all = Backend.shared.search(s, nil); async let more = Backend.shared.search(s, "song"); async let discs = Backend.shared.search(s, "album"); async let people = Backend.shared.search(s, "artist")
            var x = try await all; let m = (try? await more)?.songs ?? []
            // YouTube's mixed list often leaves the singer off an album, and then the filter can't allow it. The album search has him.
            var named = (try? await discs)?.albums ?? []; let known = Set(named.map(\.id))
            for a in x.albums where !known.contains(a.id) {
                var a = a
                if a.artists.isEmpty, let p = try? await Backend.shared.album(a.id) { a.artists = p.artists; if a.kind == nil { a.kind = p.kind } }
                named.append(a)
            }
            let gotPeople = Set(x.artists.map(\.id)); x.artists += ((try? await people)?.artists ?? []).filter { !gotPeople.contains($0.id) }
            guard s == typed else { return }
            var songs = (x.songs + m.filter { t in !x.songs.contains { $0.id == t.id } }).filter(kosher.ok)
            var albums = named.filter(kosher.ok)
            // Shir's own list of every kosher singer's albums, for the ones YouTube ranks too low to show.
            do { let have = Set(albums.map(\.id)); albums += AlbumIndex.shared.find(s, 20, kosher.ok).filter { !have.contains($0.id) } }
            func show() { r = SearchResults(songs: songs.filter { $0.videoType != "video" }, albums: Array(Self.ranked(albums, s).prefix(20)), artists: Array(x.artists.filter(kosher.ok).prefix(8))); asked = s }
            show()
            // A name like "Whispers of the Heart" is mostly other people's music, which hides the kosher albums far down YouTube's list.
            // So: ask again for Jewish music, then look through everything the likeliest singers have out.
            deeper = true; defer { if s == typed { deeper = false } }
            async let j1 = Backend.shared.search(s + " jewish", "album"); async let j2 = Backend.shared.search(s + " jewish music", "song")
            let ja = ((try? await j1)?.albums ?? []).filter(kosher.ok), js = ((try? await j2)?.songs ?? []).filter(kosher.ok)
            guard s == typed else { return }
            func add(_ l: [AlbumItem]) { let have = Set(albums.map(\.id)); var new = Set<String>(); albums += l.filter { !have.contains($0.id) && new.insert($0.id).inserted } }
            add(ja.filter { Self.fits($0.title, s) || $0.artists.contains { Self.fits($0.name, s) } })
            songs += js.filter { t in !songs.contains { $0.id == t.id } && (Self.fits(t.title, s) || Self.fits(t.album?.name ?? "", s) || Self.fits(t.artistLine, s)) }
            var likely: [String: (a: ArtistRef, n: Int)] = [:]
            func count(_ l: [ArtistRef], _ hit: Bool) { for a in l where !a.id.isEmpty { likely[a.id] = (a, (likely[a.id]?.n ?? 0) + (hit ? 3 : 1)) } }
            for a in albums + ja { count(a.artists, Self.fits(a.title, s)) }
            for t in songs + js { count(t.artists, Self.fits(t.title, s) || Self.fits(t.album?.name ?? "", s)) }
            for (a, _) in likely.values.sorted(by: { $0.n > $1.n }).prefix(4) where kosher.ok(ArtistItem(id: a.id, name: a.name, thumb: "")) {
                guard let p = try? await Backend.shared.artist(a.id) else { continue }
                guard s == typed else { return }
                add(p.albums.filter { Self.fits($0.title, s) }.map { x in var x = x; if x.artists.isEmpty { x.artists = [a] }; return x }.filter(kosher.ok)); show()
            }
            show()
        } catch { if !Task.isCancelled, s == typed { failed = true; asked = s; r = nil } }
    }
}
struct AlbumShelf: View { var list: [AlbumItem]; var singer = false
    var body: some View { Shelf { ForEach(list) { a in NavigationLink(value: Route.album(a)) { ShelfTile(title: a.title, sub: singer ? a.artists.map(\.name).joined(separator: ", ") : a.year ?? "") { Art(thumb: a.thumb, size: 156) } }.buttonStyle(Press()) } } } }

// MARK: Singer

struct ArtistView: View {
    @ObservedObject var c: Catalog
    @ObservedObject var kosher = Kosher.shared
    @Environment(\.horizontalSizeClass) private var wide
    var body: some View {
        Canvas {
            let photo = c.page.map { $0.thumb.isEmpty ? c.artist.thumb : $0.thumb } ?? c.artist.thumb
            let name = Text(c.page?.name.isEmpty == false ? c.page!.name : c.artist.name).font(.apple(40, .semibold)).tracking(-0.6).foregroundStyle(UI.ink).lineLimit(2).minimumScaleFactor(0.6)
            Group {
                if wide == .regular { HStack(spacing: 32) { Art(thumb: photo, size: 240, round: true); VStack(alignment: .leading, spacing: 14) { name; facts; buttons } ; Spacer(minLength: 0) } }
                else { VStack(spacing: 14) { Art(thumb: photo, size: 200, round: true); name.multilineTextAlignment(.center); facts; buttons }.frame(maxWidth: .infinity) }
            }.padding(.vertical, 24).padding(.horizontal, 20).background(UI.card.padding(.top, -600)).padding(.horizontal, -20)
            if c.failed {
                Empty(icon: "wifi.exclamationmark", title: "Couldn't open this singer", text: "Check this iPhone's internet."); Pill(title: "Try again") { c.load(again: true) }.frame(maxWidth: .infinity)
            } else {
                Heading("Top songs").padding(.bottom, 6)
                if c.page == nil { ForEach(0..<5, id: \.self) { _ in blank } } else { ForEach(c.top) { SongRow(pick: $0, note: $0.album.isEmpty ? nil : $0.album) } }
                if c.page == nil || (c.releases.isEmpty && !c.done) { Heading("Albums").padding(.bottom, 12); HStack(spacing: 16) { ForEach(0..<2, id: \.self) { _ in RoundedRectangle(cornerRadius: 11).fill(UI.card).frame(width: 156, height: 156) } }.accessibilityHidden(true) }
                if !c.albums.isEmpty { Heading("Albums").padding(.bottom, 12); AlbumShelf(list: c.albums) }
                if !c.singles.isEmpty { Heading("Singles and EPs").padding(.bottom, 12); AlbumShelf(list: c.singles) }
                let like = (c.page?.artists ?? []).filter { $0.id != c.artist.id && kosher.ok($0) }
                if !like.isEmpty { Heading("Similar singers").padding(.bottom, 12); Shelf { ForEach(like) { a in NavigationLink(value: Route.artist(a)) { ShelfTile(title: a.name, sub: "", width: 112, center: true) { Art(thumb: a.thumb, size: 112, round: true) } }.buttonStyle(Press()) } } }
            }
        }.navigationBarTitleDisplayMode(.inline).onAppear { c.load() }
    }
    private var facts: some View {
        Text(c.page == nil || c.failed ? " " : c.done ? UI.join([c.albums.isEmpty ? "" : c.albums.count == 1 ? "1 album" : "\(c.albums.count) albums", c.singles.isEmpty ? "" : c.singles.count == 1 ? "1 single" : "\(c.singles.count) singles", UI.songs(c.count)]) : "Checking \(c.checked) of \(max(c.releases.count, 1)) releases…")
            .font(.apple(17)).tracking(-0.37).monospacedDigit().foregroundStyle(UI.soft)
    }
    @ViewBuilder private var buttons: some View {
        HStack(spacing: 12) {
            if c.done { AddAll(picks: c.picks) } else { Pill(title: "Counting songs…", on: false) {} }
            NavigationLink(value: Route.everything(c.artist)) { Text("See all").font(.apple(17)).tracking(-0.37).foregroundStyle(UI.link).padding(.horizontal, 22).frame(minHeight: 44).background { Capsule().stroke(UI.link, lineWidth: 1) } }.buttonStyle(Press())
        }
    }
    private var blank: some View { HStack(spacing: 14) { RoundedRectangle(cornerRadius: 6).fill(UI.card).frame(width: 48, height: 48); VStack(alignment: .leading, spacing: 7) { Capsule().fill(UI.card).frame(width: 150, height: 13); Capsule().fill(UI.card).frame(width: 90, height: 11) }; Spacer() }.padding(.vertical, 4).accessibilityHidden(true) }
}
struct EverythingView: View {
    @ObservedObject var c: Catalog
    var body: some View {
        Canvas {
            if !c.done { if c.failed { Empty(icon: "wifi.exclamationmark", title: "Couldn't get the songs", text: "Check this iPhone's internet."); Pill(title: "Try again") { c.load(again: true) }.frame(maxWidth: .infinity) } else { Wait(t: "Checking \(c.checked) of \(max(c.releases.count, 1)) releases…") } }
            else {
                HStack { Text(UI.songs(c.count)).font(.apple(17)).foregroundStyle(UI.soft); Spacer(); AddAll(picks: c.picks) }.padding(.top, 8)
                if c.missed > 0 { Button("\(c.missed == 1 ? "1 release" : "\(c.missed) releases") didn't open. Try again") { c.load(again: true) }.font(.apple(14)).padding(.top, 8) }
                ForEach(c.groups) { g in
                    HStack(spacing: 14) {
                        Art(thumb: g.thumb, size: 60)
                        VStack(alignment: .leading, spacing: 3) { Text(g.title).font(.apple(17, .semibold)).tracking(-0.37).foregroundStyle(UI.ink).lineLimit(2); Text(UI.join([g.kind, g.year, g.picks.count > 1 ? UI.songs(g.picks.count) : ""])).font(.apple(14)).foregroundStyle(UI.soft) }
                        Spacer(minLength: 8); if g.picks.count > 1 { GroupAdd(picks: g.picks) }
                    }.padding(.top, 28).padding(.bottom, 6)
                    ForEach(g.picks) { SongRow(pick: $0, lead: g.id == "rest" ? 0 : $0.number, note: g.id == "rest" ? nil : $0.track.artistLine, art: g.id == "rest") }
                }
            }
        }.navigationTitle(c.artist.name).navigationBarTitleDisplayMode(.inline).onAppear { c.load() }
    }
}
struct GroupAdd: View { var picks: [Pick]; @ObservedObject var sync = Sync.shared
    var body: some View { let all = sync.hasAll(picks.map(\.track)); Button(all ? "Added" : "Add all") { if all { sync.removeSongs(picks.map(\.track)) } else { sync.add(picks) } }.font(.apple(17)).foregroundStyle(all ? UI.soft : UI.link).frame(minHeight: 44).disabled(sync.running) } }

// MARK: Album or playlist

struct ListPage: View {
    let route: Route
    @ObservedObject var kosher = Kosher.shared
    @ObservedObject var suggest = Suggest.shared
    @Environment(\.horizontalSizeClass) private var wide
    @LabState private var picks: [Pick]?
    @LabState private var thumb = ""
    @LabState private var by = ""
    @LabState private var year = ""
    @LabState private var failed = false
    @LabState private var hidden = 0
    @LabState private var why: [String] = []
    private var title: String { switch route { case let .album(a): a.title; case let .mix(m): m.title; case let .list(n, _, _): n; case let .artist(a), let .everything(a): a.name } }
    private var isAlbum: Bool { if case .album = route { true } else { false } }
    var body: some View {
        Canvas {
            let words = Group {
                Text(title).font(.apple(28, .semibold)).tracking(-0.5).foregroundStyle(UI.ink)
                if !by.isEmpty { Text(by).font(.apple(17)).tracking(-0.37).foregroundStyle(UI.soft) }
                Text(picks.map { UI.join([year, UI.songs($0.count)]) } ?? " ").font(.apple(14)).foregroundStyle(UI.soft)
                if let p = picks, !p.isEmpty { AddAll(picks: p).padding(.top, 6) } else if picks == nil, !failed { Pill(title: "Finding songs…", on: false) {}.padding(.top, 6) }
            }
            Group {
                if wide == .regular { HStack(spacing: 32) { cover; VStack(alignment: .leading, spacing: 8) { words }; Spacer(minLength: 0) } }
                else { VStack(spacing: 8) { cover.padding(.bottom, 14); words }.multilineTextAlignment(.center).frame(maxWidth: .infinity) }
            }.padding(.vertical, 24).padding(.horizontal, 20).background(UI.card.padding(.top, -600)).padding(.horizontal, -20).padding(.bottom, 8)
            if let p = picks {
                if p.isEmpty { Empty(icon: "music.note", title: "No songs to show", text: isAlbum ? (why.isEmpty ? "These are instrumentals, which Shir leaves out." : "Not on the kosher list: \(why.joined(separator: ", ")).") : "Nothing came up just now. Try again later.") }
                ForEach(p) { SongRow(pick: $0, lead: isAlbum ? $0.number : 0, note: note($0)) }
                if !p.isEmpty, hidden > 0 { Text("\(UI.songs(hidden)) left out\(why.isEmpty ? "" : ". Not on the kosher list: \(why.joined(separator: ", "))").").font(.apple(14)).foregroundStyle(UI.soft).padding(.top, 14) }
            } else if failed {
                Empty(icon: "wifi.exclamationmark", title: "Couldn't open this", text: "Check this iPhone's internet."); Pill(title: "Try again") { Task { await load() } }.frame(maxWidth: .infinity)
            } else { Wait(t: "One moment…") }
        }.navigationBarTitleDisplayMode(.inline).task { if picks == nil { await load() } }
    }
    @ViewBuilder private var cover: some View {
        Group { if case let .mix(m) = route { MixArt(mix: m, songs: picks?.map(\.track) ?? suggest.ready[m.id] ?? [], size: 220) } else { Art(thumb: thumb, size: 220) } }.shadow(color: .black.opacity(0.22), radius: 15, x: 3, y: 5)
    }
    private func note(_ p: Pick) -> String? {
        if case let .mix(m) = route, m.id == "most", let n = suggest.counts[p.track.id] { return UI.join([p.track.artistLine, "played \(n) times"]) }
        return nil
    }
    private func load() async {
        failed = false; await kosher.settled()
        switch route {
        case let .list(n, t, p):
            thumb = t.first?.thumb ?? ""
            picks = t.filter(kosher.ok).enumerated().map { i, x in p ? Pick(track: x, album: x.album?.name ?? "", number: i + 1, playlist: n) : Pick(track: x, album: x.album?.name ?? "") }
        case let .mix(m):
            by = m.sub; picks = await suggest.songs(m).enumerated().map { i, x in Pick(track: x, album: x.album?.name ?? "", number: i + 1, playlist: m.title) }
        case let .album(a):
            thumb = a.thumb; by = a.artists.map(\.name).joined(separator: ", "); year = a.year ?? ""
            do {
                let p = try await Backend.shared.album(a.id)
                if !p.thumb.isEmpty { thumb = p.thumb }; if !p.artists.isEmpty { by = p.artists.map(\.name).joined(separator: ", ") }; year = p.year
                let every = p.songs.enumerated().map { i, x -> Pick in var x = x; if x.thumb.isEmpty { x.thumb = p.thumb }; if x.artists.isEmpty { x.artists = p.artists }; return Pick(track: x, album: p.title, year: p.year, number: i + 1, kind: a.kind ?? p.kind ?? "Album", by: p.artists.first?.name) }
                let good = every.filter { kosher.ok($0.track) }; hidden = every.count - good.count
                why = Array(Set(every.filter { !kosher.ok($0.track) }.flatMap { kosher.missing($0.track) })).sorted(); picks = good
            } catch { if !Task.isCancelled { failed = true } }
        case .artist, .everything: break
        }
    }
}

// MARK: Bars

/// Stays above the tabs while songs are picked: always one tap from sending.
struct SendBar: View {
    @ObservedObject var sync = Sync.shared
    var body: some View {
        if !sync.picks.isEmpty {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(sync.running ? "Sending…" : UI.songs(sync.picks.count)).font(.apple(17, .semibold)).tracking(-0.37).monospacedDigit().foregroundStyle(UI.ink)
                    Text(sync.running ? "\(sync.finished) of \(sync.picks.count) done" : "ready to send").font(.apple(14)).monospacedDigit().foregroundStyle(UI.soft)
                }
                Spacer(); Pill(title: sync.running ? "View" : "Review") { Nav.shared.send = true }
            }.padding(.leading, 22).padding(.trailing, 8).padding(.vertical, 8).background(.regularMaterial, in: Capsule()).overlay { Capsule().stroke(UI.line, lineWidth: 0.5) }
                .frame(maxWidth: 560).padding(.horizontal, 16).padding(.bottom, 8)
        }
    }
}
struct DeviceChip: View {
    @ObservedObject var d = Devices.shared
    var body: some View {
        Button { Nav.shared.tab = 1 } label: {
            HStack(spacing: 14) {
                Image(systemName: d.ready ? "checkmark.circle.fill" : "cable.connector").font(.apple(20)).foregroundStyle(UI.link).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) { Text(d.ready ? d.name : "Nothing plugged in").font(.apple(17, .semibold)).tracking(-0.37).foregroundStyle(UI.ink).lineLimit(1); Text(d.ready ? "\(UI.size(d.free)) free" : "Pick songs now, plug in later").font(.apple(14)).foregroundStyle(UI.soft) }
                Spacer(); Image(systemName: "chevron.right").font(.apple(13, .semibold)).foregroundStyle(UI.soft)
            }.padding(16).background(UI.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }.buttonStyle(Press())
    }
}
