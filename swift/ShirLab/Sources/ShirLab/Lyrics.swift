import SwiftUI

struct LyricsResult: Codable, Hashable {
    var source: String
    var synced: String?
    var plain: String?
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
    /// Lyrics you marked as belonging to another song ("song id|source"); never shown again for that song.
    private var wrong: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "wrongLyrics") ?? ["q90doA0czZ4|SimpMusic"])
    private func hidden(_ id: String, _ r: LyricsResult) -> Bool { wrong.contains(id + "|" + r.source) }
    /// "Wrong lyrics": hides what's shown now for this song and shows the next source, if there is one.
    func markWrong() {
        guard let id = forId, results.indices.contains(chosen) else { return }
        wrong.insert(id + "|" + results[chosen].source)
        UserDefaults.standard.set(Array(wrong), forKey: "wrongLyrics")
        results.remove(at: chosen); chosen = 0
        cache[id] = results
    }

    func load(_ t: Track) {
        guard forId != t.id else { return }
        forId = t.id; chosen = 0
        if let c = cache[t.id] { results = c; loading = false; return }
        results = []; loading = true
        Task {
            var s = t
            if t.videoType == "video" { if let song = await Player.shared.song(for: t) { s = song } else { s.id = "" } }
            let artist = s.artists.first?.name ?? ""
            // Musixmatch runs in Swift alongside the other sources (it needs the user's login).
            let mxm: Task<LyricsResult?, Never>? = MusixmatchAuth.shared.login.map { login in
                let (title, dur) = (s.title, Double(s.duration))
                return Task {
                    do { return try await withTimeout(25) { await Musixmatch.lyrics(title: title, artist: artist, duration: dur, login: login) } }
                    catch { Backend.shared.addLog("musixmatch: no answer in 25 s"); return nil }
                }
            }
            var r = ((try? await Backend.shared.call("lyrics", [s.id, s.title, artist, s.duration], as: [LyricsResult].self)) ?? [])
                .filter { $0.source != "Musixmatch" && !hidden(t.id, $0) }
            guard forId == t.id else { return }
            // Show the other sources straight away; Musixmatch can take longer.
            if mxm == nil || !r.isEmpty { results = r; loading = false }
            if let m = await mxm?.value, Self.clean(m), !hidden(t.id, m) {
                // synced first, Musixmatch first among its kind; keep showing whatever was picked
                r.insert(m, at: 0)
                r = r.filter { $0.synced != nil } + r.filter { $0.synced == nil }
                if forId == t.id {
                    let picked = results.indices.contains(chosen) ? results[chosen].source : nil
                    results = r
                    chosen = picked.flatMap { p in r.firstIndex { $0.source == p } } ?? 0
                }
            }
            cache[t.id] = r
            if forId == t.id { results = r; loading = false }
        }
    }

    /// Forgets cached lyrics and looks again (after a Musixmatch login or logout).
    func reload() {
        cache.removeAll()
        forId = nil
        if let t = Player.shared.current { load(t) }
    }

    /// Safety net for a kosher app (same list as the other sources): lyrics with crude words are never shown.
    private static let crude = try! NSRegularExpression(pattern: #"\b(fuck\w*|shit\w*|bitch\w*|nigg\w*|pussy|dick|cock|thots?|hoes?|twerk\w*|weed|cocaine|xanax|glocks?)\b"#, options: .caseInsensitive)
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
    var close: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Lyrics").font(.title2.bold())
                Spacer()
                if !s.results.isEmpty { LyricsSourceMenu() }
                TonalButton(icon: "chevron.down", size: 44) { withAnimation { close() } }
            }
            content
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
                synced(lines)
            } else {
                ScrollView {
                    Text(r.plain ?? r.synced ?? "")
                        .font(.title3.weight(.semibold)).lineSpacing(6)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical)
                }
            }
        }
    }

    func synced(_ lines: [LyricLine]) -> some View { SyncedLyrics(lines: lines) }
}

/// The moving lyrics. The clock is only used to find the current line, so nothing redraws until the line changes.
struct SyncedLyrics: View {
    let lines: [LyricLine]
    @LabState private var cur = -1
    static func line(_ lines: [LyricLine], _ t: Double) -> Int { lines.lastIndex { $0.t <= t + 0.3 } ?? -1 }
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
                        Text(l.text.isEmpty ? "♪" : l.text)
                            .font(.title2.bold())
                            .foregroundStyle(.white.opacity(i == cur ? 1 : i < cur ? 0.45 : 0.3))
                            .scaleEffect(i == cur ? 1.03 : 1, anchor: .leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture { Player.shared.seek(l.t) }
                            .id(i)
                    }
                }.padding(.vertical, 120)
            }
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08), .init(color: .black, location: 0.9), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            .onReceive(Player.shared.clock.$time) { t in
                let c = Self.line(lines, t)
                guard c != cur else { return }
                withAnimation(.spring(response: 0.5, dampingFraction: 0.9)) { cur = c; proxy.scrollTo(max(c, 0), anchor: .center) }
            }
            .onAppear { cur = Self.line(lines, Player.shared.time); proxy.scrollTo(max(cur, 0), anchor: .center) }
        }
    }
}

/// Small menu next to the lyrics: shows where they come from and lets you pick another source.
struct LyricsSourceMenu: View {
    @ObservedObject var s = LyricsStore.shared
    var body: some View {
        if let cur = s.current {
            Menu {
                Picker("Lyrics source", selection: $s.chosen) {
                    ForEach(Array(s.results.enumerated()), id: \.offset) { i, r in
                        Label(r.synced != nil ? "\(r.source) · synced" : r.source,
                              systemImage: r.synced != nil ? "clock" : "text.alignleft").tag(i)
                    }
                }
                Divider()
                Button(role: .destructive) { withAnimation { s.markWrong() } } label: {
                    Label("Wrong lyrics (hide for this song)", systemImage: "exclamationmark.bubble")
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: cur.synced != nil ? "clock" : "text.alignleft")
                    Text(cur.source).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                }
                .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Capsule().fill(.white.opacity(0.15)))
            }
            .accessibilityLabel("Lyrics from \(cur.source)")
        }
    }
}
