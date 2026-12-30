import SwiftUI

/// One of the buttons in the row above the songs.
struct SpChip: Identifiable {
    var title: String; var icon: String; var on = false; var off = false; var metal = false
    var run: @MainActor () -> Void
    var id: String { title }
}
private struct SpChipView: View {
    let c: SpChip; let tint: Color
    var body: some View {
        Button { c.run(); Haptics.tab() } label: {
            HStack(spacing: 7) { Image(systemName: c.icon).font(.system(size: 14, weight: .medium)); Text(c.title).font(.system(size: 14, weight: .bold)) }
                .foregroundStyle(c.off ? Color.white.opacity(0.3) : .white)
                .padding(.horizontal, 13).frame(height: 32)
                .background(c.on && !c.metal ? AnyShapeStyle(tint) : AnyShapeStyle(Color(white: c.off ? 0.12 : 0.17)), in: Capsule())
                .overlay { if c.on && c.metal { Capsule().strokeBorder(AngularGradient(colors: [.white, Color(white: 0.45), .white, Color(white: 0.35), Color(white: 0.9), Color(white: 0.45), .white], center: .center), lineWidth: 2).shadow(color: .white.opacity(0.35), radius: 3) } }
        }.buttonStyle(Press()).disabled(c.off).accessibilityAddTraits(c.on ? .isSelected : [])
    }
}

/// The big play button: green, or a turning metal disc with a green rim when the playlist is mixed.
struct SpPlayButton: View {
    var disc = false; let playing: Bool; var size: CGFloat = 54; let run: () -> Void
    @LabState private var turn = 0.0
    var body: some View {
        Button(action: run) {
            ZStack {
                if disc {
                    ZStack {
                        Circle().fill(AngularGradient(colors: [Color(white: 0.75), Color(white: 0.28), Color(white: 0.6), Color(white: 0.25), Color(white: 0.8), Color(white: 0.3), Color(white: 0.55), Color(white: 0.22), Color(white: 0.75)], center: .center)).rotationEffect(.degrees(turn))
                        Circle().strokeBorder(Color(white: 0.12), lineWidth: 1.5).padding(size * 0.075)
                        ForEach(0..<4, id: \.self) { i in Circle().stroke(.black.opacity(0.10), lineWidth: 0.6).padding(size * (0.14 + 0.07 * Double(i))) }
                        Circle().strokeBorder(spGreen, lineWidth: size * 0.065).shadow(color: spGreen.opacity(0.7), radius: 5)
                    }.transition(.asymmetric(insertion: .scale(scale: 0.6).combined(with: .opacity), removal: .opacity))
                } else { Circle().fill(spGreen).transition(.asymmetric(insertion: .scale(scale: 0.6).combined(with: .opacity), removal: .opacity)) }
                Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: size * 0.4)).foregroundStyle(disc ? .white : .black).contentTransition(.symbolEffect(.replace))
            }.frame(width: size, height: size)
        }.buttonStyle(Press())
        .animation(.spring(response: 0.5, dampingFraction: 0.68), value: disc)
        .onAppear { spin() }.onChange(of: playing) { _, _ in spin() }.onChange(of: disc) { _, _ in spin() }
    }
    private func spin() {
        if disc, playing { withAnimation(.linear(duration: 5).repeatForever(autoreverses: false)) { turn += 360 } } else { withAnimation(.easeOut(duration: 0.5)) { turn = turn.truncatingRemainder(dividingBy: 360) } }
    }
}

@MainActor final class SpScroll: ObservableObject { @Published var up: CGFloat = 0; @Published var past = false; @Published var bare = false; var top: CGFloat = 0 }

/// Album, playlist, Liked Songs and the like, as Spotify lays them out: the cover shrinks and fades into its own colour as
/// you scroll, the title and play button stay at the top, the row of buttons sticks under them, and pulling down shows
/// "Find on this page".
struct SpPage: View {
    let title: String; let meta: AnyView; let songs: [Track]
    var colour: String? = nil               // the picture the page takes its colour from
    var base = Color(red: 0.28, green: 0.28, blue: 0.3)
    let cover: AnyView
    var icons: AnyView = AnyView(EmptyView())  // download, share, …
    var chips: [SpChip] = []
    var playlist: Playlist? = nil
    var pictures = true                     // a cover on every row (not on an album)
    var sortKey: String? = nil
    var removal: (label: String, run: @MainActor ([Track]) -> Void)? = nil
    var from: PlayedList? = nil
    var note: AnyView? = nil                // loading, or nothing here
    @ObservedObject var now = NowID.shared
    @ObservedObject var lib = Library.shared
    @ObservedObject var beats = BeatStore.shared
    @ObservedObject var player = Player.shared
    @StateObject private var scroll = SpScroll()
    @Environment(\.horizontalSizeClass) private var hsc
    @LabState private var tint: Color?
    @LabState private var finding = false
    @LabState private var q = ""
    @LabState private var sortChoice: SongSort?
    @LabState private var sorting = false
    @LabState private var picked: Set<String>?
    @LabState private var confirming = false
    @LabState private var adding = false
    @LabState private var join: Int?
    @FocusState private var typing: Bool

    private var mixOn: Bool { playlist?.mix == true }
    private var side: CGFloat { hsc == .regular ? 200 : 220 }
    private var sort: SongSort { mixOn ? .added : sortChoice ?? sortKey.flatMap { UserDefaults.standard.string(forKey: "sort." + $0) }.flatMap(SongSort.init) ?? .added }
    private var ordered: [Track] { sort.apply(songs) }
    private var shown: [Track] {
        let l = ordered, w = SpotifyData.plain(q)
        return w.isEmpty ? l : l.filter { SpotifyData.plain($0.title + $0.artistLine + ($0.album?.name ?? "")).contains(w) }
    }
    private var tone: Color { tint ?? base }
    private var mine: Bool { guard let c = player.current else { return false }; if let from { return player.source?.id == from.id }; return player.queue.count == songs.count && songs.contains { $0.id == c.id } }
    private func play() {
        if mine { player.toggle(); return }
        player.shuffle = false; player.play(ordered, from: from)
    }
    private func start(_ t: Track) { let l = ordered; player.play(l, at: l.firstIndex { $0.id == t.id } ?? 0, from: from) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                if finding { find.padding(.bottom, 12).transition(.move(edge: .top).combined(with: .opacity)) }
                head
                Section { rows } header: { bar }
            }
            .frame(maxWidth: 760).frame(maxWidth: .infinity).padding(.bottom, 130)
        }
        // Without a bar along the top (the bars at the side), the page itself keeps room for the name that sticks there.
        .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: scroll.bare ? 50 : 0) }
        .background { Color.clear.onGeometryChange(for: [CGFloat].self) { [$0.frame(in: .global).minY, $0.safeAreaInsets.top] } action: { v in scroll.top = v[0]; let b = v[1] < 44; if scroll.bare != b { scroll.bare = b } } }
        .scrollDismissesKeyboard(.immediately)
        .background { glow }
        .background(spBase)
        .navigationBarTitleDisplayMode(.inline).toolbarBackground(.hidden, for: .navigationBar)
        .safeAreaInset(edge: .bottom) { if picked != nil { selection.transition(.move(edge: .bottom)) } }
        .task(id: colour) { if let colour, let c = await Theme.shared.deepColor(colour) { withAnimation(.easeInOut(duration: 0.4)) { tint = c } } }
        .task(id: mixOn) { if mixOn { beats.want(songs) } }
        .onChange(of: songs.count) { _, _ in if mixOn { beats.want(songs) }; if songs.isEmpty { picked = nil } }
        .sheet(isPresented: $sorting) { sortSheet }
        .sheet(isPresented: Binding(get: { join != nil }, set: { if !$0 { join = nil } })) { if let join, let playlist, songs.indices.contains(join + 1) { MixEditPage(list: playlist.id, a: songs[join], b: songs[join + 1]) } }
        .confirmationDialog("\(picked?.count ?? 0) selected", isPresented: $confirming, titleVisibility: .visible) {
            if let removal { Button(removal.label, role: .destructive) { removal.run(songs.filter { picked?.contains($0.id) == true }); withAnimation { picked = nil } } }
        }
        .confirmationDialog("Add to a playlist", isPresented: $adding, titleVisibility: .visible) {
            ForEach(lib.playlists.filter { $0.id != playlist?.id }.prefix(12)) { p in Button(p.name) { PlaylistActions.add(chosen, to: p.id); done() } }
            Button("New playlist") { let p = lib.newPlaylist("My Playlist #\(lib.playlists.count + 1)"); PlaylistActions.add(chosen, to: p.id); done() }
        }
    }
    private var chosen: [Track] { ordered.filter { picked?.contains($0.id) == true } }
    private func done() { Haptics.tab(); withAnimation { picked = nil } }

    // MARK: Top
    /// The cover's own light behind it; as the cover goes, it moves up into the top of the page.
    private var glow: some View {
        GeometryReader { g in
            let x = min(1, max(0, scroll.up / 300))
            ZStack(alignment: .top) {
                RadialGradient(colors: [tone.opacity(0.95), tone.opacity(0.45), .clear], center: UnitPoint(x: 0.5, y: 0.16), startRadius: 0, endRadius: max(320, g.size.width * 0.5)).opacity(1 - x)
                LinearGradient(colors: [tone.opacity(0.9), tone.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom).frame(height: 230).opacity(0.35 + 0.65 * x)
            }
        }.ignoresSafeArea()
    }
    private var head: some View {
        VStack(alignment: .leading, spacing: 8) {
            let x = max(0, scroll.up)
            cover.frame(width: side, height: side).clipShape(RoundedRectangle(cornerRadius: 4)).shadow(color: .black.opacity(0.5), radius: 22, y: 10)
                .scaleEffect(max(0.72, 1 - x / 900) + max(0, -scroll.up) / 900, anchor: .bottom).opacity(1 - min(1, max(0, x - 20) / Double(side * 0.95)))
                .frame(maxWidth: .infinity).padding(.top, scroll.bare && !finding ? -34 : 16).padding(.bottom, 10)      // below "Find on this page", never over it
            Text(title).font(.system(size: 26, weight: .bold)).foregroundStyle(.white).opacity(1 - min(1, max(0, x - side) / 60))
            meta.opacity(1 - min(1, max(0, x - side - 40) / 60))
            HStack(spacing: 22) {
                icons
                Spacer(minLength: 0)
                Button { player.shuffle = true; player.play(songs.shuffled(), from: from) } label: {
                    Image(systemName: "shuffle").font(.system(size: 22)).foregroundStyle(player.shuffle && mine ? spGreen : spGray)
                        .overlay(alignment: .bottom) { if player.shuffle && mine { Circle().fill(spGreen).frame(width: 4, height: 4).offset(y: 8) } }
                }.buttonStyle(Press()).accessibilityLabel("Shuffle")
                SpPlayButton(disc: mixOn, playing: mine && player.isPlaying, run: play)
            }.disabled(songs.isEmpty).padding(.top, 2)
        }
        .pageEdge()
        .onGeometryChange(for: CGFloat.self) { ($0.frame(in: .global).minY).rounded() } action: { y in
            let up = scroll.top + (scroll.bare ? 50 : 0) - y
            if abs(scroll.up - up) > 0.5, up < 460 || scroll.up < 460 { scroll.up = min(460, up) }
            if up < -70, !finding, !songs.isEmpty { withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { finding = true }; Haptics.tab() }
        }
        .onGeometryChange(for: CGFloat.self) { ($0.frame(in: .global).maxY).rounded() } action: { y in let p = y < scroll.top + 58; if scroll.past != p { withAnimation(.easeOut(duration: 0.18)) { scroll.past = p } } }
    }
    private var find: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                TextField("Find on this page", text: $q, prompt: Text("Find on this page").foregroundStyle(.white.opacity(0.85))).focused($typing).autocorrectionDisabled()
            }.font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 10).frame(height: 36).background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
            Button("Cancel") { q = ""; typing = false; withAnimation { finding = false } }.font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
        }.pageEdge().padding(.top, scroll.bare ? 0 : 10)
    }
    /// Sticks to the top: name and play button (once the big ones are gone), then the buttons.
    private var bar: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.system(size: 16, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                Spacer()
                SpPlayButton(disc: mixOn, playing: mine && player.isPlaying, size: 44, run: play).disabled(songs.isEmpty)
            }.pageEdge().frame(height: 50).opacity(scroll.past ? 1 : 0).allowsHitTesting(scroll.past)
            if !allChips.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 8) { ForEach(allChips) { SpChipView(c: $0, tint: tone) } }.pageEdge().padding(.vertical, 7) }
            }
        }
        .background { if scroll.past { barBack } }
        .padding(.top, -50)
        .padding(.top, 0)
    }
    /// Reaches past every edge, so nothing shows beside or above it.
    private var barBack: some View {
        ZStack {
            spBase
            LinearGradient(colors: [tone.opacity(0.9), tone.opacity(0.3)], startPoint: .top, endPoint: .bottom)
        }
        .mask { LinearGradient(stops: [.init(color: .black, location: 0.86), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
        .padding(.top, -160).padding(.horizontal, -400).allowsHitTesting(false)
    }
    private var allChips: [SpChip] {
        var c = chips
        if sortKey != nil { c.append(SpChip(title: "Sort", icon: "arrow.up.and.line.horizontal.and.arrow.down", on: sort != .added, off: mixOn || songs.count < 2) { sorting = true }) }
        if !songs.isEmpty { c.append(SpChip(title: "Select", icon: "checklist", on: picked != nil) { withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { picked = picked == nil ? [] : nil } }) }
        return c
    }

    // MARK: Songs
    @ViewBuilder private var rows: some View {
        let l = shown
        ForEach(Array(l.enumerated()), id: \.element.id) { i, t in
            row(t)
            if mixOn, q.isEmpty, picked == nil, i + 1 < l.count { change(i, t, l[i + 1]) }
        }
        if let note { note.pageEdge().padding(.top, 14) }
        else if songs.isEmpty { Text("Nothing here yet.").foregroundStyle(spGray).pageEdge().padding(.top, 20) }
        else if l.isEmpty { Text("Nothing on this page matches “\(q)”.").foregroundStyle(spGray).pageEdge().padding(.top, 20) }
    }
    private func row(_ t: Track) -> some View {
        HStack(spacing: 12) {
            if let picked { Image(systemName: picked.contains(t.id) ? "checkmark.circle.fill" : "circle").font(.system(size: 21)).foregroundStyle(picked.contains(t.id) ? spGreen : spGray) }
            if pictures { Artwork(url: t.art, size: 50).clipShape(RoundedRectangle(cornerRadius: 4)) }
            VStack(alignment: .leading, spacing: 3) {
                Text(t.title).font(.system(size: 16)).foregroundStyle(now.playing(t.id) ? spGreen : .white).lineLimit(1)
                HStack(spacing: 4) {
                    if lib.isDownloaded(t) { Image(systemName: "arrow.down.circle.fill").font(.system(size: 12)).foregroundStyle(spGreen) }
                    if player.wantVideos, now.playing(t.id), player.videoOn { Image(systemName: "play.rectangle").font(.system(size: 11)).foregroundStyle(spGray); Text("Video •").font(.system(size: 13)).foregroundStyle(spGray) }
                    Text(t.artistLine).font(.system(size: 13)).foregroundStyle(spGray).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if mixOn { MixLabel(b: beats.info[t.id], seconds: t.duration) }
            else if lib.isLiked(t) { Image(systemName: "checkmark.circle.fill").font(.system(size: 15)).foregroundStyle(spGreen) }
            if picked == nil {
                if let p = playlist { Menu { TrackMenu(t: t); Button(role: .destructive) { lib.remove(t, from: p) } label: { Label("Remove from this playlist", systemImage: "minus.circle") } } label: { dots } } else { MoreButton(t: t) }
            }
        }
        .pageEdge().padding(.vertical, 7).contentShape(Rectangle())
        .onTapGesture {
            if picked != nil { if picked!.contains(t.id) { picked!.remove(t.id) } else { picked!.insert(t.id) }; Haptics.tab() } else { start(t) }
        }
    }
    private var dots: some View { Image(systemName: "ellipsis").foregroundStyle(spGray).frame(width: 36, height: 36).contentShape(Rectangle()) }
    /// "Auto ›" between two songs: how one goes into the next.
    private func change(_ i: Int, _ a: Track, _ b: Track) -> some View {
        let j = playlist?.join(a.id, b.id), icon = j.map { $0.preset?.icon ?? "slider.horizontal.3" } ?? "sparkles"
        return Button { join = i } label: {
            HStack(spacing: 9) {
                Image(systemName: icon).font(.system(size: 11, weight: .bold)).foregroundStyle(.black).frame(width: 19, height: 19).background(j == nil ? spGreen : .white, in: RoundedRectangle(cornerRadius: 3))
                Text(j.map { $0.preset?.label ?? "Custom" } ?? "Auto").font(.system(size: 14)).foregroundStyle(.white); Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
            }.padding(.horizontal, 10).frame(height: 34).background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 7))
        }.buttonStyle(Press())
        .padding(.vertical, 5).padding(.leading, 7)
        .background(alignment: .leading) { Rectangle().fill(.white.opacity(0.14)).frame(width: 2).padding(.leading, 24) }
        .pageEdge()
    }
    private var selection: some View {
        let n = picked?.count ?? 0
        return HStack(spacing: 0) {
            pick(n == songs.count ? "None" : "All", "checklist") { picked = n == songs.count ? [] : Set(songs.map(\.id)) }
            pick("Queue", "text.append") { chosen.forEach(player.addToQueue); done() }
            pick("Like", "plus.circle") { chosen.filter { !lib.isLiked($0) }.forEach(lib.toggleLike); done() }
            pick("Download", "arrow.down.circle") { chosen.forEach(lib.download); done() }
            pick("Playlist", "music.note.list") { adding = true }
            if removal != nil { pick("Remove", "minus.circle") { confirming = true } }
        }.padding(.vertical, 10).background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 16)).pageEdge().padding(.bottom, 6).frame(maxWidth: 560)
    }
    private func pick(_ t: String, _ i: String, _ f: @escaping () -> Void) -> some View {
        let off = (picked?.isEmpty ?? true) && i != "checklist"
        return Button(action: f) { VStack(spacing: 4) { Image(systemName: i).font(.system(size: 19)); Text(t).font(.system(size: 11, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7) }.foregroundStyle(off ? spGray.opacity(0.5) : .white).frame(maxWidth: .infinity) }.buttonStyle(Press()).disabled(off)
    }
    private var sortSheet: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Sort by").font(.system(size: 14, weight: .bold)).foregroundStyle(spGray).padding(.top, 30)
            ForEach(SongSort.allCases, id: \.self) { s in
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { sortChoice = s }; if let sortKey { UserDefaults.standard.set(s.rawValue, forKey: "sort." + sortKey) }; sorting = false
                } label: {
                    HStack { Text(s == .added && playlist != nil ? "Custom order" : s.label).font(.system(size: 17)); Spacer(); if sort == s { Image(systemName: "checkmark") } }.foregroundStyle(sort == s ? spGreen : .white).contentShape(Rectangle())
                }.buttonStyle(Press())
            }
            Spacer(minLength: 0)
        }.padding(.horizontal, 24).frame(maxWidth: .infinity, alignment: .leading).background(Color(white: 0.14).ignoresSafeArea())
        .presentationDetents([.height(330)]).presentationDragIndicator(.visible).presentationCornerRadius(38).preferredColorScheme(.dark)
    }
}

/// The small grey buttons beside play.
struct SpIcon: View {
    let icon: String; var on = false; let label: String; let run: () -> Void
    var body: some View { Button { run(); Haptics.tab() } label: { Image(systemName: icon).font(.system(size: 24)).foregroundStyle(on ? spGreen : spGray) }.buttonStyle(Press()).accessibilityLabel(label) }
}

/// YouTube opens these as one playlist (50 songs at most), so a friend without Shir can hear them too.
func spShareLink(_ l: [Track]) -> URL { URL(string: "https://www.youtube.com/watch_videos?video_ids=" + l.prefix(50).map(\.id).joined(separator: ","))! }

struct SpotifyPlaylistPage: View {
    let id: String
    @ObservedObject var lib = Library.shared
    @ObservedObject var acct = Account.shared
    @ObservedObject var player = Player.shared
    enum Sheet: String, Identifiable { case add, edit, actions, details, history, missing; var id: String { rawValue } }
    @LabState private var sheet: Sheet?
    @LabState private var deleting = false
    @Environment(\.dismiss) private var dismiss
    private func delete(_ p: Playlist) { dismiss(); Task { try? await Task.sleep(nanoseconds: 350_000_000); lib.deletePlaylist(p) } }
    private func meta(_ p: Playlist) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if let a = p.about, !a.isEmpty { Text(a).font(.system(size: 13)).foregroundStyle(spGray) }
            HStack(spacing: 7) { AccountAvatar(size: 24); Text((p.mix == true ? "Mixed by " : "") + (acct.name ?? "you")).font(.system(size: 14, weight: .bold)).foregroundStyle(.white) }
            HStack(spacing: 6) { Image(systemName: "lock.fill").font(.system(size: 11)); Text("\(p.tracks.count) songs • \(spLength(p.tracks))") }.font(.system(size: 13)).foregroundStyle(spGray)
        }
    }
    private func icons(_ p: Playlist) -> some View {
        let all = !p.tracks.isEmpty && p.tracks.allSatisfy(lib.isDownloaded)
        return HStack(spacing: 22) {
            SpIcon(icon: all ? "arrow.down.circle.fill" : "arrow.down.circle", on: all, label: all ? "Remove downloads" : "Download") { if all { lib.removeDownloads(p.tracks) } else { p.tracks.forEach(lib.download) } }
            ShareLink(item: spShareLink(p.tracks), subject: Text(p.name)) { Image(systemName: "square.and.arrow.up").font(.system(size: 21)).foregroundStyle(spGray) }.disabled(p.tracks.isEmpty)
            Menu {
                Button { p.tracks.forEach(player.addToQueue) } label: { Label("Add to queue", systemImage: "text.append") }
                Button { p.tracks.reversed().forEach(player.playNext) } label: { Label("Play next", systemImage: "text.insert") }
                Button { let c = lib.newPlaylist(p.name + " (copy)"); PlaylistActions.add(p.tracks, to: c.id) } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
                if Jam.shared.ready { Button { Task { if Jam.shared.code == nil { if player.source?.ref != p.id, !p.tracks.isEmpty { player.play(p.tracks, from: PlayedList(kind: "playlist", ref: p.id, title: p.name, songs: Array(p.tracks.prefix(30)))) }; await Jam.shared.start() }; Jam.shared.open = true } } label: { Label("Start a Jam", systemImage: "dot.radiowaves.left.and.right") } }
                if !SpotifyImport.shared.missing(from: p.id).isEmpty { Button { sheet = .missing } label: { Label("What's missing from Spotify", systemImage: "questionmark.circle") } }
                Button(role: .destructive) { deleting = true } label: { Label("Delete playlist", systemImage: "trash") }
            } label: { Image(systemName: "ellipsis").font(.system(size: 21)).foregroundStyle(spGray).frame(width: 30, height: 30) }
        }
    }
    private func chips(_ p: Playlist) -> [SpChip] {
        let few = p.tracks.count < 2, mix = p.mix == true
        return [
            SpChip(title: "Add", icon: "plus") { sheet = .add },
            SpChip(title: "Mix", icon: "slider.vertical.3", on: mix, off: few, metal: true) { withAnimation { PlaylistActions.change(id) { $0.mix = mix ? nil : true } }; if !mix { player.wantVideos = false } },
            SpChip(title: "Video", icon: "play.rectangle", on: player.wantVideos && !mix, off: mix || few || !Prefs.shared.musicVideos) { player.wantVideos.toggle(); if player.wantVideos { if player.source?.ref == id { player.switchToVideo() } } else if player.videoOn { player.switchToSong() } },
            SpChip(title: "Edit", icon: "line.3.horizontal", off: p.tracks.isEmpty) { sheet = .edit },
            SpChip(title: "Actions", icon: "wand.and.stars", off: few) { sheet = .actions },
            SpChip(title: "Name & details", icon: "pencil") { sheet = .details },
            SpChip(title: "History", icon: "clock.arrow.circlepath") { sheet = .history },
        ]
    }
    var body: some View {
        if let p = lib.playlists.first(where: { $0.id == id }) {
            SpPage(title: p.name, meta: AnyView(meta(p)), songs: p.tracks.filter(Kosher.shared.ok), colour: p.tracks.first?.art, cover: AnyView(PlaylistCover(p: p, size: 220)), icons: AnyView(icons(p)), chips: chips(p), playlist: p,
                   sortKey: "playlist." + p.id, removal: ("Remove from this playlist", { lib.remove($0, from: p) }),
                   from: PlayedList(kind: "playlist", ref: p.id, title: p.name, songs: Array(p.tracks.prefix(30))),
                   note: p.tracks.isEmpty ? AnyView(Button { sheet = .add } label: { SpChipLabel(text: "Add songs", on: true) }.buttonStyle(Press())) : nil)
            .sheet(item: $sheet) { s in
                switch s {
                case .add: AddToPlaylistSheet(id: id)
                case .edit: EditPlaylistSheet(p: p)
                case .actions: PlaylistActionsSheet(id: id)
                case .details: PlaylistDetailsSheet(p: p) { delete(p) }
                case .history: PlaylistHistorySheet(p: p)
                case .missing: NavigationStack { SpotifyMissingView(id: p.id, name: p.name) }.preferredColorScheme(.dark)
                }
            }
            .confirmationDialog("Delete “\(p.name)”?", isPresented: $deleting, titleVisibility: .visible) { Button("Delete Playlist", role: .destructive) { delete(p) } }
        }
    }
}

// MARK: - Artist page, Spotify theme

/// The photo with the name on it. Scrolling closes it from below while it darkens; the top of the photo stays put.
struct SpArtistHeader: View {
    let name: String; let thumb: String; let height: CGFloat; let side: CGFloat
    var body: some View {
        GeometryReader { g in
            let y = g.frame(in: .named("artistScroll")).minY, up = max(0, -y), pull = max(0, y), h = max(0, height + pull - up), w = g.size.width + side
            ZStack(alignment: .bottomLeading) {
                RemoteImage(url: artURL(thumb, 1080)) { $0.resizable().scaledToFill().frame(width: w, height: height + pull, alignment: .top) } placeholder: { spCard }
                    .frame(width: w, height: height + pull, alignment: .top).frame(height: h, alignment: .top).clipped()
                    .overlay(LinearGradient(stops: [.init(color: .clear, location: 0.45), .init(color: .black.opacity(0.45), location: 1)], startPoint: .top, endPoint: .bottom))
                    .overlay(spBase.opacity(Double(min(0.9, up / height))))
                Text(name).font(.system(size: 46, weight: .heavy)).foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.6).shadow(color: .black.opacity(0.35), radius: 6)
                    .frame(maxWidth: g.size.width, alignment: .leading).pageEdge().padding(.bottom, 12).opacity(1 - Double(max(0, up - height * 0.55) / (height * 0.25)))
            }.frame(width: w, height: h, alignment: .bottomLeading).clipped().offset(y: y > 0 ? -pull : up)
        }.frame(height: height)
    }
}
