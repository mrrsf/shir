import SwiftUI
import ShirKosher

// Apple Music theme: list pages (album, playlist, Favourite Songs, Downloaded, mixes, categories), "see all" grids,
// the moving mix artwork, and Home's tall Top Picks cards. Modelled on the Music app in iOS 27.

// MARK: Moving artwork

/// The slowly flowing colour artwork Apple uses for its mixes (New Music, Favourites…), in one hue per mix.
struct AMMixArt: View {
    let hue: Double
    var title: String? = nil
    var animate = true
    static func wrap(_ x: Double) -> Double { x - floor(x) }
    /// 16 colours for a 4 x 4 mesh: the mix's own colour, deep and full, with folds of its neighbours on the wheel (one bright, one cool).
    static func tones(_ h: Double) -> [SIMD3<Double>] {
        func c(_ dh: Double, _ s: Double, _ b: Double) -> SIMD3<Double> {
            var r: CGFloat = 0, g: CGFloat = 0, l: CGFloat = 0, a: CGFloat = 0
            UIColor(hue: wrap(h + dh), saturation: s, brightness: b, alpha: 1).getRed(&r, green: &g, blue: &l, alpha: &a)
            return SIMD3(Double(r), Double(g), Double(l))
        }
        let full = c(0, 0.95, 0.88), deep = c(-0.02, 1, 0.52), warm = c(0.06, 0.92, 0.95), bright = c(0.14, 0.82, 0.96), cool = c(-0.07, 0.88, 0.86), soft = c(0.02, 0.6, 1)
        return [full, warm, deep, cool, warm, bright, full, deep, deep, soft, warm, full, cool, full, bright, deep]
    }
    /// At time t: every 9 seconds each patch has become the one beside it, without a jump.
    static func colors(_ h: Double, _ t: Double) -> [Color] {
        let c = tones(h), k = Int((t / 9).truncatingRemainder(dividingBy: 16)), f = (t / 9) - floor(t / 9), e = f * f * (3 - 2 * f)
        return (0..<16).map { i in let x = c[(i + k) % 16], y = c[(i + k + 1) % 16], m = x + (y - x) * e; return Color(red: m.x, green: m.y, blue: m.z) }
    }
    /// A 4 x 4 grid whose inner points wander and whose edge points slide along the edges.
    static func points(_ t: Double) -> [SIMD2<Float>] {
        var out: [SIMD2<Float>] = []
        for row in 0..<4 {
            for col in 0..<4 {
                let i = Double(row * 4 + col)
                var x = Float(col) / 3, y = Float(row) / 3
                let dx = Float(sin(t * (0.5 + 0.07 * i) + i * 1.7)) * 0.12, dy = Float(cos(t * (0.45 + 0.05 * i) + i * 2.3)) * 0.12
                if col != 0 && col != 3 { x += dx }
                if row != 0 && row != 3 { y += dy }
                out.append(SIMD2(x, y))
            }
        }
        return out
    }
    var body: some View {
        GeometryReader { g in
            ZStack {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animate)) { tl in
                    let t = tl.date.timeIntervalSinceReferenceDate
                    if #available(iOS 18.0, *) {
                        // By the clock, so the card and the page it grows into are at the same moment of the flow.
                        MeshGradient(width: 4, height: 4, points: Self.points(t), colors: Self.colors(hue, t), colorSpace: .perceptual)
                    } else {
                        let c = Self.colors(hue, 0)
                        LinearGradient(colors: [c[1], c[4], c[7]], startPoint: UnitPoint(x: 0.5 + 0.5 * sin(t / 5), y: 0), endPoint: UnitPoint(x: 0.5 - 0.5 * sin(t / 6), y: 1))
                    }
                }
                if let title {
                    Text(title).font(.system(size: g.size.width * 0.16, weight: .bold)).foregroundStyle(.white)
                        .multilineTextAlignment(.center).lineLimit(3).minimumScaleFactor(0.5)
                        .shadow(color: .black.opacity(0.12), radius: 8)
                        .padding(g.size.width * 0.1)
                }
            }
        }
    }
}

/// Favourite Songs' artwork: a red star on pale grey, like the Music app's.
struct AMSymbolArt: View {
    let symbol: String
    var body: some View {
        GeometryReader { g in
            ZStack {
                Color(red: 0.92, green: 0.93, blue: 0.94)
                Image(systemName: symbol).font(.system(size: min(g.size.width, g.size.height) * 0.42, weight: .semibold)).foregroundStyle(amAccent)
            }
        }
    }
}

// MARK: List page

/// What's on the page: header art, title, Shuffle / Play / one more button, the songs, and "N songs, M minutes".
struct AMListShell<Art: View>: View {
    enum Header { case fullBleed, inset }
    let title: String
    var titleMark: String? = nil              // e.g. the star after "Favourite Songs"
    var subtitle: String? = nil
    var subtitleTap: (() -> Void)? = nil
    var meta: String? = nil
    var about: String? = nil
    var header: Header = .fullBleed
    var tint: Color = Color(white: 0.17)
    let songs: [Track]
    var emptyText = "Nothing here yet."
    var numbered = false
    var loading = false
    /// An album's release day, on its own line above the number of songs (as the Music app does).
    var released: String? = nil
    var playlist: Playlist? = nil
    var sortKey: String? = nil
    var removal: (label: String, run: @MainActor ([Track]) -> Void)? = nil
    var share: String? = nil
    var menu: AnyView? = nil
    /// The button right of Play; downloads everything when not set.
    var right: AnyView? = nil
    @ViewBuilder let art: (CGFloat) -> Art
    @ObservedObject var lib = Library.shared
    @ObservedObject var now = NowID.shared
    @LabState private var sortChoice: SongSort?
    @LabState private var picked: Set<String>?
    @LabState private var confirming = false
    @LabState private var sheetFor: Track?
    var sort: SongSort {
        sortChoice ?? sortKey.flatMap { UserDefaults.standard.string(forKey: "sort." + $0) }.flatMap(SongSort.init) ?? .added
    }
    var page: Color { amDeeper(tint) }
    /// The song that's playing: red, but not on a page that's coloured itself.
    var nowTone: Color {
        var s: CGFloat = 0; UIColor(tint).getHue(nil, saturation: &s, brightness: nil, alpha: nil)
        return s < 0.35 ? amAccent : .white
    }
    /// The quieter words take the page's colour: pinkish on a red page, pale blue on a blue one.
    var soft: Color {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(tint).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return s < 0.15 ? .white.opacity(0.55) : Color(hue: h, saturation: min(0.42, s * 0.5), brightness: 1).opacity(0.76)
    }
    var body: some View {
        let shown = sort.apply(songs)
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            // The Duo open and wider than tall: cover, title and buttons on the left, the songs on the right.
            let split = w > h && w >= 820
            // A phone or the Duo's outer screen on its side: cover beside the title and buttons, the songs below.
            let side = !split && w > h && w >= 560
            if split {
                ZStack(alignment: .topLeading) {
                // Like the Music app: the artwork covers most of the page from the top-left corner and fades away towards
                // the songs and the bottom, so the page takes its colour; the title sits about halfway down over it.
                if header == .fullBleed {
                    art(max(w * 0.6, h)).frame(width: w * 0.6, height: h * 0.86).clipped()
                        .mask(LinearGradient(stops: [.init(color: .black, location: 0.5), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
                        .mask(LinearGradient(stops: [.init(color: .black, location: 0.45), .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing))
                        .modifier(AMExtend())
                        .ignoresSafeArea(.container, edges: [.top, .leading])
                        .allowsHitTesting(false)
                }
                HStack(alignment: .top, spacing: 0) {
                    let col = w * 0.555
                    ScrollView {
                        VStack(spacing: 0) {
                            if header == .fullBleed { Color.clear.frame(height: max(0, h * 0.57 - 24)) }
                            else { inset(min(w * 0.3, h - 300, 330)) }
                            titleBlock(.center).padding(.top, header == .fullBleed ? 0 : 18)
                            buttons.padding(.top, 18)
                            if let about, !about.isEmpty {
                                Text(about).font(.subheadline).foregroundStyle(soft).multilineTextAlignment(.center).padding(.top, 14)
                            }
                        }.padding(.horizontal, 24).padding(.top, 24).padding(.bottom, amBottom + 40)
                    }
                    .frame(width: col)
                    ScrollView {
                        VStack(spacing: 0) {
                            rows(shown, wide: true)
                            footer(shown)
                        }.padding(.top, 32).padding(.bottom, amBottom + 40)
                    }.modifier(AMSwipeRoom())
                }
                }
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        if side {
                            HStack(alignment: .center, spacing: 28) {
                                inset(min(h * 0.6, 300)).padding(.top, 0)
                                VStack(alignment: .leading, spacing: 0) {
                                    titleBlock(.leading)
                                    buttons.padding(.top, 22)
                                }
                                Spacer(minLength: 0)
                            }.pageEdge().padding(.top, 12)
                        } else {
                            top(w)
                            titleBlock(.center).padding(.horizontal, 24).padding(.top, header == .fullBleed ? 0 : 18)
                            buttons.padding(.top, 18)
                        }
                        if let about, !about.isEmpty {
                            AMAbout(text: about, tone: soft).frame(maxWidth: .infinity, alignment: .leading)
                                .pageEdge().padding(.top, 18)
                        }
                        rows(shown, wide: w >= 560).padding(.top, 20)
                        footer(shown)
                    }
                    .frame(maxWidth: side ? .infinity : 760).frame(maxWidth: .infinity)
                    .padding(.bottom, amBottom + 40)
                }
                .modifier(AMSwipeRoom())
                .ignoresSafeArea(.container, edges: header == .fullBleed && !side ? .top : [])
            }
        }
        .background(page.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar { toolbar }
        .confirmationDialog(removalTitle, isPresented: $confirming, titleVisibility: .visible) {
            if let removal, let sel = picked {
                Button(removal.label, role: .destructive) { removal.run(songs.filter { sel.contains($0.id) }); withAnimation { picked = nil } }
            }
        }
        .onChange(of: songs.count) { if songs.isEmpty { picked = nil } }
        .trackSheet($sheetFor, beside: nil)
        .preferredColorScheme(.dark)
    }
    /// Full-bleed: the art fills the width and fades into the page; inset: a rounded cover in the middle.
    @ViewBuilder func top(_ w: CGFloat) -> some View {
        switch header {
        case .fullBleed:
            let h = min(w, 560)
            art(max(w, h)).frame(width: w, height: h).clipped()
                .modifier(AMExtend())
                .overlay(LinearGradient(stops: [.init(color: page.opacity(0), location: 0.5), .init(color: page.opacity(0.75), location: 0.85), .init(color: page, location: 1)], startPoint: .top, endPoint: .bottom))
                .padding(.bottom, -64)
        case .inset:
            inset(min(w * 0.58, 330)).padding(.top, 12)
        }
    }
    /// The rounded cover with its shadow (albums; every page when the screen is on its side).
    func inset(_ s: CGFloat) -> some View {
        art(s).frame(width: s, height: s)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(.white.opacity(0.1), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.35), radius: 22, y: 12)
    }
    func titleBlock(_ align: HorizontalAlignment) -> some View {
        VStack(alignment: align, spacing: 3) {
            HStack(spacing: 6) {
                Text(title).font(.title2.bold()).foregroundStyle(.white).multilineTextAlignment(align == .center ? .center : .leading)
                if let titleMark { Image(systemName: titleMark).font(.headline).foregroundStyle(.white) }
            }
            if let subtitle {
                Text(subtitle).font(.title3).foregroundStyle(.white).multilineTextAlignment(align == .center ? .center : .leading)
                    .onTapGesture { subtitleTap?() }
            }
            if let meta { Text(meta).font(.footnote.weight(.semibold)).foregroundStyle(soft).padding(.top, 2) }
        }
    }
    var buttons: some View {
        HStack(spacing: 14) {
            circle("shuffle", "Shuffle") { Player.shared.shuffle = true; Player.shared.play(songs.shuffled()) }
            Button { Player.shared.shuffle = false; Player.shared.play(sort.apply(songs)) } label: {
                Label("Play", systemImage: "play.fill").font(.headline).foregroundStyle(.black)
                    .frame(width: 160, height: 48).background(.white, in: Capsule())
            }.buttonStyle(Press())
            if let right { right } else {
                let all = !songs.isEmpty && songs.allSatisfy(lib.isDownloaded)
                circle(all ? "checkmark" : "arrow.down", all ? "Downloaded" : "Download") { if !all { songs.forEach(lib.download) } }
            }
        }
        .disabled(songs.isEmpty)
        .opacity(songs.isEmpty ? 0.5 : 1)
    }
    func circle(_ icon: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 48, height: 48).background(.white.opacity(0.13), in: Circle())
        }.buttonStyle(Press()).accessibilityLabel(label)
    }
    func time(_ s: Int) -> String { String(format: "%d:%02d", s / 60, s % 60) }
    @ViewBuilder func rows(_ shown: [Track], wide: Bool = false) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            Divider().overlay(.white.opacity(0.15))
            ForEach(Array(shown.enumerated()), id: \.offset) { i, t in
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        if let picked {
                            let on = picked.contains(t.id)
                            Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 22)).foregroundStyle(on ? amAccent : .secondary)
                        }
                        if numbered {
                            Group {
                                if now.playing(t.id) { Image(systemName: "waveform").foregroundStyle(amAccent).symbolEffect(.variableColor.iterative, isActive: Player.shared.isPlaying) }
                                else { Text("\(i + 1)").foregroundStyle(.white.opacity(0.5)) }
                            }.font(.body.monospacedDigit()).frame(width: 26, alignment: .leading)
                        } else {
                            Artwork(url: t.art, size: 48).clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.title).font(now.playing(t.id) && nowTone == .white ? .body.bold() : .body).foregroundStyle(now.playing(t.id) ? nowTone : Color.white).lineLimit(1)
                            if !numbered { Text(t.artistLine).font(.subheadline).foregroundStyle(soft).lineLimit(1) }
                        }
                        Spacer(minLength: 8)
                        if lib.isDownloaded(t) { Image(systemName: "arrow.down.circle.fill").font(.caption).foregroundStyle(.white.opacity(0.45)) }
                        // Room to spare (on its side, the Duo open): each song's length on an album; a playlist has none, like the Music app.
                        if wide && numbered && t.duration > 0 { Text(time(t.duration)).font(.body.monospacedDigit()).foregroundStyle(.white.opacity(0.5)).padding(.leading, 8) }
                        if picked == nil {
                            if let p = playlist {
                                Menu {
                                    TrackMenu(t: t)
                                    Button(role: .destructive) { lib.remove(t, from: p) } label: { Label("Remove from Playlist", systemImage: "minus.circle") }
                                } label: { Image(systemName: "ellipsis").foregroundStyle(.white.opacity(0.7)).frame(width: 36, height: 40).contentShape(Rectangle()) }
                            } else {
                                Button { sheetFor = t } label: { Image(systemName: "ellipsis").foregroundStyle(.white.opacity(0.7)).frame(width: 36, height: 40).contentShape(Rectangle()) }
                                    .buttonStyle(Press()).accessibilityLabel("More")
                            }
                        }
                    }
                    .padding(.vertical, numbered ? 11 : 4)
                    // Favourite songs get a small star in the margin, like the Music app.
                    .overlay(alignment: .leading) {
                        if lib.isLiked(t) { Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(.white.opacity(0.45)).offset(x: -13) }
                    }
                    .contentShape(Rectangle())
                    .modifier(AMSwipes(t: t, on: picked == nil))
                    Divider().overlay(.white.opacity(0.15)).padding(.leading, numbered ? 38 : 60)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    if var sel = picked {
                        if sel.contains(t.id) { sel.remove(t.id) } else { sel.insert(t.id) }
                        picked = sel; Haptics.tab()
                    } else { Player.shared.play(shown, at: i) }
                }
                .contextMenu { TrackMenu(t: t) }
            }
            if loading { SkeletonRows().padding(.top, 6) }
        }.pageEdge()
    }
    @ViewBuilder func footer(_ shown: [Track]) -> some View {
        if !shown.isEmpty {
            let secs = shown.reduce(0) { $0 + $1.duration }, mins = Int((Double(secs) / 60).rounded())
            let time = mins >= 60 ? "\(mins / 60) hour\(mins / 60 == 1 ? "" : "s"), \(mins % 60) minute\(mins % 60 == 1 ? "" : "s")" : "\(mins) minute\(mins == 1 ? "" : "s")"
            Text((released.map { $0 + "\n" } ?? "") + "\(shown.count) song\(shown.count == 1 ? "" : "s"), \(time)").font(.subheadline).foregroundStyle(.white.opacity(0.55))
                .frame(maxWidth: .infinity, alignment: .leading).pageEdge().padding(.top, 18)
        } else if !loading {
            Text(emptyText).multilineTextAlignment(.center).foregroundStyle(.white.opacity(0.55)).padding(.top, 24)
        }
    }
    @ToolbarContentBuilder var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if let sel = picked {
                Button(sel.count == songs.count ? "None" : "All") { picked = sel.count == songs.count ? [] : Set(songs.map(\.id)) }
                Button(role: .destructive) { confirming = true } label: { Label("Remove", systemImage: "trash") }.tint(.red).disabled(sel.isEmpty)
                Button { withAnimation { picked = nil } } label: { Label("Done", systemImage: "checkmark") }
            } else {
                if let share { ShareLink(item: share) { Label("Share", systemImage: "square.and.arrow.up") } }
                Menu {
                    if let key = sortKey {
                        Picker(selection: Binding(get: { sort }, set: { v in
                            withAnimation(.easeOut(duration: 0.2)) { sortChoice = v }
                            UserDefaults.standard.set(v.rawValue, forKey: "sort." + key)
                        })) { ForEach(SongSort.allCases, id: \.self) { Text($0.label).tag($0) } } label: { Label("Sort By", systemImage: "arrow.up.arrow.down") }
                        .pickerStyle(.menu)
                    }
                    if removal != nil, !songs.isEmpty { Button { withAnimation { picked = [] } } label: { Label("Select", systemImage: "checkmark.circle") } }
                    if let menu { menu }
                    if !songs.isEmpty {
                        Button { songs.forEach(lib.download) } label: { Label("Download All", systemImage: "arrow.down.circle") }
                        Button { Player.shared.radio = true; Player.shared.play(songs.shuffled()) } label: { Label("Play Similar Songs Too", systemImage: "infinity") }
                    }
                } label: { Label("More", systemImage: "ellipsis") }
            }
        }
    }
    var removalTitle: String { let n = picked?.count ?? 0; return n == 1 ? "1 song selected" : "\(n) songs selected" }
}

/// Two lines about the playlist, the second fading into MORE; a tap shows it all.
struct AMAbout: View {
    let text: String, tone: Color
    @LabState private var all = false
    @LabState private var whole: CGFloat = 0
    @LabState private var two: CGFloat = 0
    var body: some View {
        let long = whole > two + 2 && !all
        Text(text).font(.subheadline).foregroundStyle(tone).lineLimit(all ? nil : 2)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if !all { two = $0 } }
            .background(alignment: .topLeading) { Text(text).font(.subheadline).fixedSize(horizontal: false, vertical: true).hidden().onGeometryChange(for: CGFloat.self) { $0.size.height } action: { whole = $0 } }
            .mask { if long { Rectangle().overlay(alignment: .bottomTrailing) { LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.45)], startPoint: .leading, endPoint: .trailing).frame(width: 96, height: 19).blendMode(.destinationOut) }.compositingGroup() } else { Rectangle() } }
            .overlay(alignment: .bottomTrailing) { if long { Text("MORE").font(.caption.weight(.semibold)).foregroundStyle(.white) } }
            .contentShape(Rectangle())
            .onTapGesture { if long { withAnimation(.easeInOut(duration: 0.25)) { all = true } } }
    }
}

/// A colour a third of the way to black (Color.mix needs iOS 18).
func amDeeper(_ c: Color) -> Color {
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a)
    return Color(red: r * 0.65, green: g * 0.65, blue: b * 0.65)
}

/// The page colour from a cover, a little deeper than the cover itself.
struct AMTint: ViewModifier {
    let thumb: String?
    @Binding var tint: Color
    func body(content: Content) -> some View {
        content.task(id: thumb) {
            if let t = thumb, let c = await Theme.shared.deepColor(t) { withAnimation(.easeInOut(duration: 0.35)) { tint = c } }
        }
    }
}

struct AMListPage: View {
    enum Kind { case liked, downloads, recent }
    let kind: Kind
    @ObservedObject var lib = Library.shared
    var body: some View {
        let songs = kind == .liked ? lib.liked : kind == .downloads ? lib.downloads : lib.recent
        let removal: (label: String, run: @MainActor ([Track]) -> Void)? = switch kind {
            case .liked: ("Remove from Favourite Songs", { lib.unlike($0) })
            case .downloads: ("Remove Downloads", { lib.removeDownloads($0) })
            case .recent: nil
        }
        AMListShell(title: kind == .liked ? "Favourite Songs" : kind == .downloads ? "Downloaded" : "Recently Played",
                    titleMark: kind == .liked ? "star.fill" : nil,
                    subtitle: Account.shared.name.flatMap { $0.split(separator: " ").first.map(String.init) },
                    tint: Color(white: 0.2), songs: songs,
                    sortKey: kind == .recent ? nil : kind == .liked ? "liked" : "downloads", removal: removal) { _ in
            AMSymbolArt(symbol: kind == .liked ? "star.fill" : kind == .downloads ? "arrow.down" : "clock")
        }
    }
}

struct AMPlaylistPage: View {
    let id: String
    @ObservedObject var lib = Library.shared
    @LabState private var adding = false
    @LabState private var renaming = false
    @LabState private var newName = ""
    @LabState private var tint = Color(white: 0.2)
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        if let p = lib.playlists.first(where: { $0.id == id }) {
            AMListShell(title: p.name, subtitle: Account.shared.name.flatMap { $0.split(separator: " ").first.map(String.init) },
                        tint: tint, songs: p.tracks, playlist: p, sortKey: "playlist." + p.id,
                        removal: ("Remove from Playlist", { lib.remove($0, from: p) }),
                        share: p.tracks.isEmpty ? nil : ([p.name] + p.tracks.map { "\($0.title) – \($0.artistLine)" }).joined(separator: "\n"),
                        menu: AnyView(Group {
                            Button { adding = true } label: { Label("Add Songs", systemImage: "plus") }
                            Button { newName = p.name; renaming = true } label: { Label("Rename", systemImage: "pencil") }
                            Button(role: .destructive) { lib.deletePlaylist(p); dismiss() } label: { Label("Delete Playlist", systemImage: "trash") }
                        }),
                        right: AnyView(Button { adding = true } label: {
                            Image(systemName: "plus").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                                .frame(width: 48, height: 48).background(.white.opacity(0.13), in: Circle())
                        }.buttonStyle(Press()).accessibilityLabel("Add Songs"))) { w in
                let arts = Array(p.tracks.map(\.art).prefix(4))
                if arts.count >= 4 {
                    VStack(spacing: 0) {
                        HStack(spacing: 0) { Artwork(url: arts[0], size: w / 2); Artwork(url: arts[1], size: w / 2) }
                        HStack(spacing: 0) { Artwork(url: arts[2], size: w / 2); Artwork(url: arts[3], size: w / 2) }
                    }
                } else if let a = arts.first { Artwork(url: a, size: w) }
                else { AMSymbolArt(symbol: "music.note.list") }
            }
            .modifier(AMTint(thumb: p.tracks.first?.thumb, tint: $tint))
            .sheet(isPresented: $adding) { AddSongsSheet(playlistId: p.id) }
            .alert("Rename Playlist", isPresented: $renaming) {
                TextField("Name", text: $newName)
                Button("Save") { if let i = lib.playlists.firstIndex(where: { $0.id == id }), !newName.isEmpty { lib.playlists[i].name = newName } }
                Button("Cancel", role: .cancel) {}
            }
        }
    }
}

/// "Updated today" / "Updated 3 days ago".
func amUpdated(_ at: Double) -> String? {
    guard at > 0 else { return nil }
    let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: Date(timeIntervalSince1970: at)), to: Calendar.current.startOfDay(for: Date())).day ?? 0
    return days <= 0 ? "Updated today" : days == 1 ? "Updated yesterday" : "Updated \(days) days ago"
}

struct AMMixPage: View {
    let id: String
    @ObservedObject var mixes = Mixes.shared
    @ObservedObject var lib = Library.shared
    @LabState private var saved: String?
    var body: some View {
        let m = mixes.mix(id)
        // A mix changes by itself; + keeps this one as a playlist of your own.
        let kept = m.map { m in saved == m.title || lib.playlists.contains { $0.name == m.title && $0.tracks.map(\.id) == m.songs.map(\.id) } } ?? false
        let name = Account.shared.name.flatMap { $0.split(separator: " ").first.map(String.init) }
        AMListShell(title: m?.title ?? "Mix", subtitle: name.map { "Shir for \($0)" } ?? "Made for You", meta: amUpdated(mixes.updatedAt), about: m?.subtitle,
                    tint: Color(hue: m?.hue ?? 0.97, saturation: 1, brightness: 0.45), songs: m?.songs ?? [],
                    right: AnyView(Button { if let m, !kept { var p = lib.newPlaylist(m.title); p.tracks = m.songs; if let i = lib.playlists.firstIndex(where: { $0.id == p.id }) { lib.playlists[i] = p }; saved = m.title; Haptics.tab(); AMNote.shared.say("Added to Playlists", "checkmark.circle.fill") } } label: {
                        Image(systemName: kept ? "checkmark" : "plus").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white).contentTransition(.symbolEffect(.replace))
                            .frame(width: 48, height: 48).background(.white.opacity(0.13), in: Circle())
                    }.buttonStyle(Press()).accessibilityLabel(kept ? "Added to your playlists" : "Add to your playlists"))) { _ in
            AMMixArt(hue: m?.hue ?? 0.97)
        }
        .task { Backend.shared.prepare(Array((m?.songs ?? []).prefix(6))) }
    }
}

struct AMThemePage: View {
    let title: String; let query: String
    @LabState private var songs: [Track] = []
    @LabState private var loaded = false
    @LabState private var tint = Color(white: 0.2)
    var body: some View {
        AMListShell(title: title, subtitle: "Shir", meta: loaded ? nil : "Finding kosher songs…", tint: tint, songs: songs, loading: !loaded && songs.isEmpty) { w in
            if let a = songs.first?.art { Artwork(url: a, size: w) } else { AMMixArt(hue: Double(abs(title.hashValue % 100)) / 100) }
        }
        .modifier(AMTint(thumb: songs.first?.thumb, tint: $tint))
        .onChange(of: songs.count, initial: true) { _, _ in PlayedList.open = PlayedList(kind: "theme", ref: query, title: title, hue: Double(abs(title.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }) % 100) / 100, songs: songs) }
        .task {
            guard !loaded else { return }
            await loadThemeSongs(title: title, query: query) { more in withAnimation(.easeOut(duration: 0.25)) { songs += more } }
            loaded = true
            Backend.shared.prepare(songs)
        }
    }
}

/// What's behind the "<artist> & Similar Artists" cards: whose faces go on them, and the similar artists' songs.
@MainActor final class Stations: ObservableObject {
    static let shared = Stations()
    struct Face: Codable, Hashable { var id: String; var name: String; var photo: String }
    private struct Kept: Codable { var at: Date; var faces: [Face] }
    /// The artist first, then similar ones, all through the kosher filter. Kept for two weeks.
    @Published private var faces: [String: Kept] = (UserDefaults.standard.data(forKey: "stationFaces")).flatMap { try? JSONDecoder().decode([String: Kept].self, from: $0) } ?? [:]
    private var asking: Set<String> = []
    private var songs: [String: [Track]] = [:]
    private func key(_ a: String) -> String { KosherWhitelist.normalize(a) }

    func faces(_ artist: String) -> [Face] {
        let k = Kosher.shared
        return (faces[key(artist)]?.faces ?? []).enumerated().filter { $0.offset == 0 || k.ok(ArtistItem(id: $0.element.id, name: $0.element.name, thumb: "")) }.map(\.element)
    }
    func findFaces(_ artist: String, photo: String?, seeds: [Track]) async {
        let n = key(artist)
        if let f = faces[n], f.faces.count >= 3, Date().timeIntervalSince(f.at) < 14 * 86400 { return }
        guard asking.insert(n).inserted else { return }
        defer { asking.remove(n) }
        await Backend.shared.waitReady()
        try? await Task.sleep(nanoseconds: 1_500_000_000)       // Home itself first
        var out: [Face] = [], seen: Set<String> = [n]
        func add(_ id: String, _ name: String, _ p: String) { if !p.isEmpty, seen.insert(key(name)).inserted { out.append(Face(id: id, name: name, photo: p)) } }
        var own = photo ?? ""
        if let id = seeds.flatMap(\.artists).first(where: { !$0.id.isEmpty && key($0.name) == n })?.id, let p = try? await withTimeout(25, { try await Backend.shared.artist(id) }) {
            if own.isEmpty { own = p.thumb }
            for a in p.artists where Kosher.shared.ok(a) { add(a.id, a.name, a.thumb); if out.count >= 8 { break } }
        }
        // Always three faces. Not enough there: whoever else is on the station (smaller names too), with their own picture,
        // then other artists from Home.
        if out.count < 2 {
            var tried = 0
            for a in await similar(artist, seeds: seeds).flatMap(\.artists) where !a.id.isEmpty && !seen.contains(key(a.name)) && Kosher.shared.ok(ArtistItem(id: a.id, name: a.name, thumb: "")) {
                guard out.count < 4, tried < 8 else { break }
                tried += 1
                if let p = try? await withTimeout(15, { try await Backend.shared.artist(a.id) }) { add(a.id, a.name, p.thumb) }
            }
        }
        if out.count < 2 {
            for case let .artist(a) in Kosher.shared.home?.speedDial ?? [] { add(a.id, a.title, a.thumbnail ?? ""); if out.count >= 4 { break } }
        }
        if own.isEmpty { own = seeds.first?.art ?? "" }
        guard !out.isEmpty else { return }
        faces[n] = Kept(at: Date(), faces: [Face(id: "", name: artist, photo: own)] + out)
        if let d = try? JSONEncoder().encode(faces) { UserDefaults.standard.set(d, forKey: "stationFaces") }
    }
    /// Kosher songs by similar artists, at most 6 of each; `each`: as they come in.
    func similar(_ artist: String, seeds: [Track], each: (([Track]) -> Void)? = nil) async -> [Track] {
        let n = key(artist)
        if let s = songs[n] { each?(s); return s }
        var out: [Track] = [], have = Set(seeds.map(\.id)), per: [String: Int] = [:]
        for seed in seeds.prefix(3) {
            guard let more = try? await withTimeout(20, { try await Backend.shared.upNext(seed.id) }) else { continue }
            if Task.isCancelled { return out }
            var add: [Track] = []
            for t in more where t.videoType != "video" && !have.contains(t.id) && Kosher.shared.ok(t) {
                let a = t.artists.first?.name ?? ""
                guard per[a, default: 0] < 6, out.count + add.count < 60 else { continue }
                per[a, default: 0] += 1; have.insert(t.id); add.append(t)
            }
            out += add; each?(add)
        }
        if !out.isEmpty { songs[n] = out }
        return out
    }
}

/// "<artist> & Similar Artists": the artist's songs from Home at once, then kosher songs by similar artists as they load.
struct AMStationPage: View {
    let artist: String; let seeds: [Track]
    @LabState private var similar: [Track] = []
    @LabState private var loaded = false
    @LabState private var tint = Color(white: 0.2)
    var body: some View {
        AMListShell(title: "\(artist) & Similar Artists", subtitle: "Featuring \(artist)", tint: tint, songs: seeds + similar, loading: !loaded) { w in
            if let a = seeds.first?.art { Artwork(url: a, size: w) } else { AMSymbolArt(symbol: "music.note") }
        }
        .modifier(AMTint(thumb: seeds.first?.thumb, tint: $tint))
        .onChange(of: similar.count, initial: true) { _, _ in PlayedList.open = PlayedList(kind: "station", ref: artist, title: "\(artist) & Similar Artists", songs: seeds + similar) }
        .task {
            guard !loaded else { return }
            Backend.shared.prepare(seeds)
            similar = []
            _ = await Stations.shared.similar(artist, seeds: seeds) { more in withAnimation(.easeOut(duration: 0.25)) { similar += more } }
            if !Task.isCancelled { loaded = true }
        }
    }
}

struct AMSongsPage: View {
    let title: String; let songs: [Track]
    @LabState private var tint = Color(white: 0.2)
    var body: some View {
        AMListShell(title: title, tint: tint, songs: songs) { w in
            if let a = songs.first?.art { Artwork(url: a, size: w) } else { AMSymbolArt(symbol: "music.note") }
        }
        .modifier(AMTint(thumb: songs.first?.thumb, tint: $tint))
    }
}

// MARK: See all

/// One tile on a shelf or a "see all" page.
enum AMEntry: Identifiable {
    case album(AlbumItem), song(Track, [Track]), artist(ArtistItem), mix(PersonalMix), list(PlayedList)
    var id: String {
        switch self { case let .album(a): "a" + a.id; case let .song(t, _): "s" + t.id; case let .artist(a): "r" + a.id; case let .mix(m): "m" + m.id; case let .list(l): "l" + l.id }
    }
}

/// What a shelf's "see all" page shows, kept by the shelf's title until the page opens.
@MainActor enum AMSeeAll {
    static var store: [String: [AMEntry]] = [:]
    static func open(_ title: String, _ items: [AMEntry]) { store[title] = items; Nav.shared.open(.seeAll(title)) }
}

struct AMSeeAllPage: View {
    let title: String
    var body: some View {
        let items = AMSeeAll.store[title] ?? []
        GeometryReader { g in
            let cols = max(2, Int((g.size.width - 32) / 175))
            let w = (g.size.width - 32 - CGFloat(cols - 1) * 14) / CGFloat(cols)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(title).font(.title2.bold()).foregroundStyle(.white).pageEdge().padding(.top, 8)
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(w), spacing: 14, alignment: .top), count: cols), alignment: .leading, spacing: 22) {
                        ForEach(items) { AMTile(e: $0, width: w) }
                    }.pageEdge()
                }.padding(.bottom, amBottom + 40)
            }
        }
        .background(amInk)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A shelf or grid tile for anything.
struct AMTile: View {
    let e: AMEntry; let width: CGFloat
    var body: some View {
        switch e {
        case let .album(a): AMAlbumCard(a: a, width: width)
        case let .song(t, list): AMSongLink(t: t, list: list, width: width)
        case let .artist(a): AMArtistCard(a: a, width: width)
        case let .list(l): AMListTile(l: l, width: width)
        case let .mix(m):
            AMCardLink(route: .mix(m.id)) { me in
                VStack(alignment: .leading, spacing: 2) {
                    AMMixArt(hue: m.hue, title: m.title).frame(width: width, height: width)
                        .clipShape(RoundedRectangle(cornerRadius: amRadius, style: .continuous)).modifier(AMCardEdge(id: me)).padding(.bottom, 6)
                    Text(m.title).font(.subheadline.weight(.medium)).foregroundStyle(.white).lineLimit(1)
                    Text(m.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }.frame(width: width, alignment: .leading)
            }.buttonStyle(Press())
        }
    }
}

// MARK: Home's Top Picks

/// Shir's own mark and name in a Top Picks card's corner.
struct ShirMark: View {
    private static let mark = Data(base64Encoded: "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").flatMap { UIImage(data: $0) }?.withRenderingMode(.alwaysTemplate)
    var small = false
    @ObservedObject var prefs = Prefs.shared
    var body: some View {
        if prefs.cornerLogo, Theme.shared.style != .spotify {
            HStack(spacing: small ? 2 : 3) {
                if let m = Self.mark { Image(uiImage: m).resizable().scaledToFit().frame(height: small ? 10.5 : 14) }
                Text("shir").font(.system(size: small ? 11.5 : 15, weight: .heavy)).fontWidth(.expanded)
            }
            .foregroundStyle(.white).fixedSize().padding(.top, small ? 8 : 11).padding(.trailing, small ? 9 : 13).accessibilityHidden(true)
        }
    }
}

/// A tall Top Picks card for a mix: the moving artwork with the mix's name, and who's in it underneath.
struct AMMixPickCard: View {
    let m: PersonalMix; let width: CGFloat
    var body: some View {
        var seen = Set<String>()
        let names = Array(m.songs.flatMap { $0.artists.map(\.name) }.filter { seen.insert($0).inserted }.prefix(5))
        AMCardLink(route: .mix(m.id)) { me in
            ZStack(alignment: .bottomLeading) {
                AMMixArt(hue: m.hue, title: m.title)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Made for You").font(.caption)
                    Text(m.title).font(.footnote.bold())
                    Text(names.joined(separator: ", ") + (names.count >= 5 ? ", and more" : "")).font(.caption).lineLimit(2)
                }
                .foregroundStyle(.white.opacity(0.92)).padding(14)
            }
            .frame(width: width, height: width * 1.33)
            .overlay(alignment: .topTrailing) { ShirMark() }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous)).modifier(AMCardEdge(id: me, radius: 14))
        }
        .contextMenu {
            Button { Player.shared.play(m.songs) } label: { Label("Play", systemImage: "play.fill") }
            Button { Player.shared.shuffle = true; Player.shared.play(m.songs.shuffled()) } label: { Label("Shuffle", systemImage: "shuffle") }
        }
    }
}

/// A tall "Featuring <artist>" card: a tap plays the station, as in the Music app; hold it to see its songs.
/// The big circle is the artist, the other two are similar artists. All drift slowly.
struct AMStationCard: View {
    let artist: String; let photo: String?; let songs: [Track]; let width: CGFloat
    @LabState private var tint = Color(white: 0.25)
    @ObservedObject var stations = Stations.shared
    /// Until the similar artists are known: the artist's own covers.
    var arts: [String] {
        var seen = Set<String>()
        return songs.map(\.art).filter { seen.insert(String($0.prefix { $0 != "=" })).inserted }
    }
    var body: some View {
        let faces = stations.faces(artist)
        let pics = faces.count > 1 ? faces.prefix(3).map(\.photo) : Array(([photo ?? ""].filter { !$0.isEmpty } + arts).prefix(3))
        Button { Haptics.tab(); play() } label: {
            ZStack(alignment: .bottomLeading) {
                tint
                // Three faces that stay: the artist and two similar ones (until they're found, the artist's photo and covers).
                TimelineView(.animation(minimumInterval: 1.0 / 20)) { tl in
                    let t = tl.date.timeIntervalSinceReferenceDate
                    ZStack {
                        if pics.count > 0 {
                            Artwork(url: pics[0], size: width * 0.5, round: true)
                                .offset(x: -width * 0.12 + CGFloat(sin(t / 3)) * 4, y: -width * 0.22 + CGFloat(cos(t / 3.5)) * 4)
                        }
                        if pics.count > 1 {
                            Artwork(url: pics[1], size: width * 0.32, round: true)
                                .offset(x: width * 0.24 + CGFloat(cos(t / 2.7)) * 5, y: width * 0.08 + CGFloat(sin(t / 3.1)) * 5)
                        }
                        if pics.count > 2 {
                            Artwork(url: pics[2], size: width * 0.25, round: true)
                                .offset(x: -width * 0.06 + CGFloat(sin(t / 2.3)) * 5, y: width * 0.3 + CGFloat(cos(t / 2.9)) * 4)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .offset(y: -width * 0.1)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("Featuring \(artist)").font(.caption).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                    Text("\(artist) & Similar Artists").font(.footnote.bold()).foregroundStyle(.white).lineLimit(2)
                }.padding(14)
            }
            .frame(width: width, height: width * 1.33)
            .overlay(alignment: .topTrailing) { ShirMark() }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(Press())
        .contextMenu {
            Button { Nav.shared.open(.station(artist, songs)) } label: { Label("Open Playlist", systemImage: "music.note.list") }
            Button { play() } label: { Label("Play", systemImage: "play.fill") }
        }
        .modifier(AMTint(thumb: songs.first?.thumb, tint: $tint))
        .task(id: artist) { await stations.findFaces(artist, photo: photo, seeds: songs) }
        .accessibilityHint("Plays the station")
    }
    private func play() { let (a, s) = (artist, songs); Player.shared.playStation(s, artist: a) { await Stations.shared.similar(a, seeds: s) } }
}

/// A four-pointed star drawn as a line, like the Music app's mood cards.
struct AMStarLine: Shape {
    func path(in r: CGRect) -> Path {
        let c = CGPoint(x: r.midX, y: r.midY), R = min(r.width, r.height) / 2, k = R * 0.18
        var p = Path()
        let tips = [CGPoint(x: c.x, y: c.y - R), CGPoint(x: c.x + R, y: c.y), CGPoint(x: c.x, y: c.y + R), CGPoint(x: c.x - R, y: c.y)]
        p.move(to: tips[0])
        for i in 0..<4 { p.addQuadCurve(to: tips[(i + 1) % 4], control: CGPoint(x: c.x + (i == 0 || i == 1 ? k : -k), y: c.y + (i == 1 || i == 2 ? k : -k))) }
        p.closeSubpath()
        return p
    }
}

/// "Mood for You": a bright card with a slowly turning star, opening one of Shir's kosher categories.
struct AMMoodCard: View {
    let title: String; let query: String; let width: CGFloat
    var hue: Double { Double(abs(title.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }) % 360) / 360 }
    var body: some View {
        AMCardLink(route: .theme(title, query)) { me in
            ZStack(alignment: .bottomLeading) {
                Color(hue: hue, saturation: 0.85, brightness: 0.95)
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { tl in
                    let t = tl.date.timeIntervalSinceReferenceDate
                    AMStarLine().stroke(.white.opacity(0.85), lineWidth: 2.5)
                        .frame(width: width * 0.72, height: width * 0.72)
                        .rotationEffect(.degrees(t * 6))
                        .scaleEffect(1 + 0.04 * sin(t / 2))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity).offset(y: -width * 0.12)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Mood for You").font(.caption)
                    Text(title).font(.footnote.bold())
                    Text("Kosher songs picked for \(title.lowercased()).").font(.caption).lineLimit(2)
                }.foregroundStyle(.white).padding(14)
            }
            .frame(width: width, height: width * 1.33)
            .overlay(alignment: .topTrailing) { ShirMark() }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous)).modifier(AMCardEdge(id: me, radius: 14))
        }
    }
}

// MARK: Search's category tiles

struct AMBrowseTiles: View {
    @ObservedObject var k = Kosher.shared
    let colors: [Color] = [Color(red: 0.74, green: 0.2, blue: 0.27), Color(red: 0.78, green: 0.75, blue: 0.24), Color(red: 0.24, green: 0.6, blue: 0.29),
                           Color(red: 0.85, green: 0.68, blue: 0.24), Color(red: 0.88, green: 0.36, blue: 0.48), Color(red: 0.4, green: 0.53, blue: 0.9),
                           Color(red: 0.32, green: 0.72, blue: 0.48), Color(red: 0.56, green: 0.45, blue: 0.86)]
    func art(_ i: Int) -> String? {
        guard let h = k.home else { return nil }
        let pics = h.speedDial.compactMap { if case let .artist(a) = $0 { return a.thumbnail } else { return nil } }.filter { !$0.isEmpty }
            + h.latestReleases.map { Kosher.album($0).thumb }
        return pics.isEmpty ? nil : pics[(i * 2) % pics.count]
    }
    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
            ForEach(Array(KosherHomeFeed.themes.enumerated()), id: \.offset) { i, t in
                let c = colors[i % colors.count]
                NavigationLink(value: Route.theme(t.title, t.query)) {
                    c.aspectRatio(16 / 9, contentMode: .fit)
                        .overlay(alignment: .top) {
                            if let a = art(i) { Artwork(url: a, size: 120).grayscale(1).colorMultiply(c).offset(y: 8) }
                        }
                        .overlay(alignment: .bottomLeading) {
                            Text(t.title).font(.title3.bold()).foregroundStyle(.white).lineLimit(2).multilineTextAlignment(.leading).padding(12)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }.buttonStyle(Press())
            }
        }.pageEdge()
    }
}

/// A song tile on Home or a "see all" page: opens the song's single or album page (holding it down offers Play).
struct AMSongLink: View {
    let t: Track; let list: [Track]; let width: CGFloat
    @ObservedObject var now = NowID.shared
    var body: some View {
        NavigationLink(value: Route.songAlbum(t)) {
            VStack(alignment: .leading, spacing: 2) {
                AMCover(url: t.art, size: width).padding(.bottom, 6)
                Text(t.title).font(.subheadline.weight(.medium)).foregroundStyle(now.playing(t.id) ? amAccent : Color.white).lineLimit(1)
                Text(t.artistLine).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }.frame(width: width, alignment: .leading)
        }
        .buttonStyle(Press())
        .contextMenu {
            Button { Player.shared.play(list, at: list.firstIndex { $0.id == t.id } ?? 0) } label: { Label("Play", systemImage: "play.fill") }
            TrackMenu(t: t)
        }
    }
}

// MARK: Credits

struct CreditSection: Codable, Identifiable { var title: String; var names: [String]; var id: String { title } }

/// "View Credits": who performed, wrote and produced the song, as its label gave them to YouTube Music.
struct AMCreditsSheet: View {
    let t: Track
    @LabState private var sections: [CreditSection]?
    var body: some View {
        NavigationStack {
            List {
                HStack(spacing: 12) {
                    Artwork(url: t.art, size: 56).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.title).font(.headline).lineLimit(2)
                        Text(t.artistLine).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                }.listRowBackground(Color.clear)
                if let sections {
                    if sections.isEmpty {
                        Text("The label hasn't shared credits for this song.").foregroundStyle(.secondary)
                    }
                    ForEach(sections) { s in
                        Section(s.title) { ForEach(s.names, id: \.self) { Text($0) } }
                    }
                } else {
                    HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
                }
            }
            .navigationTitle("Credits").navigationBarTitleDisplayMode(.inline)
        }
        .preferredColorScheme(.dark)
        .task {
            let got = (try? await Backend.shared.call("credits", [t.id], as: [CreditSection].self)) ?? []
            withAnimation { sections = got }
        }
    }
}

/// Artwork reaches on under the system's side bars (the Duo's strip of buttons), as Apple asks for hero images.
struct AMExtend: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) { content.backgroundExtensionEffect() } else { content }
    }
}
