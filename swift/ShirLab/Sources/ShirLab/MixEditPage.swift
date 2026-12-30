import AVFoundation
import SwiftUI

/// The page behind "Auto ›" between two songs of a mixed playlist: how one goes into the next, seen, heard and changed.
@MainActor final class MixEditor: ObservableObject {
    let list: String, a: Track, b: Track
    @Published private(set) var look = MixLook(.blend)
    @Published private(set) var times: MixTimes?
    @Published private(set) var waveA: MixWave?
    @Published private(set) var waveB: MixWave?
    @Published private(set) var beatA: SongBeat?
    @Published private(set) var beatB: SongBeat?
    @Published private(set) var problem: String?
    @Published private(set) var playing = false
    @Published private(set) var making = false
    @Published var moved: Int?              // the song you last slid: it gets the small arrows
    private(set) var auto = MixLook(.blend)
    /// What is really played: a song that's only on YouTube as a video is played as its sound, or as the studio song it belongs to.
    private var realA: Track, realB: Track
    private var sound: AVAudioPlayer?, job: Task<Void, Never>?, last: URL?
    static let lead = 2.0, tail = 2.0

    init(list: String, a: Track, b: Track) { self.list = list; self.a = a; self.b = b; realA = a; realB = b }
    var ready: Bool { times != nil || (look.off && beatA != nil && beatB != nil) }
    /// Shir picks. Goes off as soon as you change anything yourself.
    @Published private(set) var isAuto = true
    /// What Shir picked, in words.
    var picked: String {
        let p = look.preset?.label ?? look.volume.label, more = look.preset != nil ? [] : [look.filter == MixFilter.none ? nil : look.filter.label.lowercased(), look.effect == MixEffect.none ? nil : look.effect.label.lowercased()].compactMap { $0 }
        return "Shir picked: " + ([p] + more).joined(separator: ", ") + ", \(look.bars) bars"
    }
    /// Too far apart in speed to be pulled together.
    var tooFar: Bool { guard let beatA, let beatB else { return false }; return MixTimes.ratio(beatA, beatB).off > MixSound.furthest }

    func load() async {
        guard beatA == nil else { return }
        for (k, t) in [a, b].enumerated() where t.videoType == "video" {
            let s = await Player.shared.sound(of: t)
            if k == 0 { realA = s } else { realB = s }
        }
        let a = realA, b = realB
        for t in [a, b] where !Library.shared.hasAudio(t.id) {
            do { _ = try await Library.shared.job(for: t.id).finished() } catch { problem = "“\(t.title)” couldn't be loaded. Check your connection and try again."; return }
        }
        async let x = BeatStore.shared.draw(a.id); async let y = BeatStore.shared.draw(b.id)
        (waveA, waveB) = await (x, y)
        for t in [a, b] {
            for _ in 0..<100 { BeatStore.shared.full(t.id); if BeatStore.shared.info[t.id]?.whole == true { break }; try? await Task.sleep(nanoseconds: 200_000_000) }
        }
        guard !Task.isCancelled else { return }
        guard waveA != nil, waveB != nil, let p = BeatStore.shared.info[a.id], let q = BeatStore.shared.info[b.id], p.whole, q.whole else { problem = "Shir couldn't find the beat of one of these songs, so it can't mix them."; return }
        auto = MixLook.auto(p, q, waveA, waveB); 
        let own = Library.shared.playlists.first { $0.id == list }?.join(self.a.id, self.b.id); look = own ?? auto; isAuto = own == nil
        beatA = p; beatB = q; place()
    }
    private func place() {
        guard let beatA, let beatB else { return }
        times = MixTimes.place(beatA, beatB, waveA, waveB, look)
        if times == nil, !look.off, look.outAt != nil { look.outAt = nil; times = MixTimes.place(beatA, beatB, waveA, waveB, look) }
        if times == nil, !look.off { problem = "“\(a.title)” is too short for this." }
    }
    /// Your change to it. The preset is whichever one these settings add up to, if any.
    func change(_ f: (inout MixLook) -> Void) {
        var k = look; f(&k); guard k != look else { return }
        if k.preset == look.preset { k.preset = MixPreset.allCases.first { p in p != MixPreset.none && p.recipe == (k.volume, k.eq, k.filter, k.effect, k.loop) } }
        look = k; isAuto = false; Haptics.tab(); place(); again()
    }
    func use(_ p: MixPreset) { isAuto = false; change { let (o, i) = ($0.outAt, $0.inAt); $0.use(p); $0.outAt = o; $0.inAt = i } }
    func custom() { isAuto = false; change { $0.preset = nil } }
    /// Your own version is gone at once, also if you then close the page without the tick.
    func backToAuto() { look = auto; isAuto = true; moved = nil; problem = nil; place(); save(); again() }
    /// Slides a song by this many seconds. nil: put back.
    func slide(_ which: Int, _ secs: Double) {
        guard let t = times, let beatA else { return }
        moved = which
        change { k in
            if which == 0 { k.outAt = min(max(6, t.outAt + secs), max(6, beatA.last - t.beats * t.stepA + t.stepA * 4)) }
            else { k.inAt = min(max(0, t.inAt + secs), max(0, Double(realB.duration > 0 ? realB.duration : 240) - 30)) }
        }
    }
    /// The nearest whole beat to a slide of the finger.
    func beats(_ which: Int, _ secs: Double) -> Double {
        guard let t = times, let beatB else { return 0 }
        let step = which == 0 ? t.stepA : t.matched ? t.stepB : 60 / beatB.bpm
        return (secs / step).rounded() * step
    }

    // MARK: Hearing it
    func toggle() { playing || making ? stop() : start() }
    private func again() { if playing || making { start() } }
    private func start() {
        job?.cancel(); sound?.stop(); sound = nil; playing = false
        guard let t = times, !look.off else { making = false; return }
        making = true
        let k = look, ua = Library.shared.fileURL(realA.id), ub = Library.shared.fileURL(realB.id)
        if Player.shared.isPlaying { Player.shared.pause() }
        job = Task {
            try? await Task.sleep(nanoseconds: 120_000_000); guard !Task.isCancelled else { return }       // several taps in a row: only the last
            let f = await MixRender.make(ua, ub, t, k, lead: Self.lead, tail: Self.tail)
            guard !Task.isCancelled else { if let f { try? FileManager.default.removeItem(at: f) }; return }
            making = false
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default); try? AVAudioSession.sharedInstance().setActive(true)
            guard let f, let p = try? AVAudioPlayer(contentsOf: f), p.play() else { problem = "This change couldn't be played."; return }
            if let last { try? FileManager.default.removeItem(at: last) }
            last = f; sound = p; playing = true
            while p.isPlaying, !Task.isCancelled { try? await Task.sleep(nanoseconds: 100_000_000) }
            if !Task.isCancelled { playing = false; sound = nil }
        }
    }
    func stop() { job?.cancel(); job = nil; sound?.stop(); sound = nil; playing = false; making = false }
    func close() { stop(); if let last { try? FileManager.default.removeItem(at: last) }; last = nil }
    /// Where the green line is: 0 at the start of the change, 1 at its end.
    var spot: Double? {
        guard let sound, let t = times, playing else { return nil }
        let s = sound.currentTime - Self.lead, n = t.length
        if s <= 0 || s >= n || !t.matched { return s / n }
        var lo = 0.0, hi = t.beats; for _ in 0..<14 { let m = (lo + hi) / 2; if t.seconds(m) < s { lo = m } else { hi = m } }
        return lo / t.beats
    }

    // MARK: Keeping it
    func save() {
        let v = isAuto ? nil : look.text, k = Playlist.joinKey(a.id, b.id)
        PlaylistActions.change(list) { p in var d = p.joins ?? [:]; d[k] = v; p.joins = d.isEmpty ? nil : d }
        Haptics.like()
    }
    /// The same kind of change between all the songs (each at its own spot).
    func everywhere() {
        var k = look; k.outAt = nil; k.inAt = nil; let v = isAuto ? nil : k.text
        PlaylistActions.change(list) { p in
            var d: [String: String] = [:]
            if let v { for (x, y) in zip(p.tracks, p.tracks.dropFirst()) { d[Playlist.joinKey(x.id, y.id)] = v } }
            p.joins = d.isEmpty ? nil : d
        }
        save()
    }
}

private enum MixPart: String, Identifiable {
    case bars, volume, eq, filter, effect, loop
    var id: String { rawValue }
    var label: String { switch self { case .bars: "Length"; case .volume: "Volume"; case .eq: "EQ"; case .filter: "Filter"; case .effect: "Effects"; case .loop: "Looping" } }
    var colour: Color { switch self { case .bars: .white; case .volume: Color(red: 0.36, green: 0.66, blue: 0.85); case .eq: Color(red: 0.98, green: 0.81, blue: 0.32); case .filter: Color(red: 0.86, green: 0.56, blue: 0.96); case .effect: Color(white: 0.86); case .loop: Color(red: 0.95, green: 0.65, blue: 0.24) } }
    var about: String { switch self {
        case .bars: "Choose how long your tracks should transition for."
        case .volume: "Choose how loud each track is while both are playing."
        case .eq: "Choose how the bass, middle and highs pass from one track to the other."
        case .filter: "Choose a sweep that takes away the highs or the lows as a track comes in or goes out."
        case .effect: "Choose an effect for the track that's ending. “Out” rings on afterwards, “cut” stops with the track."
        case .loop: "Repeat a few beats of the track that's ending."
    } }
}

struct MixEditPage: View {
    @StateObject private var m: MixEditor
    @Environment(\.dismiss) private var dismiss
    @LabState private var picking: MixPart?
    @LabState private var all = false
    init(list: String, a: Track, b: Track) { _m = StateObject(wrappedValue: MixEditor(list: list, a: a, b: b)) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    song(m.a, m.beatA).padding(.bottom, 26)
                    if let p = m.problem { Text(p).font(.system(size: 15)).foregroundStyle(spGray).multilineTextAlignment(.center).padding(.horizontal, 30).frame(minHeight: 216) }
                    else if m.ready { waves } else { VStack(spacing: 12) { ProgressView(); Text("Listening to both songs…").font(.system(size: 14)).foregroundStyle(spGray) }.frame(height: 232) }
                    song(m.b, m.beatB).padding(.top, 26)
                    if m.problem == nil { controls.disabled(!m.ready).opacity(m.ready ? 1 : 0.4) }
                }.padding(.top, 8).padding(.bottom, 40)
            }
            .background(spBase.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline).toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel("Close without saving") }
                ToolbarItem(placement: .topBarTrailing) { Button { m.save(); dismiss() } label: { Image(systemName: "checkmark").foregroundStyle(m.ready ? Color.black : Color.gray) }.modifier(GreenButton()).disabled(!m.ready).accessibilityLabel("Save") }
                // Each its own round button, not joined into one.
                if #available(iOS 26, *) { ToolbarSpacer(.fixed, placement: .topBarTrailing) }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { m.backToAuto() } label: { Label("Back to Auto", systemImage: "sparkles") }
                        Button { m.change { $0.outAt = nil; $0.inAt = nil }; m.moved = nil } label: { Label("Put both songs back in place", systemImage: "arrow.uturn.backward") }
                        Button { all = true } label: { Label("Use for the whole playlist", systemImage: "square.stack.3d.down.right") }
                    } label: { Image(systemName: "ellipsis") }.disabled(!m.ready)
                }
            }
        }
        .foregroundStyle(.white).preferredColorScheme(.dark).presentationDragIndicator(.visible)
        .task { await m.load() }
        .onDisappear { m.close() }
        .sheet(item: $picking) { p in MixPicker(part: p, m: m) }
        .confirmationDialog("Use this between all the songs in this playlist?", isPresented: $all, titleVisibility: .visible) { Button("Use for All") { m.everywhere(); dismiss() } } message: { Text("It replaces the transitions you've chosen in this playlist.") }
    }

    private func song(_ t: Track, _ b: SongBeat?) -> some View {
        HStack(spacing: 12) {
            Artwork(url: t.art, size: 48).clipShape(RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 3) { Text(t.title).font(.system(size: 16)).lineLimit(1); Text(t.artistLine).font(.system(size: 13)).foregroundStyle(spGray).lineLimit(1) }
            Spacer(minLength: 8)
            MixLabel(b: b, seconds: t.duration)
        }.padding(.horizontal, 16)
    }

    // MARK: The two songs, one above the other
    private var waves: some View {
        GeometryReader { g in
            let w = g.size.width, box = w * 0.68, x0 = (w - box) / 2
            ZStack(alignment: .topLeading) {
                MixCanvas(look: m.look, times: m.times, a: m.waveA, b: m.waveB, beatB: m.beatB, x0: x0, box: box, slide: { m.slide($0, m.beats($0, $1)) })
                if let k = m.moved, !m.look.off { arrows(k, x0, box) }
                if m.playing {
                    TimelineView(.animation) { _ in
                        if let s = m.spot { Rectangle().fill(spGreen).frame(width: 3, height: 216).clipShape(Capsule()).offset(x: x0 + s * box - 1.5) }
                    }.allowsHitTesting(false)
                }
                Button { m.toggle() } label: {
                    ZStack {
                        if m.making { ProgressView().controlSize(.small) } else { Image(systemName: m.playing ? "stop.fill" : "play.fill").font(.system(size: 18)) }
                    }.frame(width: 48, height: 32).background(Color(white: 0.29), in: RoundedRectangle(cornerRadius: 11)).overlay(RoundedRectangle(cornerRadius: 11).stroke(.white.opacity(0.1)))
                }.buttonStyle(Press()).position(x: w / 2, y: 108).disabled(m.look.off).accessibilityLabel(m.playing ? "Stop" : "Listen")
                Button { picking = .bars } label: {
                    HStack(spacing: 5) { Text("\(m.look.bars) bars").font(.system(size: 14)); Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)) }
                        .padding(.horizontal, 12).frame(height: 32).background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 10)).overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.06)))
                }.buttonStyle(Press()).position(x: w / 2, y: 216).disabled(m.look.off).opacity(m.look.off ? 0 : 1)
            }
        }.frame(height: 232)
    }
    /// A hundredth of a second at a time, for the song you've just slid.
    private func arrows(_ k: Int, _ x0: CGFloat, _ box: CGFloat) -> some View {
        ForEach([-1.0, 1], id: \.self) { d in
            Button { m.slide(k, d * -0.01) } label: { Image(systemName: d < 0 ? "chevron.left" : "chevron.right").font(.system(size: 13, weight: .bold)).frame(width: 30, height: 44).background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8)) }
                .buttonStyle(Press()).position(x: d < 0 ? x0 - 20 : x0 + box + 20, y: k == 0 ? 59 : 157).accessibilityLabel(d < 0 ? "A little to the left" : "A little to the right")
        }
    }

    // MARK: Presets and settings
    private var controls: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) { Rectangle().fill(.white.opacity(0.13)).frame(height: 1); Text("Presets").font(.system(size: 14)).foregroundStyle(spGray).fixedSize(); Rectangle().fill(.white.opacity(0.13)).frame(height: 1) }
                .padding(.horizontal, 16).padding(.top, 34).padding(.bottom, 18)
            ScrollViewReader { r in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        chip("Custom", nil, !m.isAuto && m.look.preset == nil) { m.custom() }.id("custom")
                        chip("Auto", "sparkles", m.isAuto) { m.backToAuto() }.id("auto")
                        ForEach(MixPreset.allCases, id: \.self) { p in chip(p.label, nil, !m.isAuto && m.look.preset == p) { m.use(p) }.id(p.rawValue) }
                    }.padding(.horizontal, 16)
                }
                .onChange(of: m.look.preset) { _, _ in go(r) }.onChange(of: m.isAuto) { _, _ in go(r) }
                .onChange(of: m.ready) { _, _ in go(r) }
            }
            if m.isAuto, m.ready { Text(m.picked).font(.system(size: 13)).foregroundStyle(spGray).multilineTextAlignment(.center).padding(.horizontal, 20).padding(.top, 12) }
            VStack(spacing: 0) {
                row(.volume, m.look.volume.label, false); row(.eq, m.look.eq.label, m.look.eq == MixEQ.none); row(.filter, m.look.filter.label, m.look.filter == MixFilter.none)
                row(.effect, m.look.effect.label, m.look.effect == MixEffect.none); row(.loop, m.look.loop.label, m.look.loop == MixLoop.none)
                Toggle(isOn: Binding(get: { m.look.match && !m.tooFar }, set: { v in m.change { $0.match = v } })) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Beatmatching").font(.system(size: 16))
                        if m.tooFar { Text("These two are too far apart in speed to be pulled together.").font(.system(size: 13)).foregroundStyle(spGray) }
                    }
                }.tint(spGreen).disabled(m.tooFar).frame(minHeight: 56).padding(.horizontal, 20)
            }.padding(.top, 14).disabled(m.look.off).opacity(m.look.off ? 0.35 : 1)
        }
    }
    private func go(_ r: ScrollViewProxy) { withAnimation { r.scrollTo(m.isAuto ? "auto" : m.look.preset?.rawValue ?? "custom", anchor: .center) } }
    private func chip(_ t: String, _ icon: String?, _ on: Bool, _ f: @escaping () -> Void) -> some View {
        Button(action: f) {
            HStack(spacing: 8) { if let icon { Image(systemName: icon).font(.system(size: 13)) }; Text(t).font(.system(size: 14)) }
                .padding(.horizontal, 12).frame(minWidth: 94).frame(height: 48).foregroundStyle(on ? .black : .white).background(on ? .white : Color(white: 0.16), in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(Press()).accessibilityAddTraits(on ? .isSelected : [])
    }
    private func row(_ p: MixPart, _ v: String, _ none: Bool) -> some View {
        Button { picking = p } label: {
            HStack(spacing: 12) {
                Capsule().fill(p.colour.opacity(none ? 0.75 : 1)).frame(width: 3, height: 17)
                Text(p.label).font(.system(size: 16)); Spacer(minLength: 10)
                Text(v).font(.system(size: 16)).foregroundStyle(spGray).lineLimit(1).minimumScaleFactor(0.8); Image(systemName: "chevron.down").font(.system(size: 13, weight: .medium)).foregroundStyle(spGray)
            }.frame(height: 56).padding(.horizontal, 28).contentShape(Rectangle())
        }.buttonStyle(Press())
    }
}

/// The tick is green, as on Spotify.
private struct GreenButton: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) { content.buttonStyle(.glassProminent).tint(spGreen) } else { content.buttonStyle(.borderedProminent).buttonBorderShape(.circle).tint(spGreen) }
    }
}

/// What a setting can be: every choice at once, heard as soon as it's tapped while the change is playing.
private struct MixPicker: View {
    let part: MixPart
    @ObservedObject var m: MixEditor
    private struct Choice: Identifiable { let id: String, on: Bool, run: @MainActor () -> Void }
    private func make<T: RawRepresentable & CaseIterable & Equatable>(_ k: WritableKeyPath<MixLook, T>, _ name: (T) -> String) -> [Choice] {
        T.allCases.map { v in Choice(id: name(v), on: m.look[keyPath: k] == v) { m.change { $0[keyPath: k] = v } } }
    }
    private var choices: [Choice] {
        switch part {
        case .bars: [2, 4, 8].map { n in Choice(id: "\(n) bars", on: m.look.bars == n) { m.change { $0.bars = n } } }
        case .volume: make(\.volume) { $0.label }
        case .eq: make(\.eq) { $0.label }
        case .filter: make(\.filter) { $0.label }
        case .effect: make(\.effect) { $0.label }
        case .loop: make(\.loop) { $0.label }
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if part != .bars { HStack(spacing: 10) { Capsule().fill(part.colour).frame(width: 3, height: 17); Text(part.label).font(.system(size: 17, weight: .bold)); Spacer(); Button { m.toggle() } label: { Image(systemName: m.playing || m.making ? "stop.fill" : "play.fill").frame(width: 44, height: 32).background(Color(white: 0.24), in: RoundedRectangle(cornerRadius: 10)) }.buttonStyle(Press()).accessibilityLabel(m.playing ? "Stop" : "Listen") } }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: part == .bars || part == .loop ? 3 : 2), spacing: 8) {
                    ForEach(choices) { c in
                        Button { c.run() } label: {
                            Text(c.id).font(.system(size: 14)).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.8).padding(.horizontal, 6).frame(maxWidth: .infinity).frame(height: 48)
                                .foregroundStyle(c.on ? .black : .white).background(c.on ? .white : Color(white: 0.21), in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(Press()).accessibilityAddTraits(c.on ? .isSelected : [])
                    }
                }
                Text(part.about).font(.system(size: 14)).foregroundStyle(spGray)
            }.padding(.horizontal, 16).padding(.top, 34).padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .foregroundStyle(.white).background(Color(white: 0.12).ignoresSafeArea()).preferredColorScheme(.dark)
        .presentationDetents(part == .bars ? [.height(200)] : part == .loop ? [.height(320)] : [.medium]).presentationDragIndicator(.visible)
        .presentationBackgroundInteraction(.enabled)
    }
}

/// Both songs' sound, the part where they overlap, and the lines of what happens to each.
private struct MixCanvas: View {
    let look: MixLook, times: MixTimes?, a: MixWave?, b: MixWave?, beatB: SongBeat?
    let x0: CGFloat, box: CGFloat
    let slide: (Int, Double) -> Void
    @LabState private var drag: (which: Int, dx: CGFloat)?
    @LabState private var refused = false
    private let mid: [CGFloat] = [59, 157], half: CGFloat = 39

    /// Seconds of the song across the box.
    private func span(_ k: Int) -> Double { guard let t = times else { return 8 }; return t.beats * (k == 0 || !t.matched ? t.stepA : t.stepB) }
    private func from(_ k: Int) -> Double { guard let t = times else { return k == 0 ? Double(a?.low.count ?? 0) / MixWave.perSec - 8 : 0 }; return k == 0 ? t.outAt : t.inAt }

    var body: some View {
        Canvas(rendersAsynchronously: false) { c, size in
            // Reaches past the page's sides, to the edges of the glass.
            let out: CGFloat = 200, shape = Path(roundedRect: CGRect(x: x0 + out, y: 0, width: box, height: 216), cornerRadius: 13)
            c.fill(shape, with: .color(Color(white: 0.14)))
            var grid = Path(); for i in 1..<32 where i != 16 { let x = x0 + out + box * CGFloat(i) / 32; grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: 216)) }
            c.stroke(grid, with: .color(.white.opacity(0.055)), lineWidth: 0.5)
            var one = Path(); one.move(to: CGPoint(x: x0 + out + box / 2, y: 0)); one.addLine(to: CGPoint(x: x0 + out + box / 2, y: 216)); c.stroke(one, with: .color(.white.opacity(0.14)), lineWidth: 1.5)
            wave(&c, 0, a, size, out); wave(&c, 1, b, size, out)
            guard !look.off, times != nil else { return }
            lines(&c, x0 + out)
        }
        .frame(height: 216).padding(.horizontal, -200)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 10).onChanged { v in
            if drag == nil, !refused { if look.off || times == nil || abs(v.translation.height) > abs(v.translation.width) { refused = true } else { drag = (v.startLocation.y < 108 ? 0 : 1, 0) } }
            if drag != nil { drag!.dx = v.translation.width }
        }.onEnded { v in
            if let d = drag { slide(d.which, -Double(d.dx / box) * span(d.which)) }
            withAnimation(.easeOut(duration: 0.15)) { drag = nil }; refused = false
        })
        .accessibilityElement().accessibilityLabel("The end of the first song and the start of the next. Slide either one to move it.")
    }
    private func wave(_ c: inout GraphicsContext, _ k: Int, _ w: MixWave?, _ size: CGSize, _ out: CGFloat) {
        guard let w else { return }
        let left = x0 + out, per = span(k) / Double(box), start = from(k) - Double(drag?.which == k ? drag!.dx : 0) * per, step: CGFloat = 1.5, n = w.low.count
        func shape(_ v: (Int) -> Float, _ x1: CGFloat, _ x2: CGFloat) -> Path {
            var top: [CGPoint] = [], x = x1
            while x <= x2 {
                let s = start + Double(x - left) * per, i = Int((s * MixWave.perSec).rounded(.down)), j = max(i, Int((s + Double(step) * per) * MixWave.perSec))
                var p: Float = 0; if j >= 0, i < n { for q in max(0, i)...max(0, min(n - 1, j)) where q < n { p = max(p, v(q)) } }
                top.append(CGPoint(x: x, y: mid[k] - CGFloat(p) * 31)); x += step
            }
            var path = Path(); path.addLines(top); for q in top.reversed() { path.addLine(to: CGPoint(x: q.x, y: 2 * mid[k] - q.y)) }; path.closeSubpath(); return path
        }
        // The part you won't hear is dark.
        let cut = k == 0 ? left + box : left
        for (x1, x2, heard) in k == 0 ? [(0, cut, true), (cut, size.width, false)] : [(0, cut, false), (cut, size.width, true)] as [(CGFloat, CGFloat, Bool)] {
            var g = c; g.opacity = heard || look.off ? 1 : 0.2
            g.fill(shape({ w.low[$0] }, x1, x2), with: .color(Color(red: 0.12, green: 0.20, blue: 0.68)))
            g.fill(shape({ w.mid[$0] }, x1, x2), with: .color(Color(red: 0.77, green: 0.54, blue: 0.27)))
            g.fill(shape({ min(w.low[$0], w.mid[$0]) }, x1, x2), with: .color(Color(red: 0.49, green: 0.31, blue: 0.16)))
            g.fill(shape({ min(w.high[$0], max(w.low[$0], w.mid[$0])) }, x1, x2), with: .color(Color(red: 0.94, green: 0.91, blue: 0.84)))
        }
    }
    private func lines(_ c: inout GraphicsContext, _ left: CGFloat) {
        let n = 120, khaki = Color(red: 0.83, green: 0.75, blue: 0.48), thick = StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
        func x(_ i: Int) -> CGFloat { left + box * CGFloat(i) / CGFloat(n) }
        func draw(_ k: Int, _ colour: Color, _ y: (Double) -> CGFloat) { var p = Path(); p.addLines((0...n).map { CGPoint(x: x($0), y: y(Double($0) / Double(n))) }); c.stroke(p, with: .color(colour), style: thick) }
        for k in 0...1 {
            let m = mid[k], top = m - half, low = m + half
            // Looping: where each round begins.
            if k == 0, look.loop != .none, let t = times {
                var p = Path(), was = -1.0
                for i in 0...480 { let b = t.beats * Double(i) / 480, at = look.loop.at(min(b, t.beats - 0.001), of: t.beats); if at < was || i == 0 { let px = left + box * CGFloat(i) / 480; p.move(to: CGPoint(x: px, y: top + 4)); p.addLine(to: CGPoint(x: px, y: low - 4)); p.move(to: CGPoint(x: px, y: low - 4)); p.addLine(to: CGPoint(x: px + 5, y: low - 4)) }; was = at }
                c.stroke(p, with: .color(MixPart.loop.colour), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            }
            if look.filter == .noiseOut { if k == 0 { draw(k, MixPart.filter.colour) { low - CGFloat(MixCurve.noise($0)) * half * 1.7 } } }
            else if let l = k == 0 ? look.filter.out?.low : look.filter.into { draw(k, MixPart.filter.colour) { x in let f = MixCurve.filter(look.filter, x), v = k == 0 ? f.a : f.b; return m + CGFloat(l ? v : -v) * half * 0.86 } }
            if k == 0, look.effect != .none { draw(k, MixPart.effect.colour) { x in let e = MixCurve.effect(look.effect, x); return low - CGFloat(e.wet) * half * 1.5 } }
            if look.eq != .none {
                func band(_ f: @escaping (MixCurve.Bands) -> Double) -> (Double) -> CGFloat { { x in let e = MixCurve.eq(look.eq, x); return m + CGFloat(1 - f(k == 0 ? e.a : e.b)) * half } }
                if look.eq == .threeBand || (look.eq == .startFadeOut && k == 0) { draw(k, khaki, band { $0.high }); draw(k, khaki, band { $0.mid }) }
                draw(k, MixPart.eq.colour, band { $0.low })
            }
            // Volume: from the bottom when the next song comes in, to the bottom when the first one goes.
            func y(_ v: Double) -> CGFloat { low - CGFloat(v) * half * 2 }
            var p = Path(); let v = { (q: Double) -> Double in let g = MixCurve.volume(look.volume, q); return k == 0 ? g.a : g.b }
            p.move(to: CGPoint(x: left, y: k == 0 ? y(v(0)) : low))
            for i in 0...n { p.addLine(to: CGPoint(x: x(i), y: y(v(Double(i) / Double(n))))) }
            if k == 0 { p.addLine(to: CGPoint(x: left + box, y: low)) }
            c.stroke(p, with: .color(MixPart.volume.colour), style: thick)
        }
    }
}
