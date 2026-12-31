import SwiftUI
import WatchKit

let green = Color(red: 0.11, green: 0.73, blue: 0.33)

@main struct ShirWatchApp: App {
    init() {
        _ = Watch.shared; _ = Cloud.shared; Phone.shared.start()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-connecttest") { Watch.shared.connectTest() } else if ProcessInfo.processInfo.arguments.contains("-musictest") { Watch.shared.musicTest() } else if Cloud.testing { Watch.shared.playTest() }
        #endif
    }
    var body: some Scene { WindowGroup { Root() } }
}

/// Where you are in the app. The player opens over everything, from anywhere.
@MainActor final class Nav: ObservableObject {
    static let shared = Nav()
    @Published var path: [Dest] = []
    @Published var player = false
    @Published var actions: Song?
    /// To a page, closing whatever is open on top.
    func go(_ d: Dest) { actions = nil; player = false; Task { try? await Task.sleep(nanoseconds: 350_000_000); path.append(d) } }
}
enum Dest: Hashable {
    case search(String), list(String, [Song]), album(String, String), artist(String, String), playlists, artists, saved, phone
}

struct Root: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var watch = Watch.shared
    @ObservedObject var cloud = Cloud.shared
    @ObservedObject var nav = Nav.shared
    @Environment(\.scenePhase) private var phase
    var body: some View {
        Group {
            if phone.signedIn == false && !cloud.signedIn && watch.saved.isEmpty { note("person.crop.circle", "Not signed in", "Sign in to Shir on your iPhone and your music appears here.") }
            else if phone.signedIn == nil && !cloud.signedIn && watch.saved.isEmpty { note("iphone", "Open Shir on your iPhone", "Just this once. After that your Watch works without it.") }
            else {
                NavigationStack(path: $nav.path) { HomePage().navigationDestination(for: Dest.self) { page($0).playerButton() } }
                    .sheet(isPresented: $nav.player) { NavigationStack { PlayerPage() } }
                    .sheet(item: $nav.actions) { s in NavigationStack { List { SongRow(s: s, on: false).listRowBackground(Color.clear); SongActions(song: s) } } }
            }
        }
        .onChange(of: phase, initial: true) { _, p in Devices.shared.screen(on: p == .active) }
        .onAppear {
            #if DEBUG
            if Cloud.testing || ["player", "volume", "queue", "lyrics", "more"].contains(Demo.page) { nav.player = true }
            if Demo.page == "actions" { nav.actions = Demo.songs.first }
            if Demo.page == "list" { nav.path = [.list("Liked Songs", Demo.songs)] }
            #else
            if watch.current == nil && phone.state.playing { nav.player = true }     // music is on: controls first
            #endif
        }
    }
    @ViewBuilder func page(_ d: Dest) -> some View {
        switch d {
        case let .search(q): SearchResultsPage(query: q)
        case let .list(t, s): ListPage(title: t, songs: s)
        case let .album(id, t): AlbumPage(id: id, title: t)
        case let .artist(id, n): ArtistPage(id: id, name: n)
        case .playlists: PlaylistsPage()
        case .artists: ArtistsPage()
        case .saved: SavedPage()
        case .phone: LibraryPage()
        }
    }
    func note(_ icon: String, _ t: String, _ s: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 32)).foregroundStyle(green)
            Text(t).font(.headline).multilineTextAlignment(.center)
            Text(s).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.padding(.horizontal, 6)
    }
}

/// The song that's on, in the corner of every page: tap for the player.
struct PlayerButton: ViewModifier {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var watch = Watch.shared
    func body(content: Content) -> some View {
        content.toolbar {
            if let s = watch.here ? watch.current : phone.state.song {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Nav.shared.player = true } label: { Cover(url: s.art, size: 28, round: true).overlay(Circle().stroke(green, lineWidth: 2)) }.buttonStyle(.plain).accessibilityLabel("Now playing: \(s.title)")
                }
            }
        }
    }
}
extension View { func playerButton() -> some View { modifier(PlayerButton()) } }

struct Cover: View {
    let url: String; let size: CGFloat; var round = false
    var body: some View {
        AsyncImage(url: URL(string: url), transaction: Transaction(animation: .easeOut(duration: 0.2))) { p in
            if let i = p.image { i.resizable().scaledToFill() }
            else { ZStack { Color.white.opacity(0.1); Image(systemName: "music.note").font(.system(size: size * 0.4)).foregroundStyle(.secondary) } }
        }
        .frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: round ? size / 2 : max(4, size * 0.1), style: .continuous))
    }
}
struct SongRow: View {
    let s: Song; let on: Bool
    var body: some View {
        HStack(spacing: 7) {
            Cover(url: s.art, size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(s.title).font(.system(size: 14, weight: .medium)).foregroundStyle(on ? green : .primary).lineLimit(2)
                Text(s.artist).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}
func count(_ n: Int) -> String { n == 0 ? "No songs yet" : n == 1 ? "1 song" : "\(n) songs" }
/// A line with a picture or coloured icon, a name and a few words.
struct Line: View {
    var icon = "", tint = Color.gray, art: String? = nil; let title: String; var sub = ""; var round = false
    var body: some View {
        HStack(spacing: 9) {
            if let art { Cover(url: art, size: 36, round: round) }
            else { Image(systemName: icon).font(.system(size: 17)).foregroundStyle(.white).frame(width: 36, height: 36).background(tint.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous)) }
            VStack(alignment: .leading, spacing: 1) { Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(1); if !sub.isEmpty { Text(sub).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1) } }
        }
    }
}

// MARK: - The iPhone's own lists (plays there)

struct LibraryPage: View {
    @ObservedObject var phone = Phone.shared
    var body: some View {
        List {
            Text(phone.reachable ? "Songs you pick here play on your iPhone." : "Open Shir on your iPhone to use this.").font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear)
            ForEach(phone.lists) { l in NavigationLink { SongsPage(list: l) } label: { Line(art: l.art, title: l.title, sub: count(l.count)) } }
        }.navigationTitle("iPhone")
    }
}

/// A list on the iPhone: tap a song to play it there.
struct SongsPage: View {
    let list: SongList
    @ObservedObject var phone = Phone.shared
    @State private var songs: [Song] = []
    @State private var loading = true
    @State private var asked = false
    var body: some View {
        List {
            if loading && songs.isEmpty { ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear) }
            else if songs.isEmpty {
                VStack(spacing: 8) { Text(phone.problem ?? "Nothing here yet").font(.footnote).foregroundStyle(.secondary); Button("Try again") { Task { await load() } } }.listRowBackground(Color.clear)
            } else {
                if list.key != "queue" {
                    Button { play(nil, true) } label: { Label("Shuffle play", systemImage: "shuffle").font(.system(size: 15, weight: .bold)).foregroundStyle(.black).frame(maxWidth: .infinity) }
                        .listRowBackground(Capsule().fill(green))
                    Button { asked = true; phone.send("save", ["list": list.key]) } label: {
                        Label(asked ? (phone.sending > 0 ? "Sending \(phone.sending)…" : "On its way") : "Save to Watch", systemImage: asked ? "arrow.down.circle.fill" : "arrow.down.circle").foregroundStyle(asked ? green : .primary)
                    }.disabled(asked)
                }
                ForEach(songs) { s in Button { play(s, false) } label: { SongRow(s: s, on: s.id == phone.state.song?.id) } }
            }
        }
        .navigationTitle(list.title)
        .task { await load() }
    }
    func load() async { loading = true; if let l = await phone.songs(list.key) { songs = l }; loading = false }
    func play(_ s: Song?, _ shuffled: Bool) {
        WKInterfaceDevice.current().play(.click)
        if Watch.shared.here { Watch.shared.stop() }
        var m: [String: Any] = ["list": list.key, "shuffled": shuffled]; if let s { m["id"] = s.id }
        phone.send("playList", m); Nav.shared.player = true
    }
}

