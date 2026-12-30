import SwiftUI
import ShirKosher

// MARK: - Your own listening history, kept on the phone

/// One play: a song that ran 30 s (or half its length), or one turned off before that (a skip).
struct PlayEvent: Codable {
    var t: Track
    var at: Double          // seconds since 1970
    var skip = false
}

/// Every play, on the phone (the same plays PlayLog sends to your account), so mixes can be made from them
/// straight away and offline. The first time you're signed in, plays already saved to your account are read back.
@MainActor final class PlayHistory {
    static let shared = PlayHistory()
    /// Everything there is to go on: what you played in Shir, and what was brought over from Spotify.
    var events: [PlayEvent] { old.isEmpty ? own : old + own }
    private var own: [PlayEvent] = []
    // From Spotify: written once, not with every song you play.
    private var old: [PlayEvent] = []
    private let oldFile = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("spotifyPlays.json")
    /// Each song once, then the plays: song number and time.
    private struct Old: Codable { var songs: [Track]; var plays: [[Double]] }
    func setImported(_ l: [PlayEvent]) {
        // Joined with what an earlier file brought: the same play (song and minute) counts once.
        var seen = Set<String>()
        let l = Array((l + old).filter { seen.insert($0.t.id + "@" + String(Int($0.at) / 60)).inserted }.sorted { $0.at < $1.at }.suffix(20_000))
        old = l
        var at: [String: Int] = [:], o = Old(songs: [], plays: [])
        for e in l { if at[e.t.id] == nil { at[e.t.id] = o.songs.count; o.songs.append(e.t) }; o.plays.append([Double(at[e.t.id]!), e.at]) }
        if let d = try? JSONEncoder().encode(o) { try? d.write(to: oldFile, options: .atomic) }
    }
    private let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("playHistory.json")
    private var saving: Task<Void, Never>?

    init() { reload() }
    func stopSaving() { saving?.cancel(); saving = nil }
    func reload() {
        own = []; old = []
        if let d = try? Data(contentsOf: file), let e = try? JSONDecoder().decode([PlayEvent].self, from: d) { own = e }
        if let d = try? Data(contentsOf: oldFile), let o = try? JSONDecoder().decode(Old.self, from: d) {
            old = o.plays.compactMap { p in p.count == 2 && o.songs.indices.contains(Int(p[0])) ? PlayEvent(t: o.songs[Int(p[0])], at: p[1]) : nil }
        }
    }

    func add(_ t: Track, skip: Bool) {
        own.append(PlayEvent(t: t, at: Date().timeIntervalSince1970, skip: skip))
        if own.count > 6000 { own.removeFirst(own.count - 6000) }
        saveSoon()
        if !skip { Mixes.shared.played() }
    }

    private func saveSoon() {
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self, !Task.isCancelled, let d = try? JSONEncoder().encode(self.own) else { return }
            try? d.write(to: self.file, options: .atomic)
        }
    }

    /// Reads back the plays saved to your account (users/{uid}/plays), once per account.
    func backfill() async {
        guard let uid = Account.shared.uid, !UserDefaults.standard.bool(forKey: "playHistoryFrom-" + uid),
              let token = try? await Account.shared.token() else { return }
        let base = "https://firestore.googleapis.com/v1/projects/shir-project/databases/(default)/documents/users/\(uid)/plays"
        let iso = ISO8601DateFormatter(), isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func str(_ f: [String: Any], _ k: String) -> String { (f[k] as? [String: Any])?["stringValue"] as? String ?? "" }
        func list(_ f: [String: Any], _ k: String) -> [String] {
            (((f[k] as? [String: Any])?["arrayValue"] as? [String: Any])?["values"] as? [[String: Any]] ?? []).compactMap { $0["stringValue"] as? String }
        }
        var got: [PlayEvent] = [], page: String? = nil
        for _ in 0..<20 {
            var c = URLComponents(string: base)!
            c.queryItems = [URLQueryItem(name: "pageSize", value: "300")] + (page.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? [])
            var r = URLRequest(url: c.url!); r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            guard let (d, resp) = try? await URLSession.shared.data(for: r) else { return }
            guard (resp as? HTTPURLResponse)?.statusCode == 200, let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
                Backend.shared.addLog("play history: HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)"); return
            }
            for doc in j["documents"] as? [[String: Any]] ?? [] {
                guard let f = doc["fields"] as? [String: Any] else { continue }
                let id = str(f, "songId"), when = (f["at"] as? [String: Any])?["timestampValue"] as? String ?? ""
                guard !id.isEmpty, let at = isoFrac.date(from: when) ?? iso.date(from: when) else { continue }
                let names = list(f, "artists"), ids = list(f, "artistIds")
                let artists = names.enumerated().map { ArtistRef(name: $1, id: ids.indices.contains($0) ? ids[$0] : "") }
                let albumId = str(f, "albumId")
                let len = Int((f["length"] as? [String: Any])?["integerValue"] as? String ?? "0") ?? 0
                got.append(PlayEvent(t: Track(id: id, title: str(f, "title"), artists: artists,
                                              album: albumId.isEmpty ? nil : AlbumRef(id: albumId, name: str(f, "album")),
                                              thumb: str(f, "art"), duration: len, videoType: nil), at: at.timeIntervalSince1970))
            }
            page = j["nextPageToken"] as? String
            if page == nil { break }
        }
        guard Account.shared.uid == uid else { return }
        // The same play on the phone and in the account counts once.
        var seen = Set(own.map { $0.t.id + "@" + String(Int($0.at) / 60) })
        let fresh = got.filter { seen.insert($0.t.id + "@" + String(Int($0.at) / 60)).inserted }
        own = (own + fresh).sorted { $0.at < $1.at }
        if own.count > 6000 { own.removeFirst(own.count - 6000) }
        UserDefaults.standard.set(true, forKey: "playHistoryFrom-" + uid)
        Backend.shared.addLog("play history: \(fresh.count) plays read back from your account")
        saveSoon()
    }
}

// MARK: - Personal mixes

/// A mix made for you from what you play.
struct PersonalMix: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var subtitle: String
    var songs: [Track]
    var hue: Double
    var color: Color { Color(hue: hue, saturation: 0.62, brightness: 0.72) }
}

/// Builds the mixes. Two kinds of signal go in:
/// - your own plays: how often and how lately (counts fade with time), what you skip, and at what time of day you play what;
/// - YouTube Music's own recommendations (the "radio" after a song), asked for your most-played songs. Songs several of
///   your favourites lead to rank highest, so a mix follows your taste rather than one song.
/// Artists you play in the same sittings are grouped into Daily Mixes, like Spotify's. Everything passes the kosher filter,
/// when the mix is made and again whenever it's shown (rules can change in between).
@MainActor final class Mixes: ObservableObject {
    static let shared = Mixes()
    @Published var all: [PersonalMix] = []
    private var builtAt: Double = 0, builtPlays = 0, builtBucket = ""
    private var building = false, newPlays = 0
    private var radio: [String: (at: Double, songs: [Track])] = [:]
    private let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("mixes.json")
    private struct Saved: Codable { var mixes: [PersonalMix]; var at: Double; var plays: Int; var bucket: String; var radio: [String: [Track]]; var radioAt: [String: Double] }

    init() { reload() }
    func reload() {
        all = []; builtAt = 0; builtPlays = 0; builtBucket = ""; radio = [:]; newPlays = 0
        if let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(Saved.self, from: d) {
            all = s.mixes; builtAt = s.at; builtPlays = s.plays; builtBucket = s.bucket
            for (k, v) in s.radio { radio[k] = (s.radioAt[k] ?? 0, v) }
        }
    }

    /// The mixes as shown now: kosher-checked again, and only those still worth a shelf.
    var shown: [PersonalMix] {
        let k = Kosher.shared
        _ = k.rulesVersion
        return all.compactMap { m in
            var m = m; m.songs = m.songs.filter(k.ok)
            return m.songs.count >= 4 ? m : nil
        }
    }
    func mix(_ id: String) -> PersonalMix? { shown.first { $0.id == id } }
    /// When the mixes were last made (seconds since 1970).
    var updatedAt: Double { builtAt }

    func played() { newPlays += 1; if newPlays >= 15 { newPlays = 0; refresh() } }

    /// Called when Home shows: rebuilds when there's enough new to go on (or the time of day moved on).
    func refreshIfNeeded() {
        let now = Date().timeIntervalSince1970
        let plays = PlayHistory.shared.events.count
        if all.isEmpty || now - builtAt > 6 * 3600 || plays - builtPlays >= 15 || Self.bucket(Date()).id != builtBucket { refresh() }
    }

    func refresh() {
        guard !building else { return }
        building = true
        Task {
            await PlayHistory.shared.backfill()
            try? await Task.sleep(nanoseconds: 1_500_000_000)    // let the home page load first
            let who = Account.shared.uid
            await self.build()
            self.building = false
            if who != Account.shared.uid { self.refresh() }
        }
    }

    // MARK: Building

    private struct Song {
        var t: Track
        var plays = 0, skips = 0
        var first = Double.infinity, last = 0.0
        var recent = 0.0, fade = 0.0     // play counts fading over 2 weeks / 2 months
        // when it was played (hour of day, weekday), with how much each play still counts
        var whens: [(hour: Double, day: Int, w: Double)] = []
    }
    private static func key(_ t: Track) -> String { KosherHomeFeed.songKey(Kosher.ks(t)) }
    private static func artistKey(_ a: ArtistRef) -> String { a.name.lowercased().filter { $0.isLetter || $0.isNumber } }

    private func build() async {
        let k = Kosher.shared, lib = Library.shared, mine = Account.shared.uid
        let now = Date().timeIntervalSince1970, day = 86400.0
        let events = PlayHistory.shared.events.sorted { $0.at < $1.at }
        let cal = Calendar.current

        // Per song (versions of one song, e.g. "(Live)", count together).
        var songs: [String: Song] = [:]
        for e in events {
            let key = Self.key(e.t)
            var s = songs[key] ?? Song(t: e.t)
            if e.skip { s.skips += 1; songs[key] = s; continue }
            let age = max(0, now - e.at) / day
            s.t = e.t; s.plays += 1; s.first = min(s.first, e.at); s.last = max(s.last, e.at)
            s.recent += exp(-age / 14); s.fade += exp(-age / 60)
            let d = Date(timeIntervalSince1970: e.at)
            s.whens.append((Double(cal.component(.hour, from: d)) + Double(cal.component(.minute, from: d)) / 60, cal.component(.weekday, from: d), exp(-age / 45)))
            songs[key] = s
        }
        // Songs you turn off more often than you let play are left out of everything.
        let liked = Set(lib.liked.map { Self.key($0) })
        func disliked(_ s: Song) -> Bool { s.skips >= 2 && s.skips > s.plays }
        let good = songs.filter { !disliked($0.value) && k.ok($0.value.t) }
        let everPlayed = Set(songs.keys)
        let skipped = Set(songs.filter { disliked($0.value) }.keys)
        let totalPlays = good.values.reduce(0) { $0 + $1.plays }
        guard totalPlays >= 5 else { all = []; save(now, events.count, ""); return }
        func boost(_ key: String) -> Double { liked.contains(key) ? 1.25 : 1 }

        var out: [PersonalMix] = []

        // On Repeat: what you've played most in the last month, the last two weeks counting most.
        let onRepeat = good.filter { $0.value.last > now - 30 * day && $0.value.recent >= 1.2 && $0.value.plays >= 2 }
            .sorted { $0.value.recent * boost($0.key) > $1.value.recent * boost($1.key) }.prefix(30).map { $0.value.t }
        if onRepeat.count >= 4 { out.append(PersonalMix(id: "repeat", title: "On Repeat", subtitle: "The songs you can't stop playing", songs: onRepeat, hue: 0.93)) }

        // Forgotten favourites: played a lot, then not for a while. "A while" grows with how long you've used Shir.
        let since = events.first?.at ?? now
        let gap = max(14 * day, min(60 * day, (now - since) / 3))
        let minPlays = totalPlays < 300 ? 2 : 3
        let forgotten = good.filter { $0.value.plays >= minPlays && $0.value.last < now - gap }
            .map { ($0.value.t, Double($0.value.plays) * boost($0.key) * (1 + log((now - $0.value.last) / gap)) * exp(-(now - $0.value.last) / (270 * day))) }
            .sorted { $0.1 > $1.1 }.prefix(30).map { $0.0 }
        if forgotten.count >= 4 { out.append(PersonalMix(id: "forgotten", title: "Forgotten Favourites", subtitle: "Songs you loved and haven't played in a while", songs: forgotten, hue: 0.08)) }

        // Right now: what you tend to play at this time of day (and on this day of the week).
        let b = Self.bucket(Date())
        let hourNow = Double(cal.component(.hour, from: Date())) + Double(cal.component(.minute, from: Date())) / 60
        let dayNow = cal.component(.weekday, from: Date())
        if totalPlays >= 40 {
            let scored = good.compactMap { e -> (Track, Double)? in
                let key = e.key, s = e.value
                var w = 0.0, total = 0.0
                for x in s.whens {
                    var dh = abs(x.hour - hourNow); dh = min(dh, 24 - dh)
                    w += x.w * exp(-dh * dh / 8) * (x.day == dayNow ? 1.6 : 1)
                    total += x.w
                }
                guard total > 0, w > 0.6 else { return nil }
                return (s.t, w * (w / total).squareRoot() * boost(key))
            }.sorted { $0.1 > $1.1 }.prefix(30).map { $0.0 }
            if scored.count >= 8 { out.append(PersonalMix(id: "now", title: b.title, subtitle: b.subtitle, songs: scored, hue: b.hue)) }
        }

        // Daily Mixes: artists you listen to in the same sittings, grouped.
        var affinity: [String: Double] = [:], artistName: [String: ArtistRef] = [:]
        for s in good.values {
            for (i, a) in s.t.artists.enumerated() where !a.name.isEmpty {
                let ak = Self.artistKey(a)
                affinity[ak, default: 0] += s.fade * (i == 0 ? 1 : 0.5)
                if artistName[ak] == nil || (artistName[ak]?.id.isEmpty ?? true) { artistName[ak] = a }
            }
        }
        // Sittings: plays with no more than 30 minutes between them.
        var sittings: [Set<String>] = [], cur = Set<String>(), lastAt = 0.0
        for e in events where !e.skip {
            if e.at - lastAt > 1800, !cur.isEmpty { sittings.append(cur); cur = [] }
            if let a = e.t.artists.first, !a.name.isEmpty { cur.insert(Self.artistKey(a)) }
            lastAt = e.at
        }
        if !cur.isEmpty { sittings.append(cur) }
        var together: [String: [String: Double]] = [:], inSittings: [String: Double] = [:]
        for s in sittings {
            for a in s { inSittings[a, default: 0] += 1 }
            for a in s { for b in s where a != b { together[a, default: [:]][b, default: 0] += 1 } }
        }
        func likeness(_ a: String, _ b: String) -> Double {
            (together[a]?[b] ?? 0) / max(1, (inSittings[a] ?? 0) * (inSittings[b] ?? 0)).squareRoot()
        }
        let topArtists = affinity.filter { $0.value >= 1.5 }.sorted { $0.value > $1.value }.map { $0.key }
        var used = Set<String>(), groups: [[String]] = []
        for a in topArtists where !used.contains(a) && groups.count < 4 {
            let mates = topArtists.filter { $0 != a && !used.contains($0) && likeness(a, $0) >= 0.2 }
                .sorted { likeness(a, $0) * log(2 + (affinity[$0] ?? 0)) > likeness(a, $1) * log(2 + (affinity[$1] ?? 0)) }.prefix(3)
            let g = [a] + mates
            g.forEach { used.insert($0) }
            groups.append(g)
        }

        // YouTube Music's radio for a song, kept a day.
        func radioFor(_ t: Track) async -> [Track] {
            if let r = radio[t.id], now - r.at < day { return r.songs }
            guard let l = try? await withTimeout(20, { try await Backend.shared.upNext(t.id) }) else { return radio[t.id]?.songs ?? [] }
            let songs = l.filter { $0.id != t.id && $0.videoType != "video" }
            radio[t.id] = (now, songs)
            return songs
        }
        /// New songs that several seeds lead to rank first; each seed counts as much as you play it.
        func recommend(_ seeds: [(Track, Double)], avoid: Set<String>, perArtist: Int, max n: Int, prefer: Set<String> = []) async -> [Track] {
            var score: [String: Double] = [:], track: [String: Track] = [:]
            for (seed, w) in seeds {
                for (pos, t) in await radioFor(seed).enumerated() {
                    let key = Self.key(t)
                    guard !avoid.contains(key), !skipped.contains(key), k.ok(t) else { continue }
                    let inGroup = t.artists.contains { prefer.contains(Self.artistKey($0)) }
                    score[key, default: 0] += w / (1 + Double(pos) * 0.08) * (inGroup ? 1.3 : 1)
                    if track[key] == nil { track[key] = t }
                }
            }
            var per: [String: Int] = [:], picked: [Track] = []
            for (key, _) in score.sorted(by: { $0.value > $1.value }) {
                guard let t = track[key] else { continue }
                let a = t.artists.first.map(Self.artistKey) ?? ""
                if per[a, default: 0] >= perArtist { continue }
                per[a, default: 0] += 1; picked.append(t)
                if picked.count == n { break }
            }
            return picked
        }

        var shownNew = Set<String>()
        for (n, g) in groups.enumerated() {
            let members = Set(g)
            let mine = good.filter { s in s.value.t.artists.first.map { members.contains(Self.artistKey($0)) } ?? false }
                .sorted { $0.value.fade * boost($0.key) > $1.value.fade * boost($1.key) }
            let favourites = Array(mine.prefix(14).map { $0.value.t }).shuffled()
            let seeds = mine.prefix(3).map { ($0.value.t, $0.value.fade) }
            let fresh = await recommend(seeds, avoid: Set(mine.map { $0.key }).union(shownNew), perArtist: 3, max: 16, prefer: members)
            fresh.forEach { shownNew.insert(Self.key($0)) }
            // Like Spotify's Daily Mix: songs you know, with new ones in between.
            var list: [Track] = [], f = favourites[...], x = fresh[...]
            while !f.isEmpty || !x.isEmpty {
                if let t = f.popFirst() { list.append(t) }
                if let t = x.popFirst() { list.append(t) }
                if list.count % 5 == 4, let t = x.popFirst() { list.append(t) }
            }
            guard list.count >= 6 else { continue }
            let names = g.compactMap { artistName[$0]?.name }
            let sub = names.count > 2 ? names.prefix(2).joined(separator: ", ") + " and more" : names.joined(separator: " and ")
            out.append(PersonalMix(id: "daily\(n + 1)", title: "Daily Mix \(n + 1)", subtitle: sub, songs: list, hue: [0.38, 0.58, 0.75, 0.13][n % 4]))
        }

        // Discover: songs you've never played, led to by your most-played songs (two at most per artist, so it's wide).
        var per: [String: Int] = [:]
        let seeds = good.sorted { $0.value.recent + $0.value.fade * 0.3 > $1.value.recent + $1.value.fade * 0.3 }
            .filter { s in let a = s.value.t.artists.first.map(Self.artistKey) ?? ""; per[a, default: 0] += 1; return per[a]! <= 2 }
            .prefix(10).map { ($0.value.t, $0.value.recent + $0.value.fade * 0.3) }
        let discover = await recommend(Array(seeds), avoid: everPlayed.union(shownNew), perArtist: 2, max: 30)
        if discover.count >= 6 { out.append(PersonalMix(id: "discover", title: "Discover for You", subtitle: "New to you, picked from what you play most", songs: discover, hue: 0.0)) }

        // Order on the page: Daily Mixes first (like Spotify's "Made for you"), then the rest.
        let order = ["daily1", "daily2", "repeat", "discover", "now", "daily3", "forgotten", "daily4"]
        guard mine == Account.shared.uid else { return }       // made from someone else's plays
        all = out.sorted { (order.firstIndex(of: $0.id) ?? 99) < (order.firstIndex(of: $1.id) ?? 99) }
        radio = radio.filter { now - $0.value.at < 3 * day }
        save(now, events.count, b.id)
        Backend.shared.addLog("mixes: \(all.map { "\($0.title) \($0.songs.count)" }.joined(separator: ", "))")
    }

    private func save(_ at: Double, _ plays: Int, _ bucket: String) {
        builtAt = at; builtPlays = plays; builtBucket = bucket
        let s = Saved(mixes: all, at: at, plays: plays, bucket: bucket, radio: radio.mapValues { $0.songs }, radioAt: radio.mapValues { $0.at })
        if let d = try? JSONEncoder().encode(s) { try? d.write(to: file, options: .atomic) }
    }

    /// The time-of-day mix's name.
    static func bucket(_ d: Date) -> (id: String, title: String, subtitle: String, hue: Double) {
        let cal = Calendar.current, h = cal.component(.hour, from: d), wd = cal.component(.weekday, from: d)
        if wd == 6 && h >= 10 && h < 18 { return ("erev", "Erev Shabbos Mix", "What you play on Friday", 0.12) }
        if wd == 7 && h >= 17 { return ("motzei", "Motzei Shabbos Mix", "What you play after Shabbos", 0.66) }
        switch h {
        case 5..<11: return ("morning", "Morning Mix", "What you play in the morning", 0.15)
        case 11..<17: return ("afternoon", "Afternoon Mix", "What you play in the afternoon", 0.5)
        case 17..<22: return ("evening", "Evening Mix", "What you play in the evening", 0.7)
        default: return ("night", "Late Night Mix", "What you play late at night", 0.78)
        }
    }
}

// MARK: - Views

/// A mix's cover: up to four of its covers with the mix's name on a coloured band, like Spotify's mixes.
struct MixCover: View {
    let m: PersonalMix; var size: CGFloat = 140
    var arts: [String] {
        var seen = Set<String>()
        return Array(m.songs.map(\.art).filter { seen.insert(String($0.prefix { $0 != "=" })).inserted }.prefix(4))
    }
    var body: some View {
        let arts = self.arts
        ZStack(alignment: .bottomLeading) {
            if arts.count == 4 {
                let a = arts, h = size / 2
                VStack(spacing: 0) {
                    HStack(spacing: 0) { Artwork(url: a[0], size: h); Artwork(url: a[1], size: h) }
                    HStack(spacing: 0) { Artwork(url: a[2], size: h); Artwork(url: a[3], size: h) }
                }
            } else if let a = arts.first { Artwork(url: a, size: size) } else { m.color }
            LinearGradient(colors: [.clear, m.color.opacity(0.95)], startPoint: .center, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 0) {
                Spacer()
                Text(m.title).font(.system(size: size * 0.12, weight: .heavy)).foregroundStyle(.white).lineLimit(2)
                    .shadow(color: .black.opacity(0.35), radius: 3)
                Rectangle().fill(m.color).frame(height: size * 0.04).padding(.top, size * 0.04)
            }.padding(size * 0.07)
        }
        .frame(width: size, height: size).clipped()
    }
}

/// Spotify-style shelf card.
struct SpMixCard: View {
    let m: PersonalMix
    var body: some View {
        NavigationLink(value: Route.mix(m.id)) {
            VStack(alignment: .leading, spacing: 3) {
                MixCover(m: m).clipShape(RoundedRectangle(cornerRadius: 4))
                Text(m.subtitle).font(.system(size: 13)).foregroundStyle(spGray).lineLimit(2).padding(.top, 6)
            }.frame(width: 140, alignment: .leading)
        }.buttonStyle(Press())
        .contextMenu {
            Button { Player.shared.play(m.songs) } label: { Label("Play", systemImage: "play.fill") }
            Button { Player.shared.shuffle = true; Player.shared.play(m.songs.shuffled()) } label: { Label("Shuffle", systemImage: "shuffle") }
        }
    }
}

/// Classic-style shelf card.
struct MixCard: View {
    let m: PersonalMix
    var body: some View {
        NavigationLink(value: Route.mix(m.id)) {
            VStack(alignment: .leading, spacing: 4) {
                MixCover(m: m).clipShape(RoundedRectangle(cornerRadius: 8))
                Text(m.title).font(.subheadline).lineLimit(1)
                Text(m.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }.frame(width: 140)
        }.buttonStyle(Press())
    }
}

/// The heading over the mixes: "Made for <your name>".
@MainActor func mixesTitle() -> String {
    if let n = Account.shared.name?.split(separator: " ").first, !n.isEmpty { return "Made for \(n)" }
    return "Your mixes"
}

/// A mix's page.
struct MixPage: View {
    let id: String
    @ObservedObject var mixes = Mixes.shared
    @ObservedObject var k = Kosher.shared
    var body: some View {
        let m = mixes.mix(id)
        let songs = m?.songs ?? []
        Group {
            if Theme.shared.style == .spotify {
                SpotifyListShell(title: m?.title ?? "Mix", subtitle: m.map { "\($0.subtitle) • \(songs.count) songs" } ?? "", tint: m?.color ?? spCard, songs: songs) {
                    if let m { MixCover(m: m, size: 240) } else { spCard }
                }
            } else {
                TrackListView(title: m?.title ?? "Mix") { Mixes.shared.mix(id)?.songs ?? [] }
            }
        }
        .task { Backend.shared.prepare(Array(songs.prefix(6))) }
    }
}
