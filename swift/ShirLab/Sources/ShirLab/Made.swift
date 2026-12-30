import SwiftUI
import ShirKosher

// Playlists and stations as things you've played (Recently Played), and the playlists Shir makes for Home's decade shelves.

/// A station, mix or playlist that was played, with enough to show it and open it again.
struct PlayedList: Codable, Hashable, Identifiable {
    var kind: String          // station, mix, playlist, liked, theme, made
    var ref: String           // the artist, or the mix's, playlist's, category's or made list's own name for itself
    var title: String
    var hue: Double = 0
    var songs: [Track]        // at most 30, for the cover and in case the list itself is gone
    var id: String { kind + ":" + ref }
    var by: String { kind == "station" ? "Radio Station" : kind == "made" ? "Shir" : "Playlist" }

    /// Which list this queue is, if it's all of one (in any order).
    @MainActor static func of(_ tracks: [Track]) -> PlayedList? {
        guard tracks.count > 1 else { return nil }
        let ids = Set(tracks.map(\.id)), k = Kosher.shared
        func same(_ l: [Track]) -> Bool { l.count >= ids.count && l.count <= ids.count + 60 && Set(l.map(\.id)) == ids }
        if let o = open, same(o.songs) { return PlayedList(kind: o.kind, ref: o.ref, title: o.title, hue: o.hue, songs: Array(o.songs.prefix(30))) }
        if let m = Mixes.shared.shown.first(where: { same($0.songs) }) { return PlayedList(kind: "mix", ref: m.id, title: m.title, hue: m.hue, songs: Array(m.songs.prefix(30))) }
        if let m = Made.shared.lists.values.first(where: { same($0.songs.filter(k.ok)) }) { return m.played }
        if let p = Library.shared.playlists.first(where: { same($0.tracks) }) { return PlayedList(kind: "playlist", ref: p.id, title: p.name, songs: Array(p.tracks.prefix(30))) }
        if same(Library.shared.liked) { return PlayedList(kind: "liked", ref: "", title: "Favourite Songs", songs: Array(Library.shared.liked.prefix(30))) }
        return nil
    }
    /// A category's or station's page that's open now; its songs are only known there.
    @MainActor static var open: PlayedList?

    @MainActor var route: Route {
        let k = Kosher.shared
        switch kind {
        case "station": return .station(ref, songs.filter(k.ok))
        case "mix" where Mixes.shared.mix(ref) != nil: return .mix(ref)
        case "playlist" where Library.shared.playlists.contains { $0.id == ref }: return .playlist(ref)
        case "liked": return .liked
        case "theme": return .theme(title, ref)
        case "made" where Made.shared.lists[ref] != nil: return .made(ref)
        default: return .allSongs(title, songs.filter(k.ok))
        }
    }
}

/// A list's square cover: what it looks like on Home.
struct ListCover: View {
    let l: PlayedList; let width: CGFloat
    @ObservedObject var made = Made.shared
    private var sp: Bool { Theme.shared.style == .spotify }
    var body: some View {
        Group {
            switch l.kind {
            case "station" where sp: SpStationArt(artist: l.ref, songs: l.songs, width: width)
            case "mix" where sp: MixCover(m: Mixes.shared.mix(l.ref) ?? l.asMix, size: width)
            case "theme" where sp: MixCover(m: l.asMix, size: width)
            case "liked" where sp: SpHeartArt(size: width)
            case "station": StationArt(artist: l.ref, songs: l.songs, width: width)
            case "mix": AMMixArt(hue: l.hue, title: l.title).overlay(alignment: .topTrailing) { ShirMark(small: true) }
            case "theme": AMMixArt(hue: l.hue, title: l.title).overlay(alignment: .topTrailing) { ShirMark(small: true) }
            case "liked": AMSymbolArt(symbol: "star.fill")
            case "made": if let m = made.lists[l.ref] { MadeCover(m: m, width: width) } else { Artwork(url: l.songs.first?.art ?? "", size: width) }
            default: if let a = l.songs.first?.art { Artwork(url: a, size: width) } else { AMSymbolArt(symbol: "music.note") }
            }
        }.frame(width: width, height: width).clipped()
    }
}

/// A station's square cover: its three faces, still.
struct StationArt: View {
    let artist: String; let songs: [Track]; let width: CGFloat
    @ObservedObject var stations = Stations.shared
    @LabState private var tint = Color(white: 0.25)
    var body: some View {
        let faces = stations.faces(artist).prefix(3).map(\.photo)
        let pics = faces.count > 1 ? Array(faces) : Array(songs.prefix(3).map(\.art))
        ZStack {
            LinearGradient(colors: [tint, tint.opacity(0.75)], startPoint: .top, endPoint: .bottom).background(.black)
            if pics.count > 0 { Artwork(url: pics[0], size: width * 0.52, round: true).offset(x: -width * 0.14, y: -width * 0.14) }
            if pics.count > 1 { Artwork(url: pics[1], size: width * 0.32, round: true).offset(x: width * 0.26, y: width * 0.14) }
            if pics.count > 2 { Artwork(url: pics[2], size: width * 0.27, round: true).offset(x: -width * 0.02, y: width * 0.31) }
        }
        .frame(width: width, height: width)
        .overlay(alignment: .topTrailing) { ShirMark(small: true) }
        .modifier(AMTint(thumb: songs.first?.thumb, tint: $tint))
    }
}

/// Recently Played's tile for a list (Apple Music theme). A station plays with a tap, a playlist opens.
struct AMListTile: View {
    let l: PlayedList; let width: CGFloat
    private func label(_ me: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ListCover(l: l, width: width).clipShape(RoundedRectangle(cornerRadius: amRadius, style: .continuous)).modifier(AMCardEdge(id: me)).padding(.bottom, 6)
            Text(l.title).font(.subheadline.weight(.medium)).foregroundStyle(.white).lineLimit(1)
            Text(l.by).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
        }.frame(width: width, alignment: .leading)
    }
    private func play() { l.play() }
    var body: some View {
        Group {
            if l.kind == "station" { Button { Haptics.tab(); play() } label: { label("") } }
            else { AMCardLink(route: l.route) { label($0) } }
        }
        .buttonStyle(Press())
        .contextMenu {
            Button { play() } label: { Label("Play", systemImage: "play.fill") }
            Button { Nav.shared.open(l.route) } label: { Label("Open Playlist", systemImage: "music.note.list") }
        }
    }
}
/// The same in the Spotify theme's rows.
struct SpListCard: View {
    let l: PlayedList
    var body: some View {
        NavigationLink(value: l.route) {
            VStack(alignment: .leading, spacing: 3) {
                ListCover(l: l, width: 140).clipShape(RoundedRectangle(cornerRadius: 4))
                Text(l.spTitle).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(2).padding(.top, 6)
                Text(l.kind == "station" ? "Radio" : l.by).font(.system(size: 13)).foregroundStyle(spGray).lineLimit(1)
            }.frame(width: 140, alignment: .leading)
        }.buttonStyle(Press())
        .contextMenu { Button { l.play() } label: { Label("Play", systemImage: "play.fill") } }
    }
}
extension PlayedList {
    @MainActor func play() {
        let k = Kosher.shared, s = songs.filter(k.ok)
        switch kind {
        case "station": let a = ref; Player.shared.playStation(s, artist: a) { await Stations.shared.similar(a, seeds: s) }
        case "mix": Player.shared.play(Mixes.shared.mix(ref)?.songs ?? s)
        case "playlist":
            // As its page does it: in its own order, and named, or a playlist with Mix on loses its changes.
            let l = Library.shared.playlists.first { $0.id == ref }?.tracks.filter(k.ok) ?? s
            Player.shared.shuffle = false; Player.shared.play(l, from: self)
        case "liked": Player.shared.play(Library.shared.liked)
        case "made": Player.shared.play(Made.shared.lists[ref]?.songs.filter(k.ok) ?? s)
        default: Player.shared.play(s)
        }
    }
}

// MARK: - Shir's own playlists, on shelves by decade

/// A playlist Shir made: an artist's best-known songs, his lesser-known ones, or a decade.
struct MadeList: Codable, Hashable, Identifiable {
    var id: String, title: String, by: String
    var big: String           // the word on the cover
    var photo: String
    var hue: Double
    var songs: [Track]
    var played: PlayedList { PlayedList(kind: "made", ref: id, title: title, hue: hue, songs: Array(songs.prefix(30))) }
}
struct MadeShelf: Codable, Identifiable {
    struct Item: Codable, Identifiable { var album: AlbumItem?; var list: String?; var id: String { list ?? album?.id ?? "" } }
    var title: String
    var items: [Item]
    var id: String { title }
}

/// Makes Home's decade shelves ("2010s"): albums from those years by artists you play and follow, with playlists in between.
/// Everything comes from the artists' own pages, through the kosher filter, and is made again every four days.
@MainActor final class Made: ObservableObject {
    static let shared = Made()
    @Published private(set) var shelves: [MadeShelf] = []
    @Published private(set) var lists: [String: MadeList] = [:]
    private var at = 0.0, building = false
    private struct Saved: Codable { var at: Double; var shelves: [MadeShelf]; var lists: [String: MadeList] }
    private let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("made.json")
    init() { reload() }
    func reload() {
        at = 0; shelves = []; lists = [:]
        if let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(Saved.self, from: d) { at = s.at; shelves = s.shelves; lists = s.lists }
    }
    /// What a shelf shows now (rules can have changed since it was made).
    func entries(_ s: MadeShelf) -> [AMEntry] {
        let k = Kosher.shared
        return s.items.compactMap { i in
            if let a = i.album { return k.ok(a) ? .album(a) : nil }
            guard let m = i.list.flatMap({ lists[$0] }), m.songs.filter(k.ok).count >= 4 else { return nil }
            return .list(m.played)
        }
    }
    func refreshIfNeeded() {
        guard !building, Date().timeIntervalSince1970 - at > 4 * 86400 else { return }
        building = true
        let who = Account.shared.uid
        Task { await build(); building = false; if who != Account.shared.uid { refreshIfNeeded() } }
    }
    private func build() async {
        await Backend.shared.waitReady()
        try? await Task.sleep(nanoseconds: 15_000_000_000)       // Home and playback first
        let k = Kosher.shared, lib = Library.shared, mine = Account.shared.uid
        func pause() async { try? await Task.sleep(nanoseconds: 700_000_000) }

        // Whose: the artists you play most, then the ones you follow, then Home's.
        var plays: [String: Double] = [:], who: [String: ArtistItem] = [:]
        // Lately counts far more: a play half a year ago is worth about a third of one today, two years ago next to nothing.
        let now = Date().timeIntervalSince1970
        for e in PlayHistory.shared.events where !e.skip { if let a = e.t.artists.first, !a.id.isEmpty { plays[a.id, default: 0] += exp(-max(0, now - e.at) / (180 * 86_400)); who[a.id] = ArtistItem(id: a.id, name: a.name, thumb: "") } }
        var artists = plays.sorted { $0.value > $1.value }.prefix(9).compactMap { who[$0.key] } + lib.followed.prefix(6)
        for case let .artist(a) in k.home?.speedDial ?? [] { artists.append(ArtistItem(id: a.id, name: a.title, thumb: a.thumbnail ?? "")) }
        var seen = Set<String>()
        artists = Array(artists.filter { !$0.id.isEmpty && k.ok($0) && seen.insert($0.id).inserted }.prefix(12))
        guard artists.count >= 3 else { return }

        struct Found { var artist: ArtistItem; var page: ArtistPage; var top: [Track]; var albums: [(year: Int, album: AlbumItem)] }
        var found: [Found] = []
        for a in artists {
            guard let p = try? await withTimeout(25, { try await Backend.shared.artist(a.id) }) else { continue }
            var have = Set<String>()
            let albums = p.albums.compactMap { x -> (year: Int, album: AlbumItem)? in
                guard k.ok(x), let y = Int((x.year ?? "").prefix(4)), y >= 1970, !["single", "ep"].contains((x.kind ?? "").lowercased()), have.insert(x.id).inserted else { return nil }
                return (y, x)
            }
            found.append(Found(artist: a, page: p, top: p.songs.filter { $0.videoType != "video" && k.ok($0) }, albums: albums))
            await pause()
        }
        var byDecade: [Int: Int] = [:]
        for f in found { for d in Set(f.albums.map { $0.year / 10 * 10 }) { byDecade[d, default: 0] += min(3, f.albums.filter { $0.year / 10 * 10 == d }.count) } }
        let decades = byDecade.filter { $0.value >= 4 }.sorted { ($0.value, $0.key) > ($1.value, $1.key) }.prefix(3).map(\.key)
        guard !decades.isEmpty else { return }

        var tracks: [String: [Track]] = [:]
        func songs(_ a: AlbumItem) async -> [Track] {
            if let t = tracks[a.id] { return t }
            let t = ((try? await withTimeout(25, { try await Backend.shared.album(a.id) }))?.songs ?? []).filter { $0.videoType != "video" && k.ok($0) }
            tracks[a.id] = t; await pause()
            return t
        }
        func key(_ t: Track) -> String { KosherHomeFeed.songKey(Kosher.ks(t)) }
        func hue(_ s: String) -> Double { Double(s.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) % 997 }) / 997 }

        var newShelves: [MadeShelf] = [], newLists: [String: MadeList] = [:], given = Set<String>()
        for d in decades {
            let name = "\(d)s", short = String(format: "%02ds", d % 100)
            // One album of each artist in turn, so nobody fills the row.
            var piles = found.map { f in f.albums.filter { $0.year / 10 * 10 == d }.map(\.album).shuffled() }.filter { !$0.isEmpty }, albums: [AlbumItem] = []
            while albums.count < 9, !piles.isEmpty { for i in piles.indices where !piles[i].isEmpty && albums.count < 9 { albums.append(piles[i].removeFirst()) }; piles.removeAll { $0.isEmpty } }
            guard albums.count >= 3 else { continue }
            var made: [String] = []
            // The decade itself.
            var mix: [Track] = [], used = Set<String>()
            for a in albums.prefix(8) { for t in await songs(a).prefix(4) where used.insert(key(t)).inserted { mix.append(t) } }
            if mix.count >= 8 {
                let m = MadeList(id: "decade\(d)", title: "\(name) Jewish Essentials", by: "Shir \(name)", big: short, photo: "", hue: hue(name), songs: mix.shuffled())
                newLists[m.id] = m; made.append(m.id)
            }
            // Artists whose albums are mostly from then.
            for f in found where !given.contains(f.artist.id) && !f.albums.isEmpty {
                let mostly = Dictionary(grouping: f.albums) { $0.year / 10 * 10 }.filter { decades.contains($0.key) }.max { ($0.value.count, $0.key) < ($1.value.count, $1.key) }?.key
                guard mostly == d, made.count < 7 else { continue }
                given.insert(f.artist.id)
                let who = f.page.name.isEmpty ? f.artist.name : f.page.name, face = f.page.thumb.isEmpty ? f.artist.thumb : f.page.thumb
                if f.top.count >= 5 {
                    let m = MadeList(id: "essentials" + f.artist.id, title: "\(who) Essentials", by: "Shir \(name)", big: "Essentials", photo: face, hue: hue(who), songs: Array(f.top.prefix(30)))
                    newLists[m.id] = m; made.append(m.id)
                }
                // Songs from his albums that aren't among his best known.
                if newLists.values.filter({ $0.big == "Deep Cuts" }).count < 4, f.albums.count >= 2 {
                    let known = Set(f.top.map(key)); var deep: [Track] = [], got = Set<String>()
                    for a in f.albums.shuffled().prefix(4) { for t in await songs(a.album) where !known.contains(key(t)) && got.insert(key(t)).inserted { deep.append(t) } }
                    if deep.count >= 8 {
                        let m = MadeList(id: "deep" + f.artist.id, title: "\(who) Deep Cuts", by: "Shir \(name)", big: "Deep Cuts", photo: face, hue: hue(who + "deep"), songs: Array(deep.shuffled().prefix(25)))
                        newLists[m.id] = m; made.append(m.id)
                    }
                }
            }
            // Album, playlist, playlist, album…
            var items: [MadeShelf.Item] = [], a = albums[...], l = made[...]
            while !a.isEmpty || !l.isEmpty {
                if let x = a.popFirst() { items.append(.init(album: x)) }
                if let x = l.popFirst() { items.append(.init(list: x)) }
                if items.count % 3 == 2, let x = l.popFirst() { items.append(.init(list: x)) }
            }
            newShelves.append(MadeShelf(title: name, items: items))
        }
        guard !newShelves.isEmpty else { return }
        guard mine == Account.shared.uid else { return }       // made from someone else's plays
        shelves = newShelves; lists = newLists; at = Date().timeIntervalSince1970
        if let j = try? JSONEncoder().encode(Saved(at: at, shelves: shelves, lists: lists)) { try? j.write(to: file, options: .atomic) }
        Backend.shared.addLog("shelves: " + shelves.map { "\($0.title) \($0.items.count)" }.joined(separator: ", "))
    }
}

/// A made playlist's cover: the artist with the word over him, or the decade in big figures.
struct MadeCover: View {
    let m: MadeList; let width: CGFloat
    var body: some View {
        let c = Color(hue: m.hue, saturation: 0.7, brightness: 0.62), dark = Color(hue: m.hue, saturation: 0.8, brightness: 0.24)
        ZStack(alignment: .bottomLeading) {
            if m.photo.isEmpty {
                LinearGradient(colors: [c, dark], startPoint: .topLeading, endPoint: .bottomTrailing)
                VStack(alignment: .leading, spacing: -width * 0.05) {
                    Text("Jewish Music").font(.system(size: width * 0.1, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                    Text(m.big).font(.system(size: width * 0.44, weight: .heavy, design: .rounded)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.5)
                }.padding(.horizontal, width * 0.08).padding(.bottom, width * 0.03)
            } else {
                RemoteImage(url: artURL(m.photo, 544)) { $0.resizable().scaledToFill() } placeholder: { c }
                    .frame(width: width, height: width, alignment: .top).clipped()
                LinearGradient(colors: [c.opacity(0.25), .clear, dark.opacity(0.9)], startPoint: .top, endPoint: .bottom)
                Text(m.big).font(.system(size: width * 0.15, weight: .heavy)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.6)
                    .padding(.horizontal, width * 0.08).padding(.bottom, width * 0.07)
            }
        }
        .frame(width: width, height: width).clipped()
        .overlay(alignment: .topTrailing) { ShirMark(small: true) }
    }
}

struct MadePage: View {
    let id: String
    @ObservedObject var made = Made.shared
    @ObservedObject var k = Kosher.shared
    var body: some View {
        let m = made.lists[id], songs = (m?.songs ?? []).filter(k.ok), c = Color(hue: m?.hue ?? 0, saturation: 0.75, brightness: 0.36)
        Group {
            switch Theme.shared.style {
            case .appleMusic: AMListShell(title: m?.title ?? "Playlist", subtitle: m?.by ?? "Shir", tint: c, songs: songs) { w in if let m { MadeCover(m: m, width: w) } else { c } }
            case .spotify: SpotifyListShell(title: m?.title ?? "Playlist", subtitle: "\(m?.by ?? "Shir") • \(songs.count) songs", tint: c, songs: songs) { if let m { MadeCover(m: m, width: 240) } else { c } }
            default: TrackListView(title: m?.title ?? "Playlist") { (Made.shared.lists[id]?.songs ?? []).filter(Kosher.shared.ok) }
            }
        }
        .task { Backend.shared.prepare(Array(songs.prefix(6))) }
    }
}
