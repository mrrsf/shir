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
        if cache[t.id] == nil, let kept = Self.kept(t.id) { cache[t.id] = kept.filter { !hidden(t.id, $0) && Self.clean($0) } }
        if let c = cache[t.id], !c.isEmpty {
            results = c; loading = false
            if picks[t.id] != nil, !c.contains(where: { $0.source.hasSuffix(Self.mine) }) { applyPick(t.id) }
            if optionsCache[t.id] == nil, t.videoType != "video" {
                Task {
                    let o = Self.sameSinger((try? await Backend.shared.call("lyricsOptions", [t.title, t.artists.first?.name ?? "", t.duration], as: [LyricsOption].self)) ?? [], t)
                    optionsCache[t.id] = o
                    if forId == t.id { options = o; preferSynced(t) }
                }
            }
            lookAhead(); return
        }
        results = []; loading = true
        Task {
            var s = t
            if t.videoType == "video" { if let song = await Player.shared.song(for: t) { s = song } else { s.id = "" } }
            let artist = s.artists.first?.name ?? ""
            Task {
                let o = Self.sameSinger((try? await Backend.shared.call("lyricsOptions", [s.title, artist, s.duration], as: [LyricsOption].self)) ?? [], s)
                optionsCache[t.id] = o
                if forId == t.id { options = o; preferSynced(t) }
            }
            // Musixmatch runs in Swift alongside the other sources (it needs the user's login).
            let mxm = Self.askMusixmatch(s)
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
            if answer?.failed != true { cache[t.id] = r; Self.keep(r, t.id) }     // otherwise ask again next time
            if forId == t.id { results = r; loading = false; applyPick(t.id); preferSynced(t); lookAhead() }
        }
    }
    /// Synced lyrics are the default. When the sources only gave plain ones, a synced version of the same song (one of its
    /// own singers, the same length to 2 seconds) from the list you can pick from is used by itself. What you picked stays.
    private func preferSynced(_ t: Track) {
        guard forId == t.id, !loading, picks[t.id] == nil, t.duration > 0, !results.contains(where: { $0.synced != nil }) else { return }
        let fit = (optionsCache[t.id] ?? []).filter { $0.synced != false && abs(($0.duration ?? 0) - Double(t.duration)) <= 2 }.prefix(4)
        guard !fit.isEmpty else { return }
        Task {
            for o in fit {
                guard let r = try? await Backend.shared.call("lyricsOption", [o.source, o.id], as: LyricsResult?.self), let syn = r.synced, LRC.parse(syn).count > 3, Self.clean(r), !hidden(t.id, r) else { continue }
                guard forId == t.id, picks[t.id] == nil, !results.contains(where: { $0.synced != nil }) else { return }
                results.insert(r, at: 0); chosen = 0
                cache[t.id] = results; Self.keep(results, t.id)
                Backend.shared.addLog("lyrics: synced version from \(o.source)")
                return
            }
        }
    }
    /// The words for a song playing on the Watch: what this phone has kept, or a look in all its sources.
    static func found(id: String, title: String, artists: [String], seconds: Int) async -> LyricsResult? {
        if let k = kept(id)?.filter(clean), !k.isEmpty { return k.first { $0.synced != nil } ?? k.first }
        let t = Track(id: id, title: title, artists: artists.map { ArtistRef(name: $0, id: "") }, album: nil, thumb: "", duration: seconds, videoType: "song"), mxm = askMusixmatch(t)
        var r = ((try? await Backend.shared.call("lyrics", [id, title, artists.first ?? "", seconds], as: [LyricsResult].self)) ?? []).filter { $0.source != "Musixmatch" }
        if let m = await mxm?.value.result { r.insert(m, at: 0) }
        r = r.filter(clean)
        return r.first { $0.synced != nil } ?? r.first
    }
    private static func askMusixmatch(_ s: Track) -> Task<Musixmatch.Answer, Never>? {
        guard s.artists.contains(where: { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }) else { return nil }      // a title alone brings strangers' songs
        return MusixmatchAuth.shared.login.map { login in
            let (title, artist, dur, artists) = (s.title, s.artists.first?.name ?? "", Double(s.duration), s.artists.map(\.name))
            return Task {
                do { return try await withTimeout(25) { await Musixmatch.lyrics(title: title, artist: artist, artists: artists, duration: dur, login: login) } }
                catch { Backend.shared.addLog("musixmatch: no answer in 25 s"); return Musixmatch.Answer(why: "Musixmatch didn't answer", failed: true) }
            }
        }
    }
    /// Only versions by one of the song's own singers: a title alone ("Choose Life") also brings strangers' songs, not all of
    /// them Jewish. Names in different alphabets that can't be compared need the same length to the second.
    private static func sameSinger(_ list: [LyricsOption], _ t: Track) -> [LyricsOption] {
        let ours = t.artists.map(\.name)
        // And only of this song: "Eternal" isn't "Eternal Now". What's in brackets (Live, feat. …) may differ.
        func bare(_ s: String) -> String { SameArtist.norm(s.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression).replacingOccurrences(of: #"\s+-\s.*$"#, with: "", options: .regularExpression)) }
        let name = bare(t.title)
        return list.filter { o in
            guard !name.isEmpty, bare(o.title) == name else { return false }
            switch SameArtist.any(ours, o.artist) {
            case true?: return true
            case false?: return false
            case nil: return !o.artist.isEmpty && Kosher.shared.whitelist.artistsAllowed([o.artist], ids: [""]) && t.duration > 0 && abs((o.duration ?? 0) - Double(t.duration)) <= 1.5
            }
        }
    }
    private var ahead: Task<Void, Never>?
    /// The next song's lyrics, found while this one plays, so they're there the moment it starts.
    private func lookAhead() {
        ahead?.cancel()
        ahead = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            let p = Player.shared
            guard !Task.isCancelled, p.queue.indices.contains(p.index + 1) else { return }
            let t = p.queue[p.index + 1]
            guard t.videoType != "video" else { return }
            if let c = cache[t.id] ?? Self.kept(t.id)?.filter({ !hidden(t.id, $0) && Self.clean($0) }) { translateAhead(c, t); return }
            let mxm = Self.askMusixmatch(t)
            guard var r = try? await Backend.shared.call("lyrics", [t.id, t.title, t.artists.first?.name ?? "", t.duration], as: [LyricsResult].self) else { return }
            r = r.filter { $0.source != "Musixmatch" && !hidden(t.id, $0) }
            let answer = await mxm?.value
            if let m = answer?.result, Self.clean(m), !hidden(t.id, m) { r.insert(m, at: 0) }
            r = r.filter { $0.synced != nil } + r.filter { $0.synced == nil }
            guard answer?.failed != true, !r.isEmpty, cache[t.id] == nil else { return }
            mxmWhy[t.id] = answer?.why
            cache[t.id] = r; Self.keep(r, t.id)
            translateAhead(r, t)
        }
    }
    /// Of the version that will be shown: what you picked for that song, or the first.
    private func translateAhead(_ r: [LyricsResult], _ t: Track) {
        guard picks[t.id]?.contains("|") != true, let v = r.first(where: { $0.source == picks[t.id] }) ?? r.first else { return }
        LyricsTranslation.shared.ahead(v, t)
    }
    // Lyrics found before, kept on the phone for a month.
    private struct Kept: Codable { var at: Date; var results: [LyricsResult] }
    private static let folder: URL = {
        let u = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("lyrics3", isDirectory: true)
        // Found with looser checks before 11.06, so some are another song's: looked up again.
        for old in ["lyrics", "lyrics2"] { try? FileManager.default.removeItem(at: u.deletingLastPathComponent().appendingPathComponent(old, isDirectory: true)) }
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    private static func keep(_ r: [LyricsResult], _ id: String) {
        guard !id.isEmpty else { return }
        let f = folder.appendingPathComponent(id + ".json"), own = r.filter { !$0.source.hasSuffix(mine) }
        if own.isEmpty { try? FileManager.default.removeItem(at: f); return }
        if let d = try? JSONEncoder().encode(Kept(at: Date(), results: own)) { try? d.write(to: f, options: .atomic) }
    }
    private static func kept(_ id: String) -> [LyricsResult]? {
        guard let d = try? Data(contentsOf: folder.appendingPathComponent(id + ".json")), let k = try? JSONDecoder().decode(Kept.self, from: d),
              Date().timeIntervalSince(k.at) < 30 * 86400 else { return nil }
        return k.results
    }

    /// Forgets cached lyrics and looks again (after a Musixmatch login or logout).
    func reload() {
        cache.removeAll()
        for f in (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? [] { try? FileManager.default.removeItem(at: f) }
        forId = nil
        if let t = Player.shared.current { load(t) }
    }

    static func clean(_ r: LyricsResult) -> Bool { LyricsRules.clean((r.synced ?? "") + " " + (r.plain ?? "")) }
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
                    VStack(spacing: 12) { SingButton(); GlassCircle(icon: LyricsFull.open, label: "Full-screen lyrics", size: 43) { FullStage.shared.open(.lyrics) }; TranslateButton() }.padding(.top, 8)
                }
            }
            // The heading's row is full; at the foot of the words it fits at every width.
            .overlay(alignment: .bottomLeading) { if !bare { TranslateButton(named: true).padding(.bottom, 8) } }
        }
        .modifier(Translates())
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
                        PlainWords(text: text, size: bare ? 30 : 20, spacing: 6, side: rtl ? .trailing : .leading)
                        if bare { LyricsSourceMenu() }
                    }.padding(.vertical).padding(.bottom, bare ? 0 : 44)
                }
            }
        }
    }

}

/// Lyrics without times, with the translation under each line when it's on.
struct PlainWords: View {
    let text: String; let size: CGFloat; let spacing: CGFloat; let side: HorizontalAlignment
    @ObservedObject var tr = LyricsTranslation.shared
    var body: some View {
        let align: TextAlignment = side == .center ? .center : side == .trailing ? .trailing : .leading
        let frame: Alignment = side == .center ? .center : side == .trailing ? .trailing : .leading
        VStack(alignment: side, spacing: spacing) {
            ForEach(Array(text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, l in
                VStack(alignment: side, spacing: 3) {
                    Text(l.isEmpty ? " " : l).font(.system(size: size, weight: .bold)).lineSpacing(spacing)
                    if let t = tr.line(l) { Text(t).font(.system(size: max(13, size * 0.62), weight: .semibold)).opacity(0.7).padding(.bottom, 5) }
                }
                .multilineTextAlignment(align).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: frame)
            }
        }
    }
}

/// Spotify's lyrics background: one strong colour from the cover.
struct SpLyricsBack: View {
    @ObservedObject var th = Theme.shared
    var body: some View { th.lyricsColor.ignoresSafeArea() }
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
    /// Pinched bigger or smaller; remembered.
    @LabState private var zoom = min(2.4, max(0.5, UserDefaults.standard.object(forKey: "lyricsZoom") as? Double ?? 1))
    @LabState private var zoomFrom: Double?
    var body: some View {
        GeometryReader { g in
            let size = min(46, max(28, min(g.size.width, g.size.height * 1.3) * 0.072)) * zoom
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
                    .contentShape(Rectangle())
                    .simultaneousGesture(MagnifyGesture(minimumScaleDelta: 0.03)
                        .onChanged { v in
                            let from = zoomFrom ?? zoom; if zoomFrom == nil { zoomFrom = zoom }
                            let z = (min(2.4, max(0.5, from * v.magnification)) * 40).rounded() / 40      // small steps, so the words aren't laid out again for nothing
                            if z != zoom { zoom = z }
                        }
                        .onEnded { _ in zoomFrom = nil; UserDefaults.standard.set(zoom, forKey: "lyricsZoom") })
            }
            .overlay(alignment: .bottomLeading) { TranslateButton().padding(20) }
            .overlay(alignment: .bottomTrailing) { HStack(alignment: .bottom, spacing: 12) { SingNote().padding(.bottom, 14); SingButton() }.padding(20) }
        }
        .background { if Theme.shared.style == .spotify { SpLyricsBack() } else { AMBackdrop(art: p.current?.art ?? "") } }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .modifier(Translates(full: true))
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
                        PlainWords(text: r.plain ?? r.synced ?? "", size: size * 0.85, spacing: 8, side: .center)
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
    @ObservedObject var tr = LyricsTranslation.shared
    /// The line just tapped, kept lit while the player gets there (its clock still tells the old time for a moment).
    @LabState private var tapped: (line: Int, until: Date)?
    /// Spotify's look: what's been sung is white, what's coming is black, on a strong colour from the cover.
    private var spotify: Bool { Theme.shared.style == .spotify }
    /// The line being sung sits near the top in the Apple Music theme, a third down in Spotify's, in the middle elsewhere.
    private var spot: UnitPoint { centred != nil ? .center : big ? UnitPoint(x: 0.5, y: 0.16) : spotify ? UnitPoint(x: 0.5, y: 0.34) : .center }
    private var gap: CGFloat { centred.map { $0 * 0.75 } ?? (big ? 28 : spotify ? 11 : 18) }
    private var font: Font { .system(size: centred ?? (big ? 33 : spotify ? 24 : 22), weight: .bold) }
    private func colour(_ i: Int) -> Color {
        if spotify { return i <= cur ? .white : .black }
        return .white.opacity(i == cur ? 1 : big ? 0.42 : i < cur ? 0.45 : 0.3)
    }
    private func tap(_ i: Int, _ proxy: ScrollViewProxy) {
        back?.cancel()
        tapped = (i, Date().addingTimeInterval(0.7))
        // Just past the moment the line lights up; landing right on its start would still count as the line before.
        Player.shared.seek(max(0, lines[i].t - LyricsStore.shared.shift - Self.lead + 0.02), exact: true)
        withAnimation(.spring(response: 0.45, dampingFraction: 0.95)) { free = false; cur = i; proxy.scrollTo(i, anchor: spot) }
    }
    private func blur(_ i: Int) -> CGFloat {
        guard big, !spotify, !free, i != cur, cur >= 0 else { return 0 }
        return min(6, 1.2 + CGFloat(abs(i - cur)) * 1.3)
    }
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                let rtl = lyricsAreRTL(lines.map(\.text))
                VStack(alignment: centred != nil ? .center : rtl ? .trailing : .leading, spacing: 0) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
                        Button { tap(i, proxy) } label: {
                          VStack(alignment: centred != nil ? .center : rtl ? .trailing : .leading, spacing: 4) {
                              Text(l.text.isEmpty ? "♪" : l.text).font(font)
                              if let t = tr.line(l.text) { Text(t).font(.system(size: max(13, (centred ?? (big ? 33 : spotify ? 24 : 22)) * 0.6), weight: .semibold)).opacity(0.8) }
                          }
                            .multilineTextAlignment(centred != nil ? .center : rtl ? .trailing : .leading)
                            .lineLimit(nil).fixedSize(horizontal: false, vertical: true)      // never "…" in place of the last word
                            .foregroundStyle(colour(i))
                            .blur(radius: blur(i))
                            .scaleEffect(i == cur && !spotify ? 1.03 : 1, anchor: centred != nil ? .center : rtl ? .trailing : .leading)
                            .frame(maxWidth: .infinity, alignment: centred != nil ? .center : rtl ? .trailing : .leading)
                            .padding(.vertical, gap / 2)          // no dead space between the lines: every spot belongs to one of them
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(LyricPress(box: big && !spotify, inset: max(0, gap / 2 - 8)))
                        .id(i)
                    }
                    if let footer { footer.padding(.top, 20) }
                }.padding(.top, centred != nil ? edge : big ? 26 : spotify ? 14 : edge).padding(.bottom, centred != nil ? edge : big ? 320 : spotify ? 200 : edge)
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
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: spotify ? 0.05 : 0.08), .init(color: .black, location: spotify ? 0.92 : big ? 0.75 : 0.9), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom).padding(.horizontal, -24))
            .onReceive(Player.shared.clock.$time) { t in
                let c = Self.line(lines, t + LyricsStore.shared.shift)
                if let k = tapped { if Date() < k.until { return }; tapped = nil }
                guard c != cur else { return }
                withAnimation(.spring(response: 0.45, dampingFraction: 0.95)) { cur = c; if !free { proxy.scrollTo(max(c, 0), anchor: spot) } }
            }
            .onChange(of: tr.line(lines.first { !$0.text.isEmpty && tr.line($0.text) != nil }?.text ?? "") != nil) { _, _ in if !free { DispatchQueue.main.async { proxy.scrollTo(max(cur, 0), anchor: spot) } } }     // the lines grew or shrank
            .onChange(of: centred) { _, _ in if !free { proxy.scrollTo(max(cur, 0), anchor: spot) } }       // pinched: stay on the line being sung
            .onAppear { cur = Self.line(lines, Player.shared.time + LyricsStore.shared.shift); proxy.scrollTo(max(cur, 0), anchor: spot) }
        }
    }
}

/// A line under your finger. Apple Music's look puts a soft box around it that fades as the song jumps there.
private struct LyricPress: ButtonStyle {
    let box: Bool; let inset: CGFloat
    func makeBody(configuration c: Configuration) -> some View {
        c.label
            .background {
                if box {
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(c.isPressed ? 0.13 : 0))
                        .padding(.vertical, inset).padding(.horizontal, -14)
                }
            }
            .scaleEffect(c.isPressed && box ? 0.97 : 1)
            .opacity(c.isPressed && !box ? 0.6 : 1)
            .animation(c.isPressed ? nil : .easeOut(duration: 0.45), value: c.isPressed)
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
