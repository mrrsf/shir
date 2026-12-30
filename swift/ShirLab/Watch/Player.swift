import AVFoundation
import SwiftUI
import WatchKit

/// What's playing. One page: picture, title, the three big buttons, and four things along the bottom. The Digital Crown is the volume.
struct PlayerPage: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var watch = Watch.shared
    @ObservedObject var cloud = Cloud.shared
    @State private var page: Page?
    enum Page: String, Identifiable { case queue, lyrics, more; var id: String { rawValue } }
    var song: Song? { watch.here ? watch.current : phone.state.song }
    var playing: Bool { watch.here ? watch.playing : phone.state.playing }
    var body: some View {
        Group { if let s = song { player(s) } else { empty } }
            .containerBackground(for: .navigation) { backdrop }
            .overlay { if watch.here || Demo2.volume { LevelBar() } }
            .sheet(item: $page) { p in
                NavigationStack {
                    switch p {
                    case .queue: if watch.here { WatchQueuePage() } else { SongsPage(list: SongList(key: "queue", title: "Queue", count: 0, art: "")) }
                    case .lyrics: if let s = song { LyricsPage(song: s) }
                    case .more: MorePage()
                    }
                }
            }
            #if DEBUG
            .onAppear { page = Page(rawValue: Demo.page) }
            #endif
    }
    var empty: some View {
        VStack(spacing: 8) {
            Image(systemName: "music.note").font(.system(size: 30)).foregroundStyle(green)
            Text("Nothing playing").font(.headline)
            Text("Pick a song and it shows here.").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }
    var backdrop: some View {
        ZStack {
            Color.black
            if let s = song {
                AsyncImage(url: URL(string: s.art)) { $0.resizable().scaledToFill() } placeholder: { Color.clear }.blur(radius: 26).opacity(0.55).clipped()
                LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
            }
        }
    }
    func player(_ s: Song) -> some View {
        let liked = watch.here ? cloud.isLiked(s.id) : phone.state.liked, busy = watch.here ? watch.loading : phone.state.loading
        let trouble = watch.here ? watch.problem : phone.problem
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Cover(url: s.art, size: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(s.title).font(.system(size: 15, weight: .bold)).lineLimit(1).minimumScaleFactor(0.85)
                    Text(trouble ?? s.artist).font(.system(size: 12)).foregroundStyle(trouble == nil ? Color.secondary : Color.orange).lineLimit(1)
                    if !watch.here { Label(phone.name, systemImage: phone.via?.icon ?? "iphone").font(.system(size: 10, weight: .semibold)).foregroundStyle(green).lineLimit(1) }
                }
                Spacer(minLength: 0)
                if !watch.here, phone.via == nil { Volume(local: false).frame(width: 40, height: 40).scaleEffect(0.7).frame(width: 30, height: 30) }
            }
            // Here the Crown's level shows in LevelBar; for the iPhone only Apple's own dial knows the level, so that one stays in sight.
            .background(alignment: .trailing) { if watch.here { Volume(local: true).frame(width: 20, height: 20).opacity(0.02).allowsHitTesting(false).accessibilityHidden(true) } }
            Spacer(minLength: 2)
            HStack(spacing: 0) {
                side("backward.end.fill", "Previous") { watch.here ? watch.previous() : phone.send("prev") }
                Spacer(minLength: 0)
                Button { tap(); watch.here ? watch.toggle() : phone.send("toggle") } label: {
                    ZStack {
                        Ring()
                        Circle().fill(.white).padding(6)
                        if busy { ProgressView().tint(.black) }
                        else { Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 24)).foregroundStyle(.black).contentTransition(.symbolEffect(.replace)) }
                    }.frame(width: 70, height: 70)
                }.buttonStyle(.plain).accessibilityLabel(playing ? "Pause" : "Play").handGestureShortcut11()
                Spacer(minLength: 0)
                side("forward.end.fill", "Next") { watch.here ? watch.next() : phone.send("next") }
            }
            Spacer(minLength: 2)
            HStack(spacing: 0) {
                small(liked ? "checkmark.circle.fill" : "plus.circle", liked ? "Liked" : "Like", liked) { if watch.here { Task { await cloud.toggleLike(s) } } else { phone.send("like") } }
                small("quote.bubble", "Lyrics") { page = .lyrics }
                small("list.bullet", "Queue") { page = .queue }
                small("ellipsis", "More") { page = .more }
            }
        }
        .padding(.horizontal, 6).padding(.bottom, 2)
    }
    func tap() { WKInterfaceDevice.current().play(.click) }
    func side(_ icon: String, _ name: String, _ go: @escaping () -> Void) -> some View {
        Button { tap(); go() } label: { Image(systemName: icon).font(.system(size: 22)).frame(width: 48, height: 56).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel(name)
    }
    func small(_ icon: String, _ name: String, _ on: Bool = false, _ go: @escaping () -> Void) -> some View {
        Button { tap(); go() } label: {
            VStack(spacing: 2) { Image(systemName: icon).font(.system(size: 16, weight: .semibold)).frame(height: 18); Text(name).font(.system(size: 9.5, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8) }
                .foregroundStyle(on ? green : .white).frame(maxWidth: .infinity, minHeight: 38).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(name)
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

/// The system's own volume, turned with the Digital Crown while the player is open.
struct Volume: WKInterfaceObjectRepresentable {
    let local: Bool; var crown = true
    func makeWKInterfaceObject(context: Context) -> WKInterfaceVolumeControl {
        let v = WKInterfaceVolumeControl(origin: local ? .local : .companion); v.setTintColor(UIColor(green))
        if crown { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { v.focus() } }
        return v
    }
    func updateWKInterfaceObject(_ v: WKInterfaceVolumeControl, context: Context) {}
}

/// How loud the Watch is.
@MainActor final class Loudness: ObservableObject {
    static let shared = Loudness()
    @Published private(set) var level: Double = Double(AVAudioSession.sharedInstance().outputVolume)
    @Published private(set) var changes = 0
    private var watching: NSKeyValueObservation?
    init() {
        watching = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { [weak self] _, c in
            guard let v = c.newValue else { return }
            Task { @MainActor in guard let self, abs(self.level - Double(v)) > 0.001 else { return }; self.level = Double(v); self.changes += 1 }
        }
    }
}
/// The level beside the Digital Crown while you turn it, on whichever side the Crown is.
struct LevelBar: View {
    @ObservedObject var loud = Loudness.shared
    @State private var shown = false
    private let left = WKInterfaceDevice.current().crownOrientation == .left
    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: loud.level == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.system(size: 9, weight: .bold))
            ZStack(alignment: .bottom) {
                Capsule().fill(.white.opacity(0.3))
                Capsule().fill(green).frame(height: max(6, 58 * loud.level))
            }.frame(width: 6, height: 58)
            Text("\(Int((loud.level * 100).rounded()))").font(.system(size: 10, weight: .bold)).monospacedDigit()
        }
        .foregroundStyle(.white).padding(.vertical, 7).frame(width: 26).background(.black.opacity(0.8), in: Capsule())
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: left ? .topLeading : .topTrailing).padding(.horizontal, 7)      // clear of the rounded edge
        .opacity(shown ? 1 : 0).animation(.easeOut(duration: 0.2), value: shown).animation(.easeOut(duration: 0.12), value: loud.level)
        .allowsHitTesting(false).accessibilityHidden(true)
        .task(id: loud.changes) {
            #if DEBUG
            if Demo.page == "volume" { shown = true; return }
            #endif
            guard loud.changes > 0 else { return }
            shown = true; try? await Task.sleep(nanoseconds: 1_500_000_000); if !Task.isCancelled { shown = false }
        }
    }
}

/// Everything else about what's playing, in plain words.
struct MorePage: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var watch = Watch.shared
    @ObservedObject var devices = Devices.shared
    @State private var boost = Level.boost
    var body: some View {
        List {
            let sh = watch.here ? watch.shuffle : phone.state.shuffle, ag = watch.here ? watch.again : phone.state.again
            HStack { Image(systemName: "speaker.wave.2.fill").frame(width: 24); Text("Volume"); Spacer(minLength: 4); Volume(local: watch.here, crown: false).frame(width: 32, height: 32) }
            Button { watch.here ? watch.shuffle.toggle() : phone.send("shuffle") } label: { row("shuffle", "Shuffle", sh ? "On" : "Off", sh) }
            Button { if watch.here { watch.again = (watch.again + 1) % 3 } else { phone.send("repeat") } } label: { row(ag == 2 ? "repeat.1" : "repeat", "Repeat", ["Off", "Whole list", "This song"][ag], ag > 0) }
            if watch.here {
                let on = watch.sleepAt != nil || watch.sleepAtEnd
                NavigationLink { SleepPage() } label: { row("moon.zzz.fill", "Sleep timer", on ? "On" : "Off", on) }
                Button { Level.boost.toggle(); boost = Level.boost; watch.level() } label: { row("speaker.wave.3.fill", "Louder speaker", boost ? "On" : "Off", boost) }
                Button { watch.autoplay.toggle() } label: { row("infinity", "Similar songs after", watch.autoplay ? "On" : "Off", watch.autoplay) }
                if let s = watch.current { Section("This song") { SongActions(song: s, playing: true) } }
            }
            if watch.here, !watch.source.isEmpty { Section { row("antenna.radiowaves.left.and.right", "From", watch.source, true) } }
            Section("Playing on") {
                Button { if !watch.here { devices.playing.map { devices.playHere(from: $0) } ?? phone.state.song.map { watch.play([$0], at: 0, from: phone.state.position(Date())) } } } label: { place("applewatch", "This Watch", watch.here) }
                ForEach(devices.online) { d in Button { devices.move(to: d); if watch.here { watch.leave() } } label: { place(d.icon, d.name, !watch.here && (phone.via?.id == d.id || (phone.via == nil && d.icon == "iphone"))) } }
                if !devices.online.contains(where: { $0.icon == "iphone" }) { Button { toPhone() } label: { place("iphone", "iPhone", !watch.here && phone.via == nil) } }
            }
        }.navigationTitle("More")
    }
    /// Straight to the iPhone, which also works when Shir isn't open there.
    func toPhone() {
        guard watch.here else { return }
        let l = Array(watch.queue.dropFirst(watch.index).prefix(40)).map(Cloud.track)
        if let d = try? JSONSerialization.data(withJSONObject: l), !l.isEmpty { phone.send("take", ["songs": String(decoding: d, as: UTF8.self), "index": 0, "time": watch.time]) }
        watch.pause(); watch.leave()
    }
    func row(_ icon: String, _ t: String, _ v: String, _ on: Bool) -> some View {
        HStack { Image(systemName: icon).frame(width: 24); Text(t).lineLimit(1).minimumScaleFactor(0.8); Spacer(minLength: 4); Text(v).font(.footnote).lineLimit(1).foregroundStyle(on ? green : .secondary) }
    }
    func place(_ icon: String, _ t: String, _ on: Bool) -> some View {
        HStack { Image(systemName: icon).frame(width: 24); Text(t); Spacer(); if on { Image(systemName: "checkmark").foregroundStyle(green) } }
    }
}

/// Everything you can do with one song. The same list from every place a song is shown.
struct SongActions: View {
    let song: Song; var playing = false
    @ObservedObject var watch = Watch.shared
    @ObservedObject var cloud = Cloud.shared
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        if !playing {
            Button { watch.playNext(song); done() } label: { Label("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") }
            Button { watch.addToQueue(song); done() } label: { Label("Add to queue", systemImage: "text.append") }
        }
        if cloud.signedIn {
            let liked = cloud.isLiked(song.id)
            Button { WKInterfaceDevice.current().play(.click); Task { await cloud.toggleLike(song) } } label: { Label(liked ? "Remove from Liked" : "Like", systemImage: liked ? "checkmark.circle.fill" : "plus.circle").foregroundStyle(liked ? green : .primary) }
        }
        if watch.has(song.id) { Button { watch.remove(song); done() } label: { Label("Remove download", systemImage: "trash") } }
        else if watch.isDownloading(song.id) { Label("Downloading…", systemImage: "arrow.down.circle.dotted").foregroundStyle(.secondary) }
        else if cloud.signedIn { Button { WKInterfaceDevice.current().play(.click); watch.download([song]) } label: { Label("Download", systemImage: "arrow.down.circle") } }
        if let a = song.albumId, !a.isEmpty { Button { Nav.shared.go(.album(a, song.albumName ?? "Album")) } label: { Label("Go to album", systemImage: "opticaldisc") } }
        if let a = song.artistId, !a.isEmpty { Button { Nav.shared.go(.artist(a, song.artist)) } label: { Label("Go to artist", systemImage: "music.mic") } }
    }
    func done() { WKInterfaceDevice.current().play(.success); dismiss() }
}

/// The Watch's queue: tap to jump, swipe to remove.
struct WatchQueuePage: View {
    @ObservedObject var watch = Watch.shared
    var body: some View {
        List {
            if let c = watch.current { Section("Now playing") { SongRow(s: c, on: true) } }
            let next = Array(watch.queue.enumerated()).filter { $0.offset > watch.index }
            Section("Next") {
                if next.isEmpty { Text("Nothing after this song").font(.footnote).foregroundStyle(.secondary) }
                ForEach(next, id: \.offset) { i, s in
                    Button { watch.jump(i) } label: { SongRow(s: s, on: false) }
                        .swipeActions { Button(role: .destructive) { watch.unqueue(i) } label: { Label("Remove", systemImage: "minus.circle") } }
                }
            }
        }.navigationTitle("Queue")
    }
}

/// Lyrics that follow the song; tap a line to jump there.
struct LyricsPage: View {
    let song: Song
    @ObservedObject var watch = Watch.shared
    @ObservedObject var phone = Phone.shared
    @State private var words: Words?
    @State private var looked = false
    var body: some View {
        Group {
            if let w = words {
                if w.lines.isEmpty { ScrollView { Text(w.plain).font(.system(size: 15, weight: .medium)).multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.bottom, 20) } }
                else { TimelineView(.periodic(from: .now, by: 0.5)) { c in follow(w.lines, watch.here ? watch.time : phone.state.position(c.date)) } }
            } else if looked {
                VStack(spacing: 8) { Image(systemName: "quote.bubble").font(.title2).foregroundStyle(.secondary); Text("No lyrics found").foregroundStyle(.secondary) }
            } else { ProgressView() }
        }
        .navigationTitle("Lyrics")
        .task(id: song.id) { words = nil; looked = false; words = await Cloud.shared.lyrics(song); looked = true }
    }
    func follow(_ l: [Words.Line], _ t: Double) -> some View {
        let now = l.lastIndex { $0.t <= t + 0.3 } ?? 0
        return ScrollViewReader { p in
            ScrollView {
                VStack(spacing: 9) {
                    ForEach(l.indices, id: \.self) { i in
                        Text(l[i].text.isEmpty ? "♪" : l[i].text).font(.system(size: 17, weight: .bold)).multilineTextAlignment(.center)
                            .foregroundStyle(i == now ? .white : .white.opacity(0.4)).frame(maxWidth: .infinity).id(i)
                            .onTapGesture { if watch.here { watch.seek(l[i].t) } }
                    }
                }.padding(.vertical, 40)
            }
            .onChange(of: now, initial: true) { _, n in withAnimation(.easeInOut(duration: 0.3)) { p.scrollTo(n, anchor: .center) } }
        }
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

/// Lets the simulator pictures show the level bar.
enum Demo2 {
    #if DEBUG
    static let volume = ProcessInfo.processInfo.arguments.contains("-page=volume")
    #else
    static let volume = false
    #endif
}
