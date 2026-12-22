import SwiftUI

struct LyricsResult: Codable, Hashable {
    var source: String
    var synced: String?
    var plain: String?
}

/// Another version of a song's lyrics that can be picked by hand (lrc.red, LRCLib).
struct LyricsOption: Codable, Hashable, Identifiable {
    var source: String; var id: String; var title: String; var artist: String
    var duration: Double?; var synced: Bool?
    var label: String {
        let d = Int(duration ?? 0)
        return "\(title) – \(artist)" + (d > 0 ? String(format: " · %d:%02d", d / 60, d % 60) : "")
    }
}

struct LyricLine: Hashable { var t: Double; var text: String }

enum LRC {
    static func parse(_ s: String) -> [LyricLine] {
        var out: [LyricLine] = []
        let re = try! NSRegularExpression(pattern: #"\[(\d+):(\d+(?:\.\d+)?)\]"#)
        for raw in s.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            let ns = line as NSString
            let ms = re.matches(in: line, range: NSRange(location: 0, length: ns.length))
            guard let last = ms.last else { continue }
            let text = ns.substring(from: last.range.location + last.range.length)
                .replacingOccurrences(of: #"<\d+:\d+(\.\d+)?>"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            for m in ms {
                let t = Double(ns.substring(with: m.range(at: 1)))! * 60 + Double(ns.substring(with: m.range(at: 2)))!
                out.append(LyricLine(t: t, text: text))
            }
        }
        return out.sorted { $0.t < $1.t }
    }
}

@MainActor final class LyricsStore: ObservableObject {
    static let shared = LyricsStore()
    @Published var results: [LyricsResult] = []
    @Published var chosen = 0
    @Published var loading = false
    @Published var forId: String?
    /// The lyrics being shown.
    var current: LyricsResult? { results.isEmpty ? nil : results[min(chosen, results.count - 1)] }
    private var cache: [String: [LyricsResult]] = [:]
    /// Other versions for the song shown, from the sources you can pick from by hand.
    @Published var options: [LyricsOption] = []
    private var optionsCache: [String: [LyricsOption]] = [:]
    /// What you picked for a song: "source", or "source|id" for another version. Used every time it plays.
    private var picks: [String: String] = UserDefaults.standard.dictionary(forKey: "lyricsPicks") as? [String: String] ?? [:]
    private static let mine = " · your pick"
    private func savePicks() { UserDefaults.standard.set(picks, forKey: "lyricsPicks") }
    /// Seconds the synced lyrics are moved for a song, kept per song: + shows each line sooner, − later. For a
    /// recording a little longer or shorter than the one the lyrics were timed to (e.g. a video with an intro).
    @Published private(set) var shifts: [String: Double] = UserDefaults.standard.dictionary(forKey: "lyricsShifts") as? [String: Double] ?? [:]
    var shift: Double { forId.flatMap { shifts[$0] } ?? 0 }
    func nudge(_ by: Double) {
        guard let id = forId else { return }
        let v = ((shifts[id] ?? 0) + by) * 10
        shifts[id] = abs(v.rounded() / 10) < 0.05 ? nil : v.rounded() / 10
        UserDefaults.standard.set(shifts, forKey: "lyricsShifts")
    }
    func resetShift() { guard let id = forId else { return }; shifts[id] = nil; UserDefaults.standard.set(shifts, forKey: "lyricsShifts") }
    /// Why Musixmatch gave nothing for a song, shown in the menu and under "No lyrics found".
    @Published private(set) var mxmWhy: [String: String] = [:]
    var why: String? { forId.flatMap { mxmWhy[$0] } }
    /// Versions offered under one source in the menu.
    func alternatives(for r: LyricsResult) -> [LyricsOption] {
        let base = r.source.replacingOccurrences(of: Self.mine, with: "")
        let key = base.hasPrefix("LRCLib") ? "LRCLib" : base
        return options.filter { $0.source == key }
    }
    /// Sources that have other versions but no match of their own here.
    var optionOnlySources: [String] {
        let have = Set(results.map { let b = $0.source.replacingOccurrences(of: Self.mine, with: ""); return b.hasPrefix("LRCLib") ? "LRCLib" : b })
        var out: [String] = []
        for o in options where !have.contains(o.source) && !out.contains(o.source) { out.append(o.source) }
        return out
    }
    func pickSource(_ i: Int) {
        guard let id = forId, results.indices.contains(i) else { return }
        chosen = i
        if !results[i].source.hasSuffix(Self.mine) { picks[id] = results[i].source; savePicks() }
    }
    func use(_ o: LyricsOption) {
        guard let id = forId else { return }
        Task {
            guard let r = try? await Backend.shared.call("lyricsOption", [o.source, o.id], as: LyricsResult?.self), Self.clean(r), forId == id else { return }
            picks[id] = o.source + "|" + o.id; savePicks()
            insertMine(r, for: id)
        }
    }
    private func insertMine(_ r: LyricsResult, for id: String) {
        var x = r; x.source = r.source + Self.mine
        results.removeAll { $0.source.hasSuffix(Self.mine) }
        results.insert(x, at: 0); chosen = 0
        cache[id] = results
    }
    /// Shows what you picked for this song before, if anything.
    private func applyPick(_ id: String) {
        guard let p = picks[id] else { return }
        let parts = p.split(separator: "|", maxSplits: 1).map(String.init)
        if parts.count == 2 {
            Task {
                guard let r = try? await Backend.shared.call("lyricsOption", [parts[0], parts[1]], as: LyricsResult?.self), forId == id else { return }
                insertMine(r, for: id)
            }
        } else if let i = results.firstIndex(where: { $0.source == parts[0] }) { chosen = i }
    }
    /// Lyrics you marked as belonging to another song ("song id|source"); never shown again for that song.
    private var wrong: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "wrongLyrics") ?? ["q90doA0czZ4|SimpMusic"])
    private func hidden(_ id: String, _ r: LyricsResult) -> Bool { wrong.contains(id + "|" + r.source) }
    /// "Wrong lyrics": hides what's shown now for this song and shows the next source, if there is one.
    func markWrong() {
        guard let id = forId, results.indices.contains(chosen) else { return }
        if results[chosen].source.hasSuffix(Self.mine) { picks[id] = nil; savePicks() }
        else { wrong.insert(id + "|" + results[chosen].source) }
        UserDefaults.standard.set(Array(wrong), forKey: "wrongLyrics")
        results.remove(at: chosen); chosen = 0
        cache[id] = results
    }

    func load(_ t: Track) {
        guard forId != t.id else { return }
        forId = t.id; chosen = 0
        options = optionsCache[t.id] ?? []
        if let c = cache[t.id] { results = c; loading = false; return }
        results = []; loading = true
        Task {
            var s = t
            if t.videoType == "video" { if let song = await Player.shared.song(for: t) { s = song } else { s.id = "" } }
            let artist = s.artists.first?.name ?? ""
            Task {
                let o = (try? await Backend.shared.call("lyricsOptions", [s.title, artist, s.duration], as: [LyricsOption].self)) ?? []
                optionsCache[t.id] = o
                if forId == t.id { options = o }
            }
            // Musixmatch runs in Swift alongside the other sources (it needs the user's login).
            let mxm: Task<Musixmatch.Answer, Never>? = MusixmatchAuth.shared.login.map { login in
                let (title, dur, artists) = (s.title, Double(s.duration), s.artists.map(\.name))
                return Task {
                    do { return try await withTimeout(25) { await Musixmatch.lyrics(title: title, artist: artist, artists: artists, duration: dur, login: login) } }
                    catch { Backend.shared.addLog("musixmatch: no answer in 25 s"); return Musixmatch.Answer(why: "Musixmatch didn't answer", failed: true) }
                }
            }
            var r = ((try? await Backend.shared.call("lyrics", [s.id, s.title, artist, s.duration], as: [LyricsResult].self)) ?? [])
                .filter { $0.source != "Musixmatch" && !hidden(t.id, $0) }
            r = r.filter { $0.synced != nil } + r.filter { $0.synced == nil }      // synced lyrics always come first
            guard forId == t.id else { return }
            // Show the other sources straight away; Musixmatch can take longer.
            if mxm == nil || !r.isEmpty { results = r; loading = false }
            let answer = await mxm?.value
            mxmWhy[t.id] = answer?.why
            if let m = answer?.result, Self.clean(m), !hidden(t.id, m) {
                // synced first, Musixmatch first among its kind; keep showing whatever was picked
                r.insert(m, at: 0)
                r = r.filter { $0.synced != nil } + r.filter { $0.synced == nil }
                if forId == t.id {
                    let picked = results.indices.contains(chosen) ? results[chosen].source : nil
                    results = r
                    // Synced lyrics that come in later take over from plain ones, unless you picked a source for this song.
                    let keep = picks[t.id] != nil || (picked.flatMap { p in r.first { $0.source == p } }?.synced != nil)
                    chosen = keep ? picked.flatMap { p in r.firstIndex { $0.source == p } } ?? 0 : 0
                }
            }
            if answer?.failed != true { cache[t.id] = r }     // ask again next time
            if forId == t.id { results = r; loading = false; applyPick(t.id) }
        }
    }

    /// Forgets cached lyrics and looks again (after a Musixmatch login or logout).
    func reload() {
        cache.removeAll()
        forId = nil
        if let t = Player.shared.current { load(t) }
    }

    /// Safety net for a kosher app (same list as the other sources): lyrics with crude words are never shown.
    private static let crude = try! NSRegularExpression(pattern: #"\b(?:mother)?f(?:[u\*@#]+ck|[\*@#]+k)\w*|\bsh[i1!\*@#]+t(?:s|ty|ting|head|show)?\b|\bb[i1!\*@#]+tch\w*|\bn[i1!\*@#]+gg(?:a|as|az|er|ers)\b|\p{L}\*+\p{L}|\b(?:pussy|dicks?|cocks?|thots?|hoes?|whores?|sluts?|assholes?|bastards?|goddamn|sexy|sex|porn\w*|boobs?|booty|twerk\w*|weed|cocaine|xanax|glocks?|te quiero|mamacita)\b|(?<!\p{L})(?:סקס|סקסי|סקסית|שרמוטה|זונה|בן זונה|כוסית|כוס אמק)(?!\p{L})"#, options: .caseInsensitive)
    static func clean(_ r: LyricsResult) -> Bool {
        let s = (r.synced ?? "") + " " + (r.plain ?? "")
        return crude.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) == nil
    }
}

struct LyricsView: View {
    @ObservedObject var p = Player.shared
    @ObservedObject var s = LyricsStore.shared
    @ObservedObject var mxm = MusixmatchAuth.shared
    @LabState private var showLogin = false
    /// Apple Music theme: just the lyrics (no heading or close button); where they come from sits at the end.
    var bare = false
    /// The Sing and full-screen buttons are under the Duo's status column, not beside the words.
    var rail = false
    var close: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            if !bare { HStack {
                Text("Lyrics").font(.title2.bold()).fixedSize()
                Spacer(minLength: 6)
                SingButton(across: true)
                if !s.results.isEmpty || !s.options.isEmpty {
                    ViewThatFits(in: .horizontal) { LyricsSourceMenu().fixedSize(); LyricsSourceMenu(compact: true).fixedSize(); LyricsSourceMenu(compact: true) }
                }
                if s.current != nil { GlassCircle(icon: LyricsFull.open, label: "Full-screen lyrics") { FullStage.shared.open(.lyrics) } }
                GlassCircle(icon: "chevron.down", label: "Close lyrics") { withAnimation { close() } }
            } }
            if !bare { SingNote().frame(maxWidth: .infinity, alignment: .trailing) }
            HStack(alignment: .top, spacing: 10) {
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                if bare, !rail {
                    VStack(spacing: 12) { SingButton(); GlassCircle(icon: LyricsFull.open, label: "Full-screen lyrics", size: 43) { FullStage.shared.open(.lyrics) } }.padding(.top, 8)
                }
            }
        }
        .onAppear { if let t = p.current { s.load(t) } }
        .onChange(of: p.current?.id) { _ in if let t = p.current { s.load(t) } }
    }

    @ViewBuilder var content: some View {
        if s.loading {
            Spacer(); ProgressView("Looking in all sources…"); Spacer()
        } else if s.results.isEmpty {
            Spacer()
            VStack(spacing: 8) {
                Image(systemName: "text.quote").font(.largeTitle)
                Text("No lyrics found for this song").font(.headline)
                Text("Most Jewish songs aren't in the lyrics databases yet.").font(.footnote).foregroundStyle(.secondary)
                if let why = s.why { Text(why + ".").font(.footnote).foregroundStyle(.secondary) }
                if mxm.login == nil {
                    Button("Log in to Musixmatch for more lyrics") { showLogin = true }
                        .font(.footnote.weight(.semibold)).padding(.top, 6)
                }
            }.multilineTextAlignment(.center)
            .sheet(isPresented: $showLogin) { MusixmatchLoginView() }
            Spacer()
        } else {
            let r = s.results[min(s.chosen, s.results.count - 1)]
            if let syn = r.synced, case let lines = LRC.parse(syn), !lines.isEmpty {
                SyncedLyrics(lines: lines, big: bare, footer: bare ? AnyView(LyricsSourceMenu()) : nil)
            } else {
                let text = r.plain ?? r.synced ?? ""
                let rtl = lyricsAreRTL(text.components(separatedBy: "\n"))
                ScrollView {
                    VStack(alignment: rtl ? .trailing : .leading, spacing: 16) {
                        Text(text)
                            .font(bare ? .system(size: 30, weight: .bold) : .title3.weight(.semibold)).lineSpacing(6)
                            .multilineTextAlignment(rtl ? .trailing : .leading)
                            .frame(maxWidth: .infinity, alignment: rtl ? .trailing : .leading)
                        if bare { LyricsSourceMenu() }
                    }.padding(.vertical)
                }
            }
        }
    }

}

/// A round Liquid Glass button with a white symbol.
struct GlassCircle: View {
    let icon: String; let label: String; var size: CGFloat = 40; let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size * 0.38, weight: .semibold)).foregroundStyle(.white)
                .frame(width: size, height: size).modifier(Glass(shape: Circle()))
        }.buttonStyle(Press()).accessibilityLabel(label)
    }
}

/// Lyrics on the whole screen, centred: synced ones follow the song, plain ones scroll. The screen stays on.
struct LyricsFull: View {
    static let open = "arrow.up.left.and.arrow.down.right"
    @ObservedObject var p = Player.shared
    @ObservedObject var s = LyricsStore.shared
    var body: some View {
        GeometryReader { g in
            let size = min(46, max(28, min(g.size.width, g.size.height * 1.3) * 0.072))
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    GlassCircle(icon: "arrow.down.right.and.arrow.up.left", label: "Leave full screen", size: 46) { FullStage.shared.close() }
                    VStack(spacing: 2) {
                        Text(p.current?.title ?? "").font(.headline).lineLimit(1)
                        Text(p.current?.artistLine ?? "").font(.subheadline).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                    }.frame(maxWidth: .infinity)
                    GlassCircle(icon: p.isPlaying ? "pause.fill" : "play.fill", label: p.isPlaying ? "Pause" : "Play", size: 46) { p.toggle() }
                }.padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 6)
                words(size, height: g.size.height)
                    .frame(maxWidth: 900).padding(.horizontal, 24).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay(alignment: .bottomTrailing) { HStack(alignment: .bottom, spacing: 12) { SingNote().padding(.bottom, 14); SingButton() }.padding(20) }
        }
        .background(AMBackdrop(art: p.current?.art ?? ""))
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear { if let t = p.current { s.load(t) } }
        .onChange(of: p.current?.id) { _, _ in if let t = p.current { s.load(t) } }
    }
    @ViewBuilder func words(_ size: CGFloat, height: CGFloat) -> some View {
        if s.loading { ProgressView().tint(.white) }
        else if let r = s.current {
            if let syn = r.synced, case let lines = LRC.parse(syn), !lines.isEmpty {
                // Room for the first and last lines to reach the middle of the screen too.
                SyncedLyrics(lines: lines, big: true, footer: AnyView(LyricsSourceMenu()), centred: size, edge: max(120, height * 0.4))
                    .id(s.forId ?? "")
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 24) {
                        Text(r.plain ?? r.synced ?? "").font(.system(size: size * 0.85, weight: .bold)).lineSpacing(8)
                            .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                        LyricsSourceMenu()
                    }.padding(.vertical, 40)
                }.id(s.forId ?? "")
            }
        } else {
            VStack(spacing: 8) { Image(systemName: "text.quote").font(.largeTitle); Text("No lyrics found for this song").font(.headline) }
        }
    }
}

/// Lyrics that are mostly Hebrew (or another right-to-left script) line up on the right, English lines in them too,
/// as the Music app does.
func lyricsAreRTL(_ lines: [String]) -> Bool {
    let filled = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    guard !filled.isEmpty else { return false }
    let rtl = filled.filter { $0.unicodeScalars.contains { (0x0590...0x08FF).contains($0.value) } }.count
    return rtl * 2 >= filled.count
}

/// The moving lyrics. The clock is only used to find the current line, so nothing redraws until the line changes.
struct SyncedLyrics: View {
    let lines: [LyricLine]
    var big = false
    var footer: AnyView? = nil
    /// Full screen: lines in the middle, this big, with this much room above the first and below the last.
    var centred: CGFloat? = nil
    var edge: CGFloat = 120
    @LabState private var cur = -1
    /// Measured against the recordings (four songs, 22 Dec 2026): the singing starts 0.3-0.9 s after the time written in
    /// the lyrics, so a line lights up just after its time. Lighting it before (0.3 s, then 0.65 s) ran a line ahead.
    static let lead = -0.1
    static func line(_ lines: [LyricLine], _ t: Double) -> Int { lines.lastIndex { $0.t <= t + lead } ?? -1 }
    /// You're scrolling through the words yourself: they stay sharp and don't jump back until you've left them a moment.
    @LabState private var free = false
    @LabState private var back: Task<Void, Never>?
    /// The line being sung sits near the top in the Apple Music theme, in the middle elsewhere.
    private var spot: UnitPoint { big && centred == nil ? UnitPoint(x: 0.5, y: 0.16) : .center }
    private func blur(_ i: Int) -> CGFloat {
        guard big, !free, i != cur, cur >= 0 else { return 0 }
        return min(6, 1.2 + CGFloat(abs(i - cur)) * 1.3)
    }
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                let rtl = lyricsAreRTL(lines.map(\.text))
                VStack(alignment: centred != nil ? .center : rtl ? .trailing : .leading, spacing: centred.map { $0 * 0.75 } ?? (big ? 28 : 18)) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
                        Text(l.text.isEmpty ? "♪" : l.text)
                            .font(centred.map { .system(size: $0, weight: .bold) } ?? (big ? .system(size: 33, weight: .bold) : .title2.bold()))
                            .multilineTextAlignment(centred != nil ? .center : rtl ? .trailing : .leading)
                            .lineLimit(nil).fixedSize(horizontal: false, vertical: true)      // never "…" in place of the last word
                            .foregroundStyle(.white.opacity(i == cur ? 1 : big ? 0.42 : i < cur ? 0.45 : 0.3))
                            .blur(radius: blur(i))
                            .scaleEffect(i == cur ? 1.03 : 1, anchor: centred != nil ? .center : rtl ? .trailing : .leading)
                            .frame(maxWidth: .infinity, alignment: centred != nil ? .center : rtl ? .trailing : .leading)
                            .contentShape(Rectangle())
                            .onTapGesture { free = false; Player.shared.seek(max(0, l.t - LyricsStore.shared.shift)) }
                            .id(i)
                    }
                    if let footer { footer.padding(.top, 20) }
                }.padding(.top, big && centred == nil ? 40 : edge).padding(.bottom, big && centred == nil ? 320 : edge)
            }
            .modifier(ScrollingByHand { byHand in
                back?.cancel()
                if byHand { withAnimation(.easeOut(duration: 0.2)) { free = true } }
                else if free {
                    back = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                        guard !Task.isCancelled else { return }
                        withAnimation(.spring(response: 0.5, dampingFraction: 0.95)) { free = false; proxy.scrollTo(max(cur, 0), anchor: spot) }
                    }
                }
            })
            .scrollClipDisabled()      // the soft edges of blurred words may go past the side; top and bottom fade out
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08), .init(color: .black, location: big ? 0.75 : 0.9), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom).padding(.horizontal, -24))
            .onReceive(Player.shared.clock.$time) { t in
                let c = Self.line(lines, t + LyricsStore.shared.shift)
                guard c != cur else { return }
                withAnimation(.spring(response: 0.45, dampingFraction: 0.95)) { cur = c; if !free { proxy.scrollTo(max(c, 0), anchor: spot) } }
            }
            .onAppear { cur = Self.line(lines, Player.shared.time + LyricsStore.shared.shift); proxy.scrollTo(max(cur, 0), anchor: spot) }
        }
    }
}

/// Tells when a finger starts and stops scrolling (not when the app scrolls by itself). iOS 18.
struct ScrollingByHand: ViewModifier {
    let changed: (Bool) -> Void
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollPhaseChange { _, new in if new == .interacting { changed(true) } else if new == .idle { changed(false) } }
        } else { content }
    }
}

/// Small menu next to the lyrics: shows where they come from and lets you pick another source.
/// The lyrics sources to choose from (in the source menu, and when you hold the Apple Music theme's lyrics button).
struct LyricsSourceItems: View {
    @ObservedObject var s = LyricsStore.shared
    private func name(_ r: LyricsResult) -> String { r.synced != nil ? "\(r.source) · synced" : r.source }
    private func icon(_ r: LyricsResult) -> String { r.synced != nil ? "clock" : "text.alignleft" }
    @ViewBuilder private func options(_ list: [LyricsOption]) -> some View {
        ForEach(list) { o in
            Button { s.use(o) } label: { Label(o.label, systemImage: o.synced == false ? "text.alignleft" : "music.note") }
        }
    }
    var body: some View {
        let cur = s.current
                ForEach(Array(s.results.enumerated()), id: \.offset) { i, r in
                    let alts = s.alternatives(for: r)
                    if alts.isEmpty {
                        Button { s.pickSource(i) } label: { Label(name(r), systemImage: i == s.chosen ? "checkmark" : icon(r)) }
                    } else {
                        // The arrow: other versions from the same source (a cover, a live take…)
                        Menu {
                            Button { s.pickSource(i) } label: { Label("Best match", systemImage: i == s.chosen ? "checkmark" : icon(r)) }
                            Section("Other versions") { options(alts) }
                        } label: { Label(name(r), systemImage: i == s.chosen ? "checkmark" : icon(r)) }
                    }
                }
                ForEach(s.optionOnlySources, id: \.self) { src in
                    Menu { options(s.options.filter { $0.source == src }) } label: { Label("\(src) (other versions)", systemImage: "ellipsis.circle") }
                }
                if let why = s.why { Button {} label: { Label(why, systemImage: "lock") }.disabled(true) }
                if cur?.synced != nil {
                    Divider()
                    Section(s.shift == 0 ? "Timing" : String(format: "Timing: %@%.1f s", s.shift > 0 ? "+" : "", s.shift)) {
                        Button { s.nudge(0.5) } label: { Label("Lyrics Sooner (½ s)", systemImage: "backward") }
                        Button { s.nudge(-0.5) } label: { Label("Lyrics Later (½ s)", systemImage: "forward") }
                        if s.shift != 0 { Button { s.resetShift() } label: { Label("Reset Timing", systemImage: "arrow.counterclockwise") } }
                    }
                }
                if cur != nil && Kosher.shared.isAdminDevice {
                Divider()
                Button(role: .destructive) { withAnimation { s.markWrong() } } label: {
                    Label("Wrong lyrics (hide for this song)", systemImage: "exclamationmark.bubble")
                }
                }
    }
}

struct LyricsSourceMenu: View {
    /// Only the name, where room is short.
    var compact = false
    @ObservedObject var s = LyricsStore.shared
    private func name(_ r: LyricsResult) -> String { r.synced != nil ? "\(r.source) · synced" : r.source }
    private func icon(_ r: LyricsResult) -> String { r.synced != nil ? "clock" : "text.alignleft" }
    @ViewBuilder private func options(_ list: [LyricsOption]) -> some View {
        ForEach(list) { o in
            Button { s.use(o) } label: { Label(o.label, systemImage: o.synced == false ? "text.alignleft" : "music.note") }
        }
    }
    var body: some View {
        if s.current != nil || !s.options.isEmpty {
            let cur = s.current
            Menu {
                LyricsSourceItems()
            } label: {
                HStack(spacing: 5) {
                    if !compact { Image(systemName: cur == nil ? "ellipsis.circle" : cur?.synced != nil ? "clock" : "text.alignleft") }
                    Text(cur?.source ?? "Other versions").lineLimit(1)
                    if !compact { Image(systemName: "chevron.down").font(.caption2.weight(.bold)) }
                }
                .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                .padding(.horizontal, 12).frame(minHeight: 36)
                .modifier(Glass(shape: Capsule()))
            }
            .accessibilityLabel("Lyrics from \(cur?.source ?? "other versions")")
        }
    }
}
