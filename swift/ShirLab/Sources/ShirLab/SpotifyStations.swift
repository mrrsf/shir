import SwiftUI

// Stations, mixes and song lists as the Spotify theme shows them.

/// The same colour for a name every time.
func spHue(_ s: String) -> Double { Double(abs(s.unicodeScalars.reduce(0) { $0 &* 31 &+ Int($1.value) }) % 100) / 100 }

extension PlayedList {
    /// Names in Hebrew stay in one piece beside English words.
    static func radio(_ artist: String) -> String { "\u{2068}\(artist)\u{2069} Radio" }
    var spTitle: String { kind == "station" ? Self.radio(ref) : title }
    var asMix: PersonalMix { PersonalMix(id: ref, title: title, subtitle: "", songs: songs, hue: hue) }
}

/// A radio's cover: the artist between two similar ones on a plain colour, with the name underneath.
struct SpStationArt: View {
    let artist: String; let songs: [Track]; let width: CGFloat
    @ObservedObject var stations = Stations.shared
    private var pics: [String] {
        let f = stations.faces(artist).prefix(3).map(\.photo)
        if f.count > 1 { return Array(f) }
        var seen = Set<String>()
        return Array(songs.map(\.art).filter { seen.insert(String($0.prefix { $0 != "=" })).inserted }.prefix(3))
    }
    private func face(_ i: Int, _ size: CGFloat, _ x: CGFloat) -> some View {
        Artwork(url: pics[i], size: width * size, round: true).offset(x: width * x)
    }
    var body: some View {
        let n = pics.count, back = Color(hue: spHue(artist), saturation: 0.38, brightness: 0.9)
        ZStack {
            back
            ZStack {
                if n > 1 { face(1, 0.36, -0.29) }
                if n > 2 { face(2, 0.36, 0.29) }
                if n > 0 { face(0, 0.52, 0) }
            }.offset(y: -width * 0.05)
            VStack(alignment: .leading, spacing: 0) {
                Text("RADIO").font(.system(size: width * 0.062, weight: .heavy)).tracking(width * 0.006).frame(maxWidth: .infinity, alignment: .trailing)
                Spacer(minLength: 0)
                Text(artist).font(.system(size: width * 0.125, weight: .heavy)).lineLimit(1).minimumScaleFactor(0.55)
            }.foregroundStyle(.black.opacity(0.88)).padding(width * 0.065)
        }
        .frame(width: width, height: width).clipped()
        .task(id: artist) { await stations.findFaces(artist, photo: nil, seeds: songs) }
    }
}

struct SpHeartArt: View {
    let size: CGFloat
    var body: some View {
        LinearGradient(colors: [Color(red: 0.27, green: 0.13, blue: 0.95), Color(red: 0.6, green: 0.75, blue: 0.95)], startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay(Image(systemName: "heart.fill").font(.system(size: size * 0.32)).foregroundStyle(.white)).frame(width: size, height: size)
    }
}

/// An artist's radio: his songs at once, then kosher songs by similar artists as they load.
struct SpStationPage: View {
    let artist: String; let seeds: [Track]
    @ObservedObject var stations = Stations.shared
    @LabState private var similar: [Track] = []
    @LabState private var loaded = false
    private var list: PlayedList { PlayedList(kind: "station", ref: artist, title: "\(artist) & Similar Artists", songs: Array((seeds + similar).prefix(30))) }
    private var who: String {
        let n = stations.faces(artist).dropFirst().prefix(3).map { "\u{2068}\($0.name)\u{2069}" }
        return n.isEmpty ? "Songs by \u{2068}\(artist)\u{2069} and similar singers" : "With " + n.joined(separator: ", ") + " and more"
    }
    var body: some View {
        let songs = seeds + similar
        SpotifyListShell(title: PlayedList.radio(artist), subtitle: who + " • \(songs.count) songs", tint: Color(hue: spHue(artist), saturation: 0.5, brightness: 0.5), songs: songs, from: list) {
            SpStationArt(artist: artist, songs: seeds, width: 220)
        }
        .onChange(of: similar.count, initial: true) { _, _ in PlayedList.open = PlayedList(kind: "station", ref: artist, title: list.title, songs: seeds + similar) }
        .task {
            guard !loaded else { return }
            Backend.shared.prepare(seeds); similar = []
            _ = await stations.similar(artist, seeds: seeds) { more in withAnimation(.easeOut(duration: 0.25)) { similar += more } }
            if !Task.isCancelled { loaded = true }
        }
    }
}

struct SpSongsPage: View {
    let title: String; let songs: [Track]
    var body: some View {
        SpotifyListShell(title: title, subtitle: "\(songs.count) songs", tint: Color(white: 0.3), songs: songs, colour: songs.first?.art) {
            if let a = songs.first?.art { Artwork(url: a, size: 220) } else { spCard }
        }
    }
}

// MARK: Editing the library

struct LibraryEditButton: View {
    @LabState private var open = false
    var body: some View {
        Button("Edit") { open = true; Haptics.tab() }.accessibilityLabel("Edit library")
            .sheet(isPresented: $open) { LibraryEditSheet() }
    }
}

/// Everything in the library with a circle beside it: pick as many as you like and take them out together.
struct LibraryEditSheet: View {
    @ObservedObject var lib = Library.shared
    @Environment(\.dismiss) private var dismiss
    private enum Kind: String, CaseIterable { case playlists = "Playlists", artists = "Artists", albums = "Albums" }
    private struct Item: Identifiable { var id: String; var kind: Kind; var title: String; var under: String; var art: AnyView }
    @LabState private var filter: Kind?
    @LabState private var picked = Set<String>()
    @LabState private var q = ""
    @LabState private var asking = false
    private var accent: Color { Theme.shared.style == .spotify ? spGreen : Theme.shared.style == .appleMusic ? amAccent : Theme.shared.accent }

    private func square(_ v: some View) -> AnyView { AnyView(v.clipShape(RoundedRectangle(cornerRadius: 5))) }
    private var all: [Item] {
        var l: [Item] = []
        if filter == nil || filter == .playlists { l += lib.playlists.map { p in Item(id: "p" + p.id, kind: .playlists, title: p.name, under: "Playlist • \(p.tracks.count) songs", art: square(PlaylistCover(p: p, size: 48))) } }
        if filter == nil || filter == .artists { l += lib.followed.map { a in Item(id: "r" + a.id, kind: .artists, title: a.name, under: "Artist", art: AnyView(Artwork(url: a.thumb, size: 48, round: true))) } }
        if filter == nil || filter == .albums { l += (lib.albums + lib.partAlbums.map(\.album)).map { a in Item(id: "a" + a.id, kind: .albums, title: a.title, under: "Downloaded album • " + a.artists.map(\.name).joined(separator: ", "), art: square(Artwork(url: a.thumb, size: 48))) } }
        return q.isEmpty ? l : l.filter { $0.title.localizedCaseInsensitiveContains(q) }
    }
    private func count(_ c: String) -> Int { picked.filter { $0.hasPrefix(c) }.count }
    private func some(_ n: Int, _ w: String) -> String { "\(n) \(w)\(n == 1 ? "" : "s")" }
    private var what: String {
        var l: [String] = []
        let p = count("p"), r = count("r"), a = count("a")
        if p > 0 { l.append("Deletes \(some(p, "playlist")). The songs themselves stay in Shir.") }
        if r > 0 { l.append("Unfollows \(some(r, "artist")).") }
        if a > 0 { l.append("Removes the downloads of \(some(a, "album")).") }
        return l.joined(separator: " ")
    }
    private func remove() {
        let gone = picked
        withAnimation {
            lib.playlists.removeAll { gone.contains("p" + $0.id) }
            lib.followed.removeAll { gone.contains("r" + $0.id) }
            let songs = lib.downloads.filter { t in t.album.map { gone.contains("a" + $0.id) } ?? false }
            lib.albums.removeAll { gone.contains("a" + $0.id) }
            if !songs.isEmpty { lib.removeDownloads(songs) }
            picked = []
        }
        if lib.playlists.isEmpty, lib.followed.isEmpty, lib.albums.isEmpty { dismiss() }
    }
    var body: some View {
        let l = all, every = !l.isEmpty && l.allSatisfy { picked.contains($0.id) }
        VStack(spacing: 0) {
            HStack {
                Button(every ? "Select none" : "Select all") { if every { picked.subtract(l.map(\.id)) } else { picked.formUnion(l.map(\.id)) }; Haptics.tab() }.disabled(l.isEmpty)
                Spacer(); Text("Edit library").font(.headline); Spacer()
                Button("Done") { dismiss() }.fontWeight(.bold)
            }.foregroundStyle(.white).padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 14)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find in your library", text: $q).autocorrectionDisabled()
            }.padding(10).background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 10)).padding(.horizontal, 20)
            HStack(spacing: 8) {
                ForEach(Kind.allCases, id: \.self) { k in
                    Button { withAnimation { filter = filter == k ? nil : k } } label: {
                        Text(k.rawValue).font(.subheadline).foregroundStyle(filter == k ? .black : .white).padding(.horizontal, 14).padding(.vertical, 8).background(filter == k ? accent : .white.opacity(0.12), in: Capsule())
                    }.buttonStyle(Press())
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 20).padding(.vertical, 12)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(l) { row($0) }
                    if l.isEmpty { Text(q.isEmpty ? "Nothing here to remove." : "Nothing matches “\(q)”.").foregroundStyle(.secondary).padding(.top, 40) }
                }.padding(.bottom, 20)
            }.scrollDismissesKeyboard(.immediately)
            Button { asking = true } label: {
                Text(picked.isEmpty ? "Choose what to remove" : "Remove \(picked.count)").font(.system(size: 16, weight: .bold)).foregroundStyle(picked.isEmpty ? .white.opacity(0.4) : .white)
                    .frame(maxWidth: .infinity).padding(.vertical, 15).background(picked.isEmpty ? Color.white.opacity(0.1) : Color(red: 0.86, green: 0.2, blue: 0.22), in: Capsule())
            }.buttonStyle(Press()).disabled(picked.isEmpty).padding(.horizontal, 20).padding(.vertical, 10)
            .confirmationDialog("Remove \(picked.count) from your library?", isPresented: $asking, titleVisibility: .visible) { Button("Remove", role: .destructive) { remove() } } message: { Text(what) }
        }
        .background(Color(white: 0.09).ignoresSafeArea())
        .presentationDetents([.large]).presentationDragIndicator(.visible).preferredColorScheme(.dark)
    }
    private func row(_ i: Item) -> some View {
        let on = picked.contains(i.id)
        return Button { if on { picked.remove(i.id) } else { picked.insert(i.id) }; Haptics.tab() } label: {
            HStack(spacing: 14) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 23)).foregroundStyle(on ? accent : .white.opacity(0.45))
                i.art
                VStack(alignment: .leading, spacing: 3) { Text(i.title).font(.system(size: 16)).foregroundStyle(.white).lineLimit(1); Text(i.under).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1) }
                Spacer(minLength: 0)
            }.padding(.horizontal, 20).padding(.vertical, 7).contentShape(Rectangle())
        }.buttonStyle(Press()).accessibilityAddTraits(on ? .isSelected : [])
    }
}
