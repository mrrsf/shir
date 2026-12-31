import SwiftUI
import ShirKosher

/// What YouTube Music offers while you type: texts to complete, and matching artists, songs and albums.
/// One small request (~0.15 s; a full search takes ~0.55 s).
struct Suggest: Codable { var texts: [String] = []; var songs: [Track] = []; var albums: [AlbumItem] = []; var artists: [ArtistItem] = [] }

/// One row of search results.
enum SearchHit: Identifiable, Hashable {
    case artist(ArtistItem), song(Track), album(AlbumItem)
    var id: String { switch self { case let .artist(a): "a:" + a.id; case let .song(t): "s:" + t.id; case let .album(a): "l:" + a.id } }
    /// Text the typed words are matched against.
    var text: String {
        switch self {
        case let .artist(a): a.name
        case let .song(t): t.title + " " + t.artistLine
        case let .album(a): a.title + " " + a.artists.map(\.name).joined(separator: " ")
        }
    }
}
enum SearchFilter: String, CaseIterable { case all = "All", songs = "Songs", artists = "Artists", albums = "Albums" }

/// Search as you type, in three steps that each add to the list without moving it around:
/// at once (kosher artist names + your own music), ~0.2 s (YouTube's suggestions), then the full search once typing stops.
@MainActor final class SearchModel: ObservableObject {
    struct Section { var title: String; var songs: [Track] }
    @Published private(set) var suggestions: [String] = []
    @Published private(set) var hits: [SearchHit] = []
    @Published private(set) var versions: [Section] = []   // kosher versions of songs the filter hid
    @Published private(set) var waiting = false
    @Published private(set) var submitted = false
    @Published private(set) var filter = SearchFilter.all
    private(set) var query = ""
    private var gen = 0            // answers for an older query are ignored
    private let k = Kosher.shared

    // MARK: Typing
    func update(_ raw: String) {
        let q = raw.trimmingCharacters(in: .whitespaces)
        guard q != query else { return }
        query = q; gen += 1; full = []; submitted = false; filter = .all; versions = []
        guard !q.isEmpty else { suggestions = []; hits = []; waiting = false; return }
        let g = gen
        let names = k.suggestions(q), local = localHits(q)
        // The artist you're probably typing: their songs are looked up too, so "it" already shows Itzik Dadya.
        let qn = KosherWhitelist.normalize(q)
        let guesses = Array(names.filter { let n = KosherWhitelist.normalize($0); return n != qn && n.hasPrefix(qn) }.prefix(2))
        suggestions = texts(names, cached("suggest", q)?.texts ?? [])
        // Straight away: your own matches, plus whatever on screen still fits what's typed.
        let kept = local + hits.filter { matches($0, qn) }
        if !kept.isEmpty { hits = merged([], kept) }
        let known = indexed(q)
        if !known.isEmpty { hits = merged(hits, known) }
        waiting = true
        // YouTube's quick suggestions and the full search run side by side: neither waits for the other, and each adds its
        // results the moment they come. After a short pause the list is the same one the Search key gives.
        Task {
            if cached("suggest", q) == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
            guard g == gen else { return }
            for (i, s) in ([q] + guesses).enumerated() {
                Task {
                    guard let got = await self.fetch("suggest", s), g == self.gen else { return }
                    if i == 0 { self.suggestions = self.texts(names, got.texts) }
                    let quick = self.allowed(got)
                    guard !quick.isEmpty else { return }
                    self.hits = self.merged(self.hits.filter { self.matches($0, qn) || full.contains($0.id) }, self.ranked(quick + known, qn))
                }
            }
        }
        Task {
            if cached("", q) == nil { try? await Task.sleep(nanoseconds: 160_000_000) }
            guard g == gen else { return }
            await everything(q, guesses.first, g)
            guard g == gen else { return }
            if !submitted { waiting = false }
            await findVideos(g)
            await prepareTop(g)
            if !submitted { await findAlbums(g) }
            if !submitted && hits.isEmpty { await findVersions(g) }
        }
    }
    private var full = Set<String>()       // what the full search brought for this query: later answers don't push it out
    /// The complete search, shown as each part comes in. One that failed (a patchy signal) is asked again by itself.
    private func everything(_ q: String, _ guess: String?, _ g: Int) async {
        let qn = KosherWhitelist.normalize(q)
        var got: [SearchHit] = []
        await withTaskGroup(of: Suggest?.self) { group in
            for (kind, text) in [("", q), ("song", q)] + (guess.map { [("", $0)] } ?? []) {
                group.addTask {
                    if let r = await self.fetch(kind, text) { return r }
                    try? await Task.sleep(nanoseconds: 700_000_000)
                    return await self.current(g) ? await self.fetch(kind, text) : nil
                }
            }
            for await r in group {
                guard g == gen, let r else { continue }
                got += allowed(r)
                full = Set(got.map(\.id))
                let fits = hits.filter { matches($0, qn) }
                hits = merged(fits, ranked(got + indexed(q), qn))
            }
        }
        guard g == gen else { return }
        got += await findKosher(q, got, g)
        // Nothing found: what's on screen belongs to the previous words.
        if g == gen, got.isEmpty { hits = hits.filter { matches($0, qn) } }
    }
    private func current(_ g: Int) -> Bool { g == gen }

    /// Common words ("happy birthday") fill YouTube's answer with songs the filter hides, and the kosher ones are pages down.
    /// When few are left, YouTube is asked for the same words among Jewish music too, and what fits goes on top.
    private func findKosher(_ q: String, _ got: [SearchHit], _ g: Int) async -> [SearchHit] {
        let qn = KosherWhitelist.normalize(q)
        let have = got.filter { if case .song = $0 { matches($0, qn) } else { false } }.count
        guard k.whitelist.enabled, qn.count >= 3, have < 4 else { return [] }
        async let a = fetch("song", q + " jewish")
        async let b = fetch("", q + " jewish music")
        let more = await [a, b].compactMap { $0 }.flatMap(allowed).filter { fits($0, qn) }
        guard g == gen, !more.isEmpty else { return [] }
        full.formUnion(more.map(\.id))
        let at = hits.firstIndex { !matches($0, qn) } ?? hits.count
        hits = merged(Array(hits[..<at]) + ranked(more, qn), Array(hits[at...]))
        return more
    }
    /// Fits what's typed, also when a word beside the song's full title is misspelled ("happy birthday shooim").
    private func fits(_ h: SearchHit, _ qn: String) -> Bool {
        if matches(h, qn) { return true }
        guard case let .song(t) = h else { return false }
        let title = KosherWhitelist.normalize(t.title).split(separator: " "), typed = Set(qn.split(separator: " "))
        return title.count >= 2 && title.allSatisfy(typed.contains)
    }

    /// The Search key or a tapped suggestion: the complete results, with kosher versions of hidden songs.
    func submit() {
        guard !query.isEmpty, !submitted else { return }
        submitted = true; waiting = true
        let g = gen, q = query
        RecentSearches.shared.add(q)
        Task {
            await everything(q, nil, g)
            guard g == gen else { return }
            waiting = false
            await findVideos(g)
            await prepareTop(g)
            await findAlbums(g)
            await findVersions(g)
        }
    }

    func setFilter(_ f: SearchFilter) {
        filter = f
        let type: String
        switch f { case .all: return; case .songs: type = "song"; case .artists: type = "artist"; case .albums: type = "album" }
        let g = gen, q = query
        Task {
            let r = await fetch(type, q)
            guard g == gen, let r else { return }
            hits = merged(hits, ranked(allowed(r) + indexed(q, type == "album" ? 60 : 12), KosherWhitelist.normalize(q)))
        }
    }
    func show(_ h: SearchHit) -> Bool {
        switch (filter, h) { case (.all, _), (.songs, .song), (.artists, .artist), (.albums, .album): true; default: false }
    }
    /// The kosher rules or switches changed: drop what's no longer allowed.
    func refilter() { hits = hits.filter(ok); versions = versions.map { Section(title: $0.title, songs: $0.songs.filter(k.ok)) }; suggestions = [] }
    /// New rules or switches: drops what's no longer allowed, and brings in what has just become allowed.
    func recheck() {
        refilter()
        guard !query.isEmpty else { return }
        let g = gen, q = query
        Task {
            async let a = fetch("", q)
            async let b = fetch("song", q)
            let full = await [a, b]
            guard g == gen else { return }
            let got = full.compactMap { $0 }.flatMap(allowed)
            hits = merged(hits, ranked(got + indexed(q), KosherWhitelist.normalize(q)))
            _ = await findKosher(q, got, g)
        }
    }

    // MARK: Albums YouTube's search leaves out
    /// From Shir's own list of every kosher singer's albums: at once, and also when YouTube ranks them too low to show.
    private func indexed(_ q: String, _ n: Int = 12) -> [SearchHit] {
        let up = Uploads.shared.find(q)
        return ((up.songs.map(SearchHit.song) + up.albums.map(SearchHit.album) + up.artists.map(SearchHit.artist)).filter(ok)) + AlbumIndex.shared.find(q, n, k.ok).map(SearchHit.album)
    }
    /// Also looks through everything the likeliest singers have out, for albums newer than that list.
    private func findAlbums(_ g: Int) async {
        let q = query, t = AlbumIndex.words(q)
        guard g == gen, t.joined().count >= 4 else { return }
        // A singer's name: his page has it all.
        if hits.contains(where: { if case let .artist(a) = $0 { AlbumIndex.words(a.name) == t } else { false } }) { return }
        let songs = hits.compactMap { h -> Track? in if case let .song(s) = h { s } else { nil } }, albums = hits.compactMap { h -> AlbumItem? in if case let .album(a) = h { a } else { nil } }
        let who = AlbumIndex.likely(songs, albums, q, 3).filter { k.ok(ArtistItem(id: $0.id, name: $0.name, thumb: "")) }
        let found = await AlbumIndex.discographies(q, who, k.ok)
        guard g == gen, !found.isEmpty else { return }
        let have = Set(hits.map(\.id)), new = found.map(SearchHit.album).filter { !have.contains($0.id) }
        guard !new.isEmpty else { return }
        // Next to the albums already shown, so they aren't lost under a long list of songs.
        let at = (hits.lastIndex { if case let .album(a) = $0 { (AlbumIndex.rank(a, q) ?? 9) < 2 } else { false } }).map { $0 + 1 } ?? hits.count
        hits = merged(Array(hits[..<at]) + new, Array(hits[at...]))
    }

    /// Songs a singer only has as a video on his own channel ("Roof Over My Head" by Zusha): YouTube's usual search leaves them
    /// out. Only what fits every typed word, and only when the song itself isn't there.
    private func findVideos(_ g: Int) async {
        let q = query, qn = KosherWhitelist.normalize(q)
        guard g == gen, qn.count >= 3, let r = await fetch("video", q), g == gen else { return }
        func name(_ t: Track) -> String { SpotifyData.parts(t.asSong.title).name }
        let who = { (t: Track) in Set(t.artists.map { KosherWhitelist.normalize($0.name) }) }
        var have = hits.compactMap { h -> (String, Set<String>)? in if case let .song(t) = h { (name(t), who(t)) } else { nil } }
        var new: [SearchHit] = []
        // They play as songs; Switch to video is in the player.
        for t in r.songs.filter({ $0.videoType == "video" }).map(\.asSong) where new.count < 3 && k.ok(t) && matches(.song(t), qn) {
            let n = name(t), w = who(t)
            guard !have.contains(where: { $0.0 == n && !$0.1.isDisjoint(with: w) }) else { continue }
            have.append((n, w)); new.append(.song(t))
        }
        guard !new.isEmpty else { return }
        // After everything that fits what's typed, before what's only related.
        let at = hits.firstIndex { !matches($0, qn) } ?? hits.count
        hits = merged(Array(hits[..<at]) + new, Array(hits[at...]))
    }

    // MARK: Building the list
    private func ok(_ h: SearchHit) -> Bool { switch h { case let .artist(a): k.ok(a); case let .song(t): k.ok(t); case let .album(a): k.ok(a) } }
    private func allowed(_ r: Suggest) -> [SearchHit] {
        (r.artists.map(SearchHit.artist) + r.songs.map { SearchHit.song($0.isAudioUpload ? $0.asSong : $0) } + r.albums.map(SearchHit.album)).filter(ok)
    }
    /// Adds `more` under `list` without moving what's already there. The same song twice (song + video) shows once.
    private func merged(_ list: [SearchHit], _ more: [SearchHit]) -> [SearchHit] {
        var out: [SearchHit] = [], at: [String: Int] = [:], names = Set<String>()
        for h in list + more {
            if let i = at[h.id] {
                // Suggestions come without the length; the full search has it.
                if case let .song(old) = out[i], case let .song(new) = h, old.duration == 0, new.duration > 0 { out[i] = h }
                continue
            }
            // A singer who was added here and also has a YouTube page: one of them, YouTube's.
            if case let .artist(a) = h, Uploads.isUpload(artist: a.id), (list + more).contains(where: { if case let .artist(b) = $0 { b.id != a.id && KosherWhitelist.normalize(b.name) == KosherWhitelist.normalize(a.name) } else { false } }) { continue }
            if case .song = h { guard names.insert(words(h).joined(separator: " ")).inserted else { continue } }
            at[h.id] = out.count; out.append(h)
        }
        return out
    }
    private func ranked(_ list: [SearchHit], _ qn: String) -> [SearchHit] {
        func score(_ h: SearchHit) -> Int {
            let m = matches(h, qn)
            switch h {
            case let .artist(a):
                let n = KosherWhitelist.normalize(a.name)
                return n == qn ? 0 : n.hasPrefix(qn) ? 1 : m ? 2 : 5
            case .song: return m ? 3 : 6
            // An album you typed the name of comes before songs that only share the words.
            case let .album(a): return a.kind != "Single" && (AlbumIndex.rank(a, query) ?? 9) < 2 ? 2 : m ? 4 : 7
            }
        }
        return list.enumerated().map { ($0.offset, score($0.element), $0.element) }
            .sorted { ($0.1, $0.0) < ($1.1, $1.0) }.map(\.2)
    }
    private var wordCache: [String: [String]] = [:]
    private func words(_ h: SearchHit) -> [String] {
        if let w = wordCache[h.id] { return w }
        if wordCache.count > 6000 { wordCache = [:] }
        let w = KosherWhitelist.normalize(h.text).split(separator: " ").map(String.init)
        wordCache[h.id] = w
        return w
    }
    /// Every typed word starts some word of the title or artist.
    private func matches(_ h: SearchHit, _ qn: String) -> Bool {
        let w = words(h)
        return !qn.isEmpty && qn.split(separator: " ").allSatisfy { t in w.contains { $0.hasPrefix(t) } }
    }
    /// Your own music and what you opened from search before: shown before any network answer.
    private func localHits(_ q: String) -> [SearchHit] {
        let qn = KosherWhitelist.normalize(q)
        guard qn.count >= 2 else { return [] }
        let lib = Library.shared
        let seen = RecentSearches.shared.items.compactMap { r -> SearchHit? in
            switch r.kind {
            case .artist: return .artist(ArtistItem(id: r.id, name: r.title, thumb: r.thumb))
            case .song: return r.track.map(SearchHit.song)
            default: return nil
            }
        }
        let artists = seen.filter { if case .artist = $0 { true } else { false } } + lib.followed.map(SearchHit.artist)
        let songs = seen.filter { if case .song = $0 { true } else { false } }
            + (lib.recent + lib.liked + lib.downloads + lib.playlists.flatMap(\.tracks)).map(SearchHit.song)
        func pick(_ list: [SearchHit], _ n: Int) -> [SearchHit] {
            var out: [SearchHit] = [], ids = Set<String>()
            for h in list where out.count < n && matches(h, qn) && ids.insert(h.id).inserted && ok(h) { out.append(h) }
            return out
        }
        return pick(artists, 2) + pick(songs, 2)
    }
    /// Up to five completions: kosher artist names first, then YouTube's own ones that name an allowed artist.
    private func texts(_ names: [String], _ yt: [String]) -> [String] {
        var out: [String] = [], seen = Set<String>()
        func add(_ s: String) { if out.count < 5, seen.insert(KosherWhitelist.normalize(s)).inserted { out.append(s.lowercased()) } }
        names.prefix(yt.isEmpty ? 5 : 3).forEach(add)
        yt.filter(namesAllowedArtist).forEach(add)
        names.forEach(add)
        return out
    }
    private func namesAllowedArtist(_ s: String) -> Bool {
        let w = KosherWhitelist.normalize(s).split(separator: " ")
        guard k.whitelist.enabled else { return true }
        guard w.count > 1 else { return k.whitelist.allowsArtistName(s) }
        for n in 2...max(2, min(4, w.count)) {
            for i in 0...(w.count - n) where n <= w.count { if k.whitelist.allowsArtistName(w[i ..< i + n].joined(separator: " ")) { return true } }
            if n == w.count { break }
        }
        return false
    }

    // MARK: Fetching (answers are kept 10 minutes, so deleting a letter is instant)
    private var answers: [String: (Date, Suggest)] = [:]
    private var inflight: [String: Task<Suggest?, Never>] = [:]
    private func key(_ kind: String, _ q: String) -> String { kind + "|" + q.lowercased() }
    private func cached(_ kind: String, _ q: String) -> Suggest? {
        answers[key(kind, q)].flatMap { Date().timeIntervalSince($0.0) < 600 ? $0.1 : nil }
    }
    /// `kind`: "suggest", "" (everything) or a search type (song, artist, album).
    private func fetch(_ kind: String, _ q: String) async -> Suggest? {
        if let c = cached(kind, q) { return c }
        let key = key(kind, q)
        if let t = inflight[key] { return await t.value }
        let t = Task { () -> Suggest? in
            if kind == "suggest" { return try? await Backend.shared.call("suggest", [q], as: Suggest.self) }
            guard let r = try? await Backend.shared.search(q, kind.isEmpty ? nil : kind) else { return nil }
            return Suggest(songs: r.songs, albums: r.albums, artists: r.artists)
        }
        inflight[key] = t
        let r = await t.value
        inflight[key] = nil
        if let r { if answers.count > 200 { answers = [:] }; answers[key] = (Date(), r) }
        return r
    }
    /// Gets the first songs ready to play, only once you've stopped on these results.
    private func prepareTop(_ g: Int) async {
        try? await Task.sleep(nanoseconds: 400_000_000)
        guard g == gen else { return }
        Backend.shared.prepare(Array(hits.compactMap { if case let .song(t) = $0 { t } else { nil } }.prefix(4)))
    }
    /// Kosher versions (covers) of songs the filter hid. Several searches, so only for finished searches.
    private func findVersions(_ g: Int) async {
        let q = query, qn = KosherWhitelist.normalize(q)
        async let a = fetch("", q)
        async let b = fetch("song", q)
        let raw = await [a, b].compactMap { $0 }.flatMap(\.songs)
        guard g == gen else { return }
        let kept = raw.filter(k.ok)
        if kept.isEmpty && raw.contains(where: { $0.artists.contains { KosherWhitelist.normalize($0.name) == qn } }) { return }   // a hidden artist
        let secs = await KosherSearch.enrich(
            query: q, unfiltered: [KosherSearchSection(title: "Songs", songs: raw.map(Kosher.ks))],
            filtered: kept.isEmpty ? [] : [KosherSearchSection(title: "Songs", songs: kept.map(Kosher.ks))],
            whitelist: k.whitelist, quickPicks: hits.isEmpty ? k.home?.quickPicks ?? [] : []) { v in
                (await self.fetch("song", v)?.songs ?? []).map(Kosher.ks)
            }
        guard g == gen else { return }
        let shown = Set(hits.map(\.id))
        versions = secs.filter { $0.title != "Songs" }.map { Section(title: $0.title, songs: $0.songs.map(Kosher.track).filter { k.ok($0) && !shown.contains("s:" + $0.id) }) }
            .filter { !$0.songs.isEmpty }
    }
}

// MARK: - Screen

struct SearchView: View {
    @ObservedObject var k = Kosher.shared
    @ObservedObject var th = Theme.shared
    @ObservedObject var recent = RecentSearches.shared
    @ObservedObject var lib = Library.shared
    @StateObject private var m = SearchModel()
    @LabState private var q = ""
    @LabState private var searchMode = false
    @FocusState private var focused: Bool
    var spotify: Bool { th.style == .spotify }
    var am: Bool { th.style == .appleMusic }
    /// Apple Music theme: search Shir (YouTube Music, kosher-filtered) or only your own library.
    @LabState private var inLibrary = false
    var active: Bool { searchMode || focused || !q.isEmpty }
    /// Results stay in a comfortable column on wide screens, like Spotify.
    let column: CGFloat = 672

    var body: some View {
        GeometryReader { g in
            // Room for the side pill where there's no system column beside the page.
            let side: CGFloat = spotify && g.size.width >= 450 && g.safeAreaInsets.trailing < 40 ? max(0, 80 - max(0, (g.size.width - column) / 2)) : 0
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if am {
                        if !q.isEmpty { if inLibrary { libraryResults } else { results } }
                        else if active { amRecent.padding(.top, 8) }
                        else { AMBrowseTiles().padding(.top, 4) }
                    }
                    else if !q.isEmpty { results }
                    else if active || !spotify { recentList.padding(.top, 8) }
                    else { SpotifyBrowse() }
                }
                .frame(maxWidth: active ? column : .infinity).frame(maxWidth: .infinity)
                .padding(.trailing, side).padding(.top, 6).padding(.bottom, 90).id("top")
            }
            .modifier(ToTop(tab: .search))
            .scrollDismissesKeyboard(.immediately)
            .safeAreaInset(edge: .top, spacing: 0) {
                if spotify { header(top: max(12, 28 - g.safeAreaInsets.top)).padding(.trailing, side) }
                else if am { amHeader }
            }
        }
        .background(th.surface)
        .navigationTitle("Search")
        .modifier(SystemSearch(on: !spotify && !am, q: $q) { submit() })
        .animation(.spring(response: 0.32, dampingFraction: 0.9), value: active)
        .onChange(of: focused) { _, f in if f { searchMode = true } }
        .onChange(of: q) { _, v in m.update(v); if !v.isEmpty { k.freshen() } }
        .onAppear { UserDefaults.standard.removeObject(forKey: "lastSearch") }     // older versions kept it: Shir opens with an empty search
        .onChange(of: k.rulesVersion) { _, _ in m.recheck() }
        .onChange(of: k.femaleMusic) { _, _ in m.recheck() }
        .onChange(of: k.filterEnabled) { _, _ in m.recheck() }
    }

    // MARK: Apple Music theme

    /// "Search", the field, and while searching: a close button and Shir | Library.
    var amHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !active { Text("Search").font(.system(size: 34, weight: .bold)).foregroundStyle(.white).transition(.opacity) }
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.body.weight(.medium)).foregroundStyle(.secondary)
                    TextField("", text: $q, prompt: Text(inLibrary ? "Your Library" : "Artists, Songs, Albums & More").foregroundStyle(Color.white.opacity(0.45)))
                        .focused($focused).submitLabel(.search).onSubmit { if !inLibrary { submit() } else { focused = false } }
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    if !q.isEmpty {
                        Button { q = ""; focused = true } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(Press())
                    }
                }
                .font(.system(size: 17)).foregroundStyle(.white)
                .padding(.horizontal, 14).frame(height: 46)
                .background(Color(white: 0.13), in: Capsule())
                .contentShape(Capsule())
                .onTapGesture { focused = true }
                if active {
                    Button { cancel() } label: {
                        Image(systemName: "xmark").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 46, height: 46).modifier(Glass(shape: Circle()))
                    }.buttonStyle(Press()).accessibilityLabel("Cancel").transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            if active {
                Picker("Search in", selection: $inLibrary) {
                    Text("Shir").tag(false)
                    Text("Library").tag(true)
                }.pickerStyle(.segmented)
                if !q.isEmpty && !inLibrary {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(SearchFilter.allCases, id: \.self) { f in
                                Button { m.setFilter(f) } label: {
                                    Text(f == .all ? "Top Results" : f.rawValue).font(.subheadline.weight(.semibold))
                                        .foregroundStyle(m.filter == f ? Color.black : Color.white)
                                        .padding(.horizontal, 14).frame(height: 32)
                                        .background(m.filter == f ? Color.white : Color(white: 0.17), in: Capsule())
                                }.buttonStyle(Press())
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16).padding(.top, active ? 8 : 12).padding(.bottom, 12)
        .frame(maxWidth: column + 32).frame(maxWidth: .infinity)
        .background(amInk.ignoresSafeArea(edges: .top))
    }

    /// "Recently Searched" with Clear, like the Music app.
    @ViewBuilder var amRecent: some View {
        if !recent.items.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Recently Searched").font(.title3.bold())
                    Spacer()
                    Button("Clear") { withAnimation { recent.clear() } }.font(.body).foregroundStyle(amAccent)
                }.padding(.bottom, 8)
                Divider()
                ForEach(recent.items) { r in
                    HStack(spacing: 14) {
                        Group {
                            if r.kind == .query { Image(systemName: "magnifyingglass").font(.system(size: 20)).foregroundStyle(.secondary).frame(width: 56, height: 56) }
                            else { Artwork(url: r.thumb, size: 56, round: r.kind == .artist) }
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(r.title).font(.body).foregroundStyle(.white).lineLimit(1)
                            if !r.subtitle.isEmpty { Text(r.subtitle.replacingOccurrences(of: " • ", with: " · ")).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                        }
                        Spacer(minLength: 8)
                        if r.kind == .artist || r.kind == .album { Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary) }
                    }
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                    .onTapGesture { openRecent(r) }
                    .contextMenu { Button(role: .destructive) { withAnimation { recent.remove(r) } } label: { Label("Remove", systemImage: "trash") } }
                    Divider().padding(.leading, 70)
                }
            }.padding(.horizontal, 16)
        }
    }

    /// Search in your own library: songs you've favourited, downloaded, played or put in playlists, your playlists,
    /// downloaded albums and the artists you follow.
    @ViewBuilder var libraryResults: some View {
        let (songs, lists, albums, artists) = libraryMatches()
        if songs.isEmpty && lists.isEmpty && albums.isEmpty && artists.isEmpty {
            Text("Nothing in your library matches \"\(q)\"").foregroundStyle(.secondary).padding(16)
        }
        ForEach(lists) { p in
            NavigationLink(value: Route.playlist(p.id)) {
                HStack(spacing: 12) {
                    Group {
                        if let a = p.tracks.first?.art { Artwork(url: a, size: 48) }
                        else { RoundedRectangle(cornerRadius: 6).fill(amCard).frame(width: 48, height: 48).overlay(Image(systemName: "music.note.list").foregroundStyle(.secondary)) }
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(p.name).font(.system(size: 16)).foregroundStyle(.white).lineLimit(1)
                        Text("Playlist · \(p.tracks.count) songs").font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                    Spacer()
                }.padding(.horizontal, 16).frame(height: 63).contentShape(Rectangle())
            }.buttonStyle(Press()).holdPlaylist(p).simultaneousGesture(TapGesture().onEnded { focused = false })
        }
        ForEach(artists) { a in SearchHitRow(h: .artist(a)) { focused = false } }
        ForEach(albums) { a in SearchHitRow(h: .album(a)) { focused = false } }
        ForEach(songs) { t in SearchHitRow(h: .song(t)) { focused = false } }
    }

    func libraryMatches() -> ([Track], [Playlist], [AlbumItem], [ArtistItem]) {
        let words = KosherWhitelist.normalize(q).split(separator: " ").map(String.init)
        func fits(_ text: String) -> Bool { let n = KosherWhitelist.normalize(text); return words.allSatisfy { n.contains($0) } }
        var seen = Set<String>(), seenAlbums = Set<String>()
        let songs = (lib.liked + lib.downloads + lib.playlists.flatMap(\.tracks) + lib.recent)
            .filter { fits($0.title + " " + $0.artistLine + " " + ($0.album?.name ?? "")) && seen.insert($0.id).inserted }
        let albums = (lib.albums + lib.partAlbums.map(\.album))
            .filter { fits($0.title + " " + $0.artists.map(\.name).joined(separator: " ")) && seenAlbums.insert($0.id).inserted }
        return (songs, lib.playlists.filter { fits($0.name) }, albums, lib.followed.filter { fits($0.name) })
    }

    // The search box stays at the top while the results scroll under it.
    func header(top: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if !active {
                HStack(spacing: 12) { SpProfileDot(); Text("Search").font(.system(size: 28, weight: .bold)) }.transition(.opacity)
            }
            HStack(spacing: 8) {
                HStack(spacing: 10) {
                    if !active { Image(systemName: "magnifyingglass").font(.title3.weight(.semibold)) }
                    TextField("", text: $q, prompt: Text("What do you want to listen to?").foregroundStyle(active ? Color.white.opacity(0.55) : Color.black.opacity(0.6)))
                        .focused($focused).submitLabel(.search).onSubmit(submit)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    if !q.isEmpty {
                        Button { q = ""; focused = true } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 18)).foregroundStyle(.white.opacity(0.75)).frame(width: 32, height: 40).contentShape(Rectangle())
                        }.buttonStyle(Press())
                    }
                }
                .font(.system(size: 16)).foregroundStyle(active ? .white : .black)
                .padding(.leading, 14).padding(.trailing, q.isEmpty ? 14 : 6).frame(height: active ? 42 : 48)
                .background(active ? Color(white: 0.19) : .white, in: RoundedRectangle(cornerRadius: active ? 21 : 8, style: .continuous))
                .contentShape(Rectangle())
                .onTapGesture { focused = true }
                if active {
                    Button { cancel() } label: {
                        Text("Cancel").font(.system(size: 14, weight: .medium)).foregroundStyle(.white).padding(.horizontal, 13).frame(height: 42)
                            .modifier(Glass(shape: Capsule()))
                    }
                    .buttonStyle(Press())
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            if !q.isEmpty {
                HStack(spacing: 8) {
                    ForEach(SearchFilter.allCases, id: \.self) { f in
                        Button { m.setFilter(f) } label: { SpChipLabel(text: f.rawValue, on: m.filter == f) }.buttonStyle(Press())
                    }
                }
            }
        }
        .modifier(HeaderEdge(on: !active)).padding(.top, top).padding(.bottom, 12)
        .frame(maxWidth: active ? column : .infinity, alignment: .leading).frame(maxWidth: .infinity)
        .background(th.surface.ignoresSafeArea(edges: .top))
    }

    @ViewBuilder var results: some View {
        if !m.submitted && m.filter == .all {
            ForEach(m.hits.isEmpty ? m.suggestions : Array(m.suggestions.prefix(2)), id: \.self) { s in
                SuggestionRow(text: s, typed: m.query, pick: { q = s; m.update(s); submit() }, fill: { q = s; focused = true })
            }
            if !m.suggestions.isEmpty { Color.clear.frame(height: 10) }
        }
        ForEach(m.hits.filter(m.show)) { h in SearchHitRow(h: h) { focused = false } }
        ForEach(Array(m.versions.enumerated()), id: \.offset) { _, s in
            if !s.songs.isEmpty && (m.filter == .all || m.filter == .songs) {
                Text(s.title).font(.system(size: 18, weight: .bold)).padding(.horizontal, 16).padding(.top, 20).padding(.bottom, 6)
                ForEach(s.songs) { t in SearchHitRow(h: .song(t)) { focused = false } }
            }
        }
        if m.hits.isEmpty && m.versions.isEmpty {
            if m.waiting { if m.suggestions.isEmpty || m.submitted { ProgressView().frame(maxWidth: .infinity).padding(.top, 30) } }
            else { Text("No kosher results for \"\(m.query)\"").foregroundStyle(.secondary).padding(16) }
        }
    }

    func submit() { k.freshen(); m.update(q); m.submit(); focused = false }
    func cancel() { q = ""; m.update(""); focused = false; searchMode = false }

    @ViewBuilder var recentList: some View {
        if !recent.items.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Recent searches").font(.system(size: 22, weight: .bold)).padding(.bottom, 10)
                ForEach(recent.items) { r in
                    HStack(spacing: 12) {
                        Group {
                            if r.kind == .query { Image(systemName: "magnifyingglass").font(.system(size: 20)).foregroundStyle(.secondary).frame(width: 48, height: 48) }
                            else { Artwork(url: r.thumb, size: 48, round: r.kind == .artist) }
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(r.title).font(.system(size: 16)).lineLimit(1)
                            if !r.subtitle.isEmpty { Text(r.subtitle).font(.system(size: 14)).foregroundStyle(.secondary).lineLimit(1) }
                        }
                        Spacer(minLength: 8)
                        if r.kind == .song, let t = r.track { LikeButton(t: t) }
                        Button { withAnimation { recent.remove(r) } } label: { Image(systemName: "xmark").font(.system(size: 17)).foregroundStyle(.secondary).frame(width: 40, height: 40) }.buttonStyle(Press())
                    }
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                    .onTapGesture { openRecent(r) }
                }
                Button("Clear recent searches") { withAnimation { recent.clear() } }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 18).frame(height: 38).overlay(Capsule().stroke(.secondary, lineWidth: 1))
                    .buttonStyle(Press()).frame(maxWidth: .infinity).padding(.top, 14)
            }.padding(.horizontal, 16)
        }
    }
    func openRecent(_ r: RecentItem) {
        switch r.kind {
        case .song: recent.add(r); if let t = r.track { if t.videoType == "video" { Player.shared.watch(t) } else { Player.shared.play(t) } }
        case .artist: recent.add(r); focused = false; Nav.shared.open(.artist(r.id, r.title))
        case .album: recent.add(r); focused = false; Nav.shared.open(.album(r.id))
        case .query: q = r.title; submit()
        }
    }
}

/// The search box lines up with the browse tiles, and with the results column while searching.
struct HeaderEdge: ViewModifier {
    let on: Bool
    @Environment(\.pageEdge) private var edge
    func body(content: Content) -> some View { content.padding(.horizontal, on ? edge : 16) }
}

// MARK: - Rows

/// A completion: tap to search it, or the arrow to put it in the box and keep typing.
struct SuggestionRow: View {
    let text: String, typed: String
    let pick: () -> Void, fill: () -> Void
    /// The part you typed is grey, the rest white.
    var label: AttributedString {
        var a = AttributedString(text)
        a.foregroundColor = .white
        if let r = a.range(of: typed, options: [.caseInsensitive, .anchored]) { a[r].foregroundColor = Color(white: 0.6) }
        return a
    }
    var body: some View {
        HStack(spacing: 0) {
            Button(action: pick) {
                HStack(spacing: 16) {
                    Image(systemName: "magnifyingglass").font(.system(size: 17)).frame(width: 34)
                    Text(label).font(.system(size: 16)).lineLimit(1)
                    Spacer(minLength: 8)
                }.frame(height: 42).contentShape(Rectangle())
            }.buttonStyle(Press())
            Button(action: fill) { Image(systemName: "arrow.up.left").font(.system(size: 16)).frame(width: 44, height: 42).contentShape(Rectangle()) }.buttonStyle(Press())
        }
        .foregroundStyle(.white).padding(.leading, 14).padding(.trailing, 10)
    }
}

struct LikeButton: View {
    let t: Track
    @ObservedObject var lib = Library.shared
    var body: some View {
        let on = lib.isLiked(t)
        Button { lib.toggleLike(t) } label: {
            Image(systemName: on ? "checkmark.circle.fill" : "plus.circle").font(.system(size: 21)).contentTransition(.symbolEffect(.replace))
                .foregroundStyle(on ? AnyShapeStyle(spGreen) : AnyShapeStyle(.secondary)).frame(width: 40, height: 44).contentShape(Rectangle())
        }.buttonStyle(Press())
    }
}

struct SearchHitRow: View {
    let h: SearchHit
    let opened: () -> Void     // hides the keyboard
    @ObservedObject var now = NowID.shared
    var body: some View {
        HStack(spacing: 0) {
            Button(action: open) {
                HStack(spacing: 12) {
                    Artwork(url: art, size: 48, round: round)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.system(size: 16)).foregroundStyle(playing ? Theme.shared.accent : .white).lineLimit(1)
                        Text(subtitle).font(.system(size: 13)).foregroundStyle(spGray).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                }.contentShape(Rectangle())
            }.buttonStyle(Press())
            if case let .song(t) = h {
                Menu { TrackMenu(t: t) } label: { Image(systemName: "ellipsis").font(.system(size: 16)).foregroundStyle(.secondary).frame(width: 40, height: 44).contentShape(Rectangle()) }
                if Theme.shared.style != .appleMusic { LikeButton(t: t) }
            }
        }
        .padding(.leading, 16).padding(.trailing, 10).frame(height: 63)
    }
    var playing: Bool { if case let .song(t) = h { now.playing(t.id) } else { false } }
    var round: Bool { if case .artist = h { true } else { false } }
    var art: String { switch h { case let .artist(a): a.thumb; case let .song(t): t.art; case let .album(a): a.thumb } }
    var title: String { switch h { case let .artist(a): a.name; case let .song(t): t.title; case let .album(a): a.title } }
    var subtitle: String {
        switch h {
        case .artist: "Artist"
        case let .song(t): (t.videoType == "video" ? "Video • " : "Song • ") + t.artistLine
        case let .album(a): [a.kind ?? "Album", a.artists.map(\.name).joined(separator: ", "), a.year ?? ""].filter { !$0.isEmpty }.joined(separator: " • ")
        }
    }
    func open() {
        opened()
        switch h {
        case let .song(t): RecentSearches.shared.add(.song(t)); if t.videoType == "video" { Player.shared.watch(t) } else { Player.shared.play(t) }     // similar kosher songs follow
        case let .artist(a): RecentSearches.shared.add(.artist(a.id, a.name, a.thumb)); Hints.note(a); Nav.shared.open(.artist(a.id, a.name))
        case let .album(a): RecentSearches.shared.add(.album(a)); Hints.note(a); Nav.shared.open(.album(a.id))
        }
    }
}

extension Track {
    /// An upload that is only the song with a still picture ("Official Audio").
    var isAudioUpload: Bool { videoType == "video" && title.range(of: #"\b(official audio|audio only|audio)\b|אודיו"#, options: [.regularExpression, .caseInsensitive]) != nil }
    /// A video as the song it is: just its sound, and "Zusha - Roof Over My Head (Official Audio)" as "Roof Over My Head".
    var asSong: Track {
        guard videoType == "video" else { return self }
        var t = self, x = title
        for a in artists where !a.name.isEmpty { if let c = x.range(of: "^" + NSRegularExpression.escapedPattern(for: a.name) + #"\s+[-–|]\s+"#, options: [.regularExpression, .caseInsensitive]) { x.removeSubrange(c) } }
        x = x.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*(official|audio|video|lyric|אודיו|קליפ|רשמי)[^\)\]]*[\)\]]"#, with: "", options: [.regularExpression, .caseInsensitive]).trimmingCharacters(in: .whitespaces)
        if !x.isEmpty { t.title = x }
        t.videoType = "sound"; return t
    }
}
