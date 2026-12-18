import SwiftUI
import WatchKit

let green = Color(red: 0.11, green: 0.73, blue: 0.33)

@main struct ShirWatchApp: App {
    init() { _ = Watch.shared; _ = Cloud.shared; Phone.shared.start() }
    var body: some Scene { WindowGroup { Root() } }
}

struct Root: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var watch = Watch.shared
    @ObservedObject var cloud = Cloud.shared
    @State private var page = 0
    var body: some View {
        Group {
            if phone.signedIn == false && !cloud.signedIn && watch.saved.isEmpty {
                note("person.crop.circle", "Not signed in", "Sign in to Shir on your iPhone and your music appears here.")
            } else if phone.signedIn == nil && !cloud.signedIn && watch.saved.isEmpty {
                note("iphone", "Open Shir on your iPhone", "Your Watch connects by itself.")
            } else {
                TabView(selection: $page) {
                    PlayerPage { withAnimation { page = 1 } }.tag(0)
                    HomePage { withAnimation { page = 0 } }.tag(1)
                }
                .tabViewStyle(.verticalPage)
            }
        }
        .onAppear {
            if phone.state.song == nil && watch.current == nil { page = 1 }
            #if DEBUG
            if Demo.page == "library" || Demo.page == "list" { page = 1 }
            #endif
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

// MARK: - Player

struct PlayerPage: View {
    let openLibrary: () -> Void
    @ObservedObject var phone = Phone.shared
    @ObservedObject var watch = Watch.shared
    @State private var more = false
    var song: Song? { watch.here ? watch.current : phone.state.song }
    var playing: Bool { watch.here ? watch.playing : phone.state.playing }
    var body: some View {
        NavigationStack {
            Group {
                if let s = song { player(s) }
                else {
                    VStack(spacing: 10) {
                        Image(systemName: "music.note").font(.system(size: 30)).foregroundStyle(green)
                        Text("Nothing playing").font(.headline)
                        Button("Your Library", action: openLibrary).tint(green)
                    }
                }
            }
            .containerBackground(for: .navigation) {
                ZStack {
                    Color.black
                    if let s = song {
                        AsyncImage(url: URL(string: s.art)) { $0.resizable().scaledToFill() } placeholder: { Color.clear }
                            .blur(radius: 26).opacity(0.55).clipped()
                        LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                    }
                }
            }
        }
        .sheet(isPresented: $more) { MorePage() }
        .onAppear {
            #if DEBUG
            if Demo.page == "more" { more = true }
            #endif
        }
    }
    func player(_ s: Song) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Cover(url: s.art, size: 38)
                VStack(alignment: .leading, spacing: 1) {
                    Text(s.title).font(.system(size: 15, weight: .bold)).lineLimit(1).minimumScaleFactor(0.85)
                    Text(watch.here ? watch.problem ?? s.artist : phone.problem ?? s.artist).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            Spacer(minLength: 4)
            HStack(spacing: 0) {
                side("backward.end.fill", "Previous") { watch.here ? watch.previous() : phone.send("prev") }
                Spacer(minLength: 0)
                Button { WKInterfaceDevice.current().play(.click); watch.here ? watch.toggle() : phone.send("toggle") } label: {
                    ZStack {
                        Ring()
                        Circle().fill(.white).padding(6)
                        if !watch.here && phone.state.loading { ProgressView().tint(.black) }
                        else { Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 24)).foregroundStyle(.black).contentTransition(.symbolEffect(.replace)) }
                    }.frame(width: 70, height: 70)
                }.buttonStyle(.plain).accessibilityLabel(playing ? "Pause" : "Play").handGestureShortcut11()
                Spacer(minLength: 0)
                side("forward.end.fill", "Next") { watch.here ? watch.next() : phone.send("next") }
            }
            Spacer(minLength: 4)
        }
        .toolbar {
            ToolbarItemGroup(placement: .bottomBar) {
                if watch.here {
                    let liked = Cloud.shared.isLiked(s.id)
                    Button { WKInterfaceDevice.current().play(.click); Task { await Cloud.shared.toggleLike(s) } } label: {
                        Image(systemName: liked ? "heart.fill" : "heart").font(.system(size: 17, weight: .bold)).foregroundStyle(liked ? green : .white)
                    }.accessibilityLabel(liked ? "Liked" : "Like")
                }
                else {
                    Button { WKInterfaceDevice.current().play(.click); phone.send("like") } label: { Image(systemName: phone.state.liked ? "checkmark" : "plus").font(.system(size: 17, weight: .bold)).foregroundStyle(phone.state.liked ? green : .white) }
                        .accessibilityLabel(phone.state.liked ? "Liked" : "Like")
                }
                Spacer()
                Button { more = true } label: { Image(systemName: "ellipsis").font(.system(size: 17, weight: .bold)).foregroundStyle(.white) }.accessibilityLabel("More")
            }
        }
    }
    func side(_ icon: String, _ name: String, _ go: @escaping () -> Void) -> some View {
        Button { WKInterfaceDevice.current().play(.click); go() } label: { Image(systemName: icon).font(.system(size: 22)).frame(width: 46, height: 56).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel(name)
    }
}
extension View {
    /// Double tap (Series 9 and later) plays and pauses.
    @ViewBuilder func handGestureShortcut11() -> some View { if #available(watchOS 11.0, *) { handGestureShortcut(.primaryAction) } else { self } }
}

/// How far the song is, around the play button.
struct Ring: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var watch = Watch.shared
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { c in
            let d = watch.here ? watch.duration : phone.state.duration, t = watch.here ? watch.time : phone.state.position(c.date)
            ZStack {
                Circle().stroke(.white.opacity(0.22), lineWidth: 3.5)
                Circle().trim(from: 0, to: d > 0 ? min(1, t / d) : 0).stroke(green, style: StrokeStyle(lineWidth: 3.5, lineCap: .round)).rotationEffect(.degrees(-90)).animation(.linear(duration: 0.9), value: t)
            }.padding(2)
        }
    }
}

/// The system's own volume control; on the iPhone's sound or the Watch's.
struct Volume: WKInterfaceObjectRepresentable {
    let local: Bool
    func makeWKInterfaceObject(context: Context) -> WKInterfaceVolumeControl { let v = WKInterfaceVolumeControl(origin: local ? .local : .companion); v.setTintColor(UIColor(green)); return v }
    func updateWKInterfaceObject(_ v: WKInterfaceVolumeControl, context: Context) {}
}

struct MorePage: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var watch = Watch.shared
    var body: some View {
        NavigationStack {
            List {
                HStack { Label("Volume", systemImage: "speaker.wave.2.fill"); Spacer(); Volume(local: watch.here).frame(width: 34, height: 34) }
                let sh = watch.here ? watch.shuffle : phone.state.shuffle, ag = watch.here ? watch.again : phone.state.again
                Button { watch.here ? watch.shuffle.toggle() : phone.send("shuffle") } label: { row("shuffle", sh ? "Shuffle on" : "Shuffle off", sh) }
                Button { if watch.here { watch.again = (watch.again + 1) % 3 } else { phone.send("repeat") } } label: { row(ag == 2 ? "repeat.1" : "repeat", ["Repeat off", "Repeat all", "Repeat this song"][ag], ag > 0) }
                if !watch.here { NavigationLink { SongsPage(list: SongList(key: "queue", title: "Queue", count: 0, art: "")) {} } label: { Label("Queue", systemImage: "list.bullet") } }
                if watch.here {
                    NavigationLink { WatchQueuePage() } label: { Label("Up next", systemImage: "list.bullet") }
                    if let c = watch.current {
                        if watch.has(c.id) { Label("On this Watch", systemImage: "arrow.down.circle.fill").foregroundStyle(green) }
                        else { Button { watch.download([c]) } label: { Label(watch.isDownloading(c.id) ? "Downloading…" : "Download", systemImage: "arrow.down.circle") } }
                        if let a = c.albumId, !a.isEmpty { NavigationLink { AlbumPage(id: a, title: c.albumName ?? "Album") {} } label: { Label("Go to album", systemImage: "opticaldisc") } }
                        if let a = c.artistId, !a.isEmpty { NavigationLink { ArtistPage(id: a, name: c.artist) {} } label: { Label("Go to artist", systemImage: "person") } }
                    }
                    Toggle(isOn: $watch.autoplay) { Label("Autoplay similar", systemImage: "infinity") }.tint(green)
                    NavigationLink { SleepPage() } label: { Label(watch.sleepAt != nil || watch.sleepAtEnd ? "Sleep timer on" : "Sleep timer", systemImage: "moon.zzz").foregroundStyle(watch.sleepAt != nil || watch.sleepAtEnd ? green : .primary) }
                    Button { watch.stop() } label: { Label("Stop, back to iPhone", systemImage: "iphone") }
                }
            }.navigationTitle("More")
        }
    }
    func row(_ icon: String, _ t: String, _ on: Bool) -> some View { Label(t, systemImage: icon).foregroundStyle(on ? green : .primary) }
}

// MARK: - Library

struct LibraryPage: View {
    let openPlayer: () -> Void
    @ObservedObject var phone = Phone.shared
    @ObservedObject var watch = Watch.shared
    @State private var path: [SongList] = []
    var body: some View {
        Group {
            List {
                NavigationLink { SavedPage(openPlayer: openPlayer) } label: {
                    item(AnyView(Image(systemName: "applewatch").font(.system(size: 18)).frame(width: 36, height: 36).background(green.gradient, in: RoundedRectangle(cornerRadius: 5))),
                         "On this Watch", phone.sending > 0 ? "Sending \(phone.sending)…" : count(watch.saved.count))
                }
                ForEach(phone.lists) { l in NavigationLink(value: l) { item(AnyView(Cover(url: l.art, size: 36)), l.title, count(l.count)) } }
            }
            .navigationTitle("iPhone")
            .navigationDestination(for: SongList.self) { SongsPage(list: $0, openPlayer: openPlayer) }
        }
        .onAppear {
            #if DEBUG
            if Demo.page == "list", let l = phone.lists.dropFirst().first { path = [l] }
            #endif
        }
    }
    func count(_ n: Int) -> String { n == 0 ? "No songs yet" : n == 1 ? "1 song" : "\(n) songs" }
    func item(_ pic: AnyView, _ t: String, _ s: String) -> some View {
        HStack(spacing: 9) {
            pic
            VStack(alignment: .leading, spacing: 1) { Text(t).font(.system(size: 15, weight: .semibold)).lineLimit(1); Text(s).font(.system(size: 12)).foregroundStyle(.secondary) }
        }
    }
}

struct SongRow: View {
    let s: Song; let on: Bool
    var body: some View {
        HStack(spacing: 9) {
            Cover(url: s.art, size: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(s.title).font(.system(size: 15)).foregroundStyle(on ? green : .primary).lineLimit(1)
                Text(s.artist).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

/// A list on the iPhone: tap a song to play it there.
struct SongsPage: View {
    let list: SongList
    let openPlayer: () -> Void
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
        phone.send("playList", m); openPlayer()
    }
}

/// Songs kept on the Watch.
struct SavedPage: View {
    let openPlayer: () -> Void
    @ObservedObject var watch = Watch.shared
    @ObservedObject var phone = Phone.shared
    var body: some View {
        List {
            if watch.saved.isEmpty {
                Text(phone.sending > 0 ? "Songs are on their way. This can take a while; keep your Watch near your iPhone." : "Open a list and tap Save to Watch. Then you can listen with headphones, without your iPhone.")
                    .font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear)
            } else {
                Button { watch.shuffle = true; watch.play(watch.saved.shuffled(), at: 0); openPlayer() } label: { Label("Shuffle play", systemImage: "shuffle").font(.system(size: 15, weight: .bold)).foregroundStyle(.black).frame(maxWidth: .infinity) }
                    .listRowBackground(Capsule().fill(green))
                ForEach(Array(watch.saved.enumerated()), id: \.element.id) { i, s in
                    Button { watch.shuffle = false; watch.play(watch.saved, at: i); openPlayer() } label: { SongRow(s: s, on: watch.here && s.id == watch.current?.id) }
                }
                .onDelete { $0.map { watch.saved[$0] }.forEach(watch.remove) }
            }
        }.navigationTitle("On this Watch")
    }
}

struct SleepPage: View {
    @ObservedObject var watch = Watch.shared
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        List {
            ForEach([15, 30, 45, 60], id: \.self) { m in Button("\(m) minutes") { watch.setSleep(minutes: m); dismiss() } }
            Button("End of song") { watch.setSleep(minutes: nil); watch.sleepAtEnd = true; dismiss() }
            if watch.sleepAt != nil || watch.sleepAtEnd { Button("Turn off", role: .destructive) { watch.setSleep(minutes: nil); dismiss() } }
        }.navigationTitle("Sleep timer")
    }
}
