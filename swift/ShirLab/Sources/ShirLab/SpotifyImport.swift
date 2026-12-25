import CryptoKit
import SwiftUI
import UniformTypeIdentifiers
import ShirKosher

/// Brings playlists, liked songs, singers and listening history over from Spotify's own files, once.
/// Each kosher song is looked up on YouTube Music, gently (one request at a time); it carries on where it was after a restart.
@MainActor final class SpotifyImport: ObservableObject {
    static let shared = SpotifyImport()
    enum Step: String, Codable { case none, ready, running, done }
    struct State: Codable {
        var step = Step.none
        var data = SpotifyData()                 // kosher singers only, once read
        var total = 0, dropped = 0               // songs in the files; those by singers Shir doesn't have
        var years = 2                            // 0 = everything
        var history = true
        var found: [String: Track] = [:]
        var missing: [SpotifyData.Song] = []
        var tried = Set<String>()
        var singers: [ArtistItem] = []
        var triedSingers = Set<String>(), triedAlbums = Set<String>()
        // Optional, so an import begun in 10.46 can still be read.
        var made: Set<String>? = nil             // playlists already added
        var placed: Set<String>? = nil           // songs already added to them
        var was: Set<String>? = nil              // what an earlier import put in them
        var other: [SpotifyData.Song]? = nil     // in your playlists, by singers not on the list under Spotify's spelling
        var notOnList: Set<String>? = nil        // of those, singers YouTube's spelling didn't allow either
        var lists: [SpotifyData.List]? = nil     // the playlists as they are on Spotify, to say what's missing
        var exact: Set<String>? = nil            // found by the recording's own ID
        var check: [Check]? = nil                // probably right, but not certain: you decide
        var refused: Set<String>? = nil          // in YouTube Music, but the kosher filter says no
        var empty: [String]? = nil               // playlists with nothing Shir has: you decide
        var filter: Int? = nil                   // which kosher filter refused songs were judged by
<<<<<<< HEAD
=======
        var rules: String? = nil                 // and which list of singers
        var who: [String: [String]]? = nil       // refused songs: the singers who aren't on the list
        var likes: [SpotifyData.Song]? = nil     // every liked song, so one by a singer allowed later still gets its heart
        var kept: [String: Track]? = nil         // refused songs as YouTube has them, to judge again without asking YouTube
        var videos: Bool? = nil                  // singers' own channels were searched too
        var no: Set<String>? = nil               // "Leave Out": not asked about again
>>>>>>> main
    }
    struct Check: Codable, Identifiable { var song: SpotifyData.Song; var track: Track; var id: String }
    @Published private(set) var s = State()
    @Published private(set) var reading = false
    @Published private(set) var note: String?
    @Published private(set) var left = 0
    @Published private(set) var working = false
    private var job: Task<Void, Never>?
    private let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("spotifyImport.json")
    private let k = Kosher.shared

    private init() { if let d = try? Data(contentsOf: file), let x = try? JSONDecoder().decode(State.self, from: d) { s = x } }
    private var saving: Task<Void, Never>?
    /// Written in the background, one after another: with years of plays the file is a few MB.
    private func save() {
        let s = s, file = file, before = saving
        saving = Task.detached(priority: .utility) { await before?.value; if let d = try? JSONEncoder().encode(s) { try? d.write(to: file, options: .atomic) } }
    }
    private static var keys: [SpotifyData.Song: String] = [:]
    static func key(_ x: SpotifyData.Song) -> String { x.isrc.map { "id|" + $0 } ?? nameKey(x) }
    private static func nameKey(_ x: SpotifyData.Song) -> String { if let y = keys[x] { return y }; let y = makeKey(x); keys[x] = y; return y }
    private static func makeKey(_ x: SpotifyData.Song) -> String { let p = SpotifyData.parts(x.title); return p.name + "|" + p.kind.sorted().joined(separator: ",") + "|" + SpotifyData.plain(x.artist) }

    // MARK: Reading the files
    func read(_ urls: [URL]) {
        guard !reading, !working else { return }
        reading = true; note = nil
        Task {
            let got = await Task.detached(priority: .userInitiated) { () -> SpotifyData in
                let files = urls.compactMap { u -> (String, Data)? in
                    let ok = u.startAccessingSecurityScopedResource(); defer { if ok { u.stopAccessingSecurityScopedResource() } }
                    return (try? Data(contentsOf: u)).map { (u.lastPathComponent, $0) }
                }
                return SpotifyData.read(files) { d, _ in try? (d as NSData).decompressed(using: .zlib) as Data }
            }.value
            reading = false
            guard !got.isEmpty else { note = "There's no Spotify music in that file. Choose the .zip exactly as Spotify sent it."; return }
            take(got)
        }
    }
    @Published private(set) var connecting: String?
    /// Spotify's own sign-in page, then straight from your account.
    func connect() {
        guard connecting == nil, !reading, !working else { return }
        connecting = "Opening Spotify…"; note = nil
        Task {
            do {
                if let got = try await SpotifyConnect.shared.read({ self.connecting = $0 }) {
                    if got.isEmpty { note = "There's no music in that Spotify account." } else { take(got); start() }
                }
            } catch { note = error.localizedDescription }
            connecting = nil
        }
    }
    private func take(_ got: SpotifyData) {
            var x = State(); let all = Set(got.lists.flatMap(\.songs) + got.liked + got.plays.map(\.song))
            var known: [String: Bool] = [:]
            func kosher(_ a: String) -> Bool { if let y = known[a] { return y }; let y = k.whitelist.allowsArtistName(a); known[a] = y; return y }
            // Two playlists with the same name stay two playlists.
            var names: [String: Int] = [:]
            let full = got.lists.map { l -> SpotifyData.List in names[l.name, default: 0] += 1; let n = names[l.name]!; return .init(name: l.name, songs: l.songs, key: n == 1 ? nil : l.name + " #\(n)") }
            x.lists = full; x.data.lists = full
            var once = Set<String>()
            x.other = (full.flatMap(\.songs) + got.liked).filter { !kosher($0.artist) && once.insert(Self.key($0)).inserted }
<<<<<<< HEAD
            x.exact = s.exact; x.was = (s.was ?? []).union(s.placed ?? []); x.made = []; x.placed = []
            x.data.liked = got.liked.filter { kosher($0.artist) }
=======
            x.exact = s.exact; x.was = (s.was ?? []).union(s.placed ?? [])
            // Remembered from last time: playlists, songs and hearts you took out since don't come back by themselves.
            x.made = s.made ?? []; x.placed = s.placed ?? []
            x.data.liked = got.liked.filter { kosher($0.artist) }; x.likes = got.liked
>>>>>>> main
            x.data.artists = got.artists.filter(kosher)
            x.data.closed = got.closed
            x.data.plays = got.plays.filter { kosher($0.song.artist) }
            x.total = all.count; x.dropped = all.filter { !kosher($0.artist) }.count
            // Songs looked up last time (for example with the first of the two files) aren't looked up again.
            // Unless the length shows it was another version.
            let long = Dictionary(all.compactMap { a in a.seconds.map { (Self.key(a), $0) } }, uniquingKeysWith: { a, _ in a })
            x.found = s.found.filter { k, t in guard let n = long[k], t.duration > 0 else { return true }; return abs(n - t.duration) <= 15 }
            x.years = s.years; x.history = s.history; x.singers = s.singers; x.triedSingers = s.triedSingers
<<<<<<< HEAD
=======
            // What was already looked up stays looked up: bringing the playlists in again only looks for what's new in them.
            let now = Set(all.map(Self.key))
            x.tried = s.tried.intersection(now); x.missing = s.missing.filter { now.contains(Self.key($0)) }
            x.check = s.check?.filter { now.contains($0.id) }; x.refused = s.refused?.intersection(now); x.who = s.who; x.kept = s.kept
            x.notOnList = s.notOnList; x.no = s.no; x.filter = s.filter; x.rules = s.rules; x.triedAlbums = s.triedAlbums; x.videos = s.videos
>>>>>>> main
            x.step = .ready; s = x; save()
            Backend.shared.addLog("spotify: read \(got.lists.count) playlists (\(got.closed.count) closed), \(got.liked.count) liked, \(got.plays.count) plays; \(all.count) songs, \(x.dropped) not kosher")
    }
    func set(years: Int) { s.years = years; save() }
    func set(history: Bool) { s.history = history; save() }
    var plays: [SpotifyData.Play] {
        guard s.history else { return [] }
        let from = s.years == 0 ? 0 : (Calendar.current.date(byAdding: .year, value: -s.years, to: Date()) ?? .distantPast).timeIntervalSince1970
        return s.data.plays.filter { $0.at >= from }
    }

    // MARK: Looking the songs up
    func start() { guard s.step != .none else { return }; if s.rules == nil { s.rules = rulesNow }; s.step = .running; save(); run() }
    /// At launch: carries on with an import that wasn't finished.
<<<<<<< HEAD
    func resume() { recheck(); if s.step == .running { run(after: 4) } else if s.step == .ready, s.made == nil { s.made = []; start() } }
=======
    func resume() {
        recheck()
        Task { try? await Task.sleep(nanoseconds: 2_000_000_000); useAdded() }
        // Finished by a Shir that didn't look on singers' own channels: once more for the songs it couldn't find.
        if s.step == .done, s.videos != true { s.videos = true; checkAgain(); return }
        if s.step == .running { run(after: 4) } else if s.step == .ready, s.made == nil { s.made = []; start() }
    }
    /// Songs you added yourself (from Files, or on the admin page) count as Shir's own: what Spotify has and YouTube Music
    /// doesn't is taken from there. Same name and singer, and the same album or the same length.
    func useAdded() {
        guard s.step != .none else { return }
        var mine: [String: [Track]] = [:]
        for t in Uploads.shared.tracks where k.ok(t) { mine[SpotifyData.parts(t.title).name, default: []].append(t) }
        guard !mine.isEmpty else { return }
        var seen = Set<String>(), got = Set<String>()
        for x in s.data.lists.flatMap(\.songs) + s.data.liked + (s.other ?? []) + (s.check ?? []).map(\.song) + s.missing + s.data.plays.map(\.song) {
            let key = Self.key(x)
            guard seen.insert(key).inserted, s.found[key] == nil, let l = mine[SpotifyData.parts(x.title).name] else { continue }
            let best = l.map { t in (t, SpotifyData.score(x, title: t.title, artists: t.artists.map(\.name), album: t.album?.name ?? "", seconds: t.duration)) }.max { $0.1 < $1.1 }
            if let (t, n) = best, n >= 4 { s.found[key] = t; got.insert(key) }
        }
        guard !got.isEmpty else { return }
        s.check?.removeAll { got.contains($0.id) }; s.missing.removeAll { got.contains(Self.key($0)) }
        s.refused?.subtract(got); s.tried.subtract(got)
        place()
        s.empty?.removeAll { n in Library.shared.playlists.contains { $0.id == Self.listId(n) } }
        save()
        Backend.shared.addLog("spotify: \(got.count) songs taken from the ones you added")
    }
>>>>>>> main
    /// Raised when the filter gets better at recognising singers: songs it refused before are looked up once more.
    private static let filter = 1
    private func recheck() {
        guard (s.filter ?? 0) < Self.filter else { return }
        s.filter = Self.filter
        if s.refused?.isEmpty == false || s.notOnList?.isEmpty == false {
            s.tried.subtract(s.refused ?? []); s.refused = nil; s.notOnList = nil
            if s.step == .done { s.step = .running }
        }
        save()
    }
<<<<<<< HEAD
=======
    /// The kosher list as it is now, in a few letters.
    private var rulesNow: String {
        let r = k.whitelist.rules.current()
        let t = [r.trusted, r.blocked, r.extraArtists, r.extraFemale, r.blockedSongs, Array(k.allowedSongs)].map { $0.sorted().joined(separator: "\n") }.joined(separator: "\n\n")
        return SHA256.hash(data: Data(t.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
    /// The kosher list changed (or this is a newer Shir): songs it kept out are looked at again, and nothing else.
    func rulesChanged() {
        guard s.step == .done, job == nil, s.rules != rulesNow else { return }
        guard s.refused?.isEmpty == false || s.notOnList?.isEmpty == false else { s.rules = rulesNow; save(); return }
        let refused = s.refused ?? [], kept = s.kept ?? [:]
        // Refused by a Shir that didn't keep them yet: looked up one last time.
        guard refused.allSatisfy({ kept[$0] != nil }) else { checkAgain(missing: false); return }
        s.rules = rulesNow
        let now = refused.filter { kept[$0].map(k.ok) == true }
        var singers = Set<String>()
        for x in s.data.lists.flatMap(\.songs) + s.data.liked + (s.other ?? []) where now.contains(Self.key(x)) { singers.insert(x.artist) }
        for key in now { s.found[key] = kept[key]; s.kept?[key] = nil; s.who?[key] = nil }
        s.refused?.subtract(now); s.tried.subtract(now)
        if !now.isEmpty { place(); Backend.shared.addLog("spotify: the kosher list changed, \(now.count) more songs") }
        // A singer who was off the list altogether: his other songs were never looked up.
        if let off = s.notOnList, !off.isDisjoint(with: singers) { s.notOnList = off.subtracting(singers); s.step = .running; save(); run(after: 3) } else { save() }
    }
    /// Looks once more for the songs that didn't come over. Everything already found, and every answer you gave, stays.
    func checkAgain(missing: Bool = true) {
        guard s.step == .done, job == nil else { return }
        s.tried.subtract(s.refused ?? []); s.refused = nil; s.notOnList = nil; s.who = nil; s.kept = nil
        if missing {
            let no = s.no ?? [], again = Set(s.missing.map(Self.key)).subtracting(no)
            s.tried.subtract(again); s.missing.removeAll { again.contains(Self.key($0)) }
        }
        s.rules = rulesNow; s.step = .running; save(); run(after: missing ? 0 : 3)
    }
    /// How many songs "Check Again" would look for.
    var notOver: Int { Set((s.refused ?? []).union(s.missing.map(Self.key))).subtracting(s.no ?? []).count }
>>>>>>> main
    func stop() { job?.cancel(); job = nil; working = false; if s.step == .running { s.step = .ready; save() } }
    func forget() { stop(); s = State(); note = nil; save() }

    private func run(after wait: Double = 0) {
        guard job == nil else { return }
        working = true; note = nil
        job = Task {
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
            await Backend.shared.waitReady()
            let ok = await work()
            if Task.isCancelled { return }
            working = false; job = nil
            if ok { finish() }
        }
    }
    /// What's left to find: your playlists first, then liked songs, then what you played most.
    private func todo() -> [SpotifyData.Song] {
        var count: [String: (SpotifyData.Song, Int)] = [:]
        for p in plays { let key = Self.key(p.song); count[key] = (p.song, (count[key]?.1 ?? 0) + 1) }
        let played = count.values.sorted { $0.1 > $1.1 }.map(\.0)
        var seen = Set<String>()
        let left = Set((s.other ?? []).map(Self.key))       // those are looked at afterwards, singer by singer
        return (s.data.lists.flatMap(\.songs) + s.data.liked + played).filter { !left.contains(Self.key($0)) }.filter { let key = Self.key($0); return s.found[key] == nil && !s.tried.contains(key) && seen.insert(key).inserted }
    }
    /// The recording itself, by its worldwide ID (ISRC): names, spellings and versions don't come into it. YouTube Music
    /// finds the ID when it's asked for in quotes, and answers with nothing when it doesn't have it.
    /// .some(nil) = it doesn't have it; nil = YouTube isn't answering.
    private func byID(_ x: SpotifyData.Song) async -> Track?? {
        guard let id = x.isrc else { return .some(nil) }
        guard let r = await ask({ try await Backend.shared.search("\"" + id + "\"", "song") }) else { return nil }
        // The length proves it's really this recording and not something that happens to have the ID in its text.
        return .some(r.songs.prefix(3).first { t in t.videoType != "video" && x.seconds.map { t.duration > 0 && abs($0 - t.duration) <= 3 } ?? true })
    }
<<<<<<< HEAD
    enum Found { case yes(Track, exact: Bool), maybe(Track), refused, no, offline }
    /// ID first; then name, singer and length together. Anything less certain isn't added by itself: it's put to you.
    private func look(_ x: SpotifyData.Song) async -> Found {
        guard let hit = await byID(x) else { return .offline }
        if let t = hit { return k.ok(t) ? .yes(t, exact: true) : .refused }
=======
    enum Found { case yes(Track, exact: Bool), maybe(Track), refused(Track), no, offline }
    /// YouTube's search sometimes leaves out whose page a credit belongs to ("אלייצור - Elitzur"), and then the filter can't
    /// accept a one-word name. The song's own album page has the full credit, so it's judged by that.
    private func credited(_ t: Track) async -> Track? {
        guard t.artists.contains(where: { $0.id.isEmpty }), let a = t.album, a.id.hasPrefix("MPRE"), let p = await ask({ try await Backend.shared.album(a.id) }) else { return nil }
        let name = SpotifyData.parts(t.title).name
        guard var full = p.songs.first(where: { SpotifyData.parts($0.title).name == name && abs($0.duration - t.duration) <= 2 }) else { return nil }
        if full.artists.isEmpty { full.artists = p.artists }
        if full.thumb.isEmpty { full.thumb = p.thumb.isEmpty ? t.thumb : p.thumb }
        if full.album == nil { full.album = a }
        return k.ok(full) ? full : nil
    }
    /// The singers on it who aren't allowed, each asked about alone.
    private func notAllowed(_ t: Track) -> [String] { t.artists.filter { !k.whitelist.artistsAllowed([$0.name], ids: [Uploads.filterID($0.id)]) }.map(\.name) }
    /// ID first; then name, singer and length together. Anything less certain isn't added by itself: it's put to you.
    private func look(_ x: SpotifyData.Song) async -> Found {
        guard let hit = await byID(x) else { return .offline }
        if let t = hit {
            if k.ok(t) { return .yes(t, exact: true) }
            if let full = await credited(t) { return .yes(full, exact: true) }
            return .refused(t)
        }
>>>>>>> main
        guard let r = await ask({ try await Backend.shared.search(x.title + " " + x.artist, "song") }) else { return .offline }
        var t = match(x, r.songs), all = r.songs
        if t == nil || !certain(x, t!) {
            let more = x.album.isEmpty || x.album == x.title ? (x.others?.first ?? "") : x.album
            guard let r2 = await ask({ try await Backend.shared.search(x.title + " " + more, "song") }) else { return .offline }
            all += r2.songs; t = match(x, all)
        }
        if let t { return certain(x, t) ? .yes(t, exact: false) : .maybe(t) }
<<<<<<< HEAD
        let refused = all.contains { (t: Track) -> Bool in
            let names = t.artists.map(\.name), album = t.album?.name ?? ""
            return !k.ok(t) && SpotifyData.score(x, title: t.title, artists: names, album: album, seconds: t.duration) > 0
        }
        return refused ? .refused : .no
=======
        guard let own = await onChannel(x) else { return .offline }
        if let t = own { return certain(x, t) ? .yes(t, exact: false) : .maybe(t) }
        let refused = all.first { (t: Track) -> Bool in
            let names = t.artists.map(\.name), album = t.album?.name ?? ""
            return !k.ok(t) && SpotifyData.score(x, title: t.title, artists: names, album: album, seconds: t.duration) > 0
        }
        guard let refused else { return .no }
        if let full = await credited(refused) { return certain(x, full) ? .yes(full, exact: false) : .maybe(full) }
        return .refused(refused)
    }
    /// Not on YouTube Music as a song, but the singer may have put it on his own channel ("Roof Over My Head" by Zusha). It comes
    /// in as a song. The filter judges the channel it's on, so a copy on somebody else's doesn't count. Same shape as byID.
    private func onChannel(_ x: SpotifyData.Song) async -> Track?? {
        guard let r = await ask({ try await Backend.shared.search(x.title + " " + x.artist, "video") }) else { return nil }
        return .some(match(x, r.songs.filter { $0.videoType == "video" }.map(\.asSong), sure: true))
>>>>>>> main
    }
    /// Same name, same singer and (where Spotify's length is known) the same length to 3 seconds.
    private func certain(_ x: SpotifyData.Song, _ t: Track) -> Bool {
        let n = SpotifyData.score(x, title: t.title, artists: t.artists.map(\.name), album: t.album?.name ?? "", seconds: t.duration)
        guard let s = x.seconds else { return n > 2 }
        return n > 2 && t.duration > 0 && abs(s - t.duration) <= 3
    }
    private func keep(_ x: SpotifyData.Song, _ f: Found) {
        let key = Self.key(x)
        switch f {
        case let .yes(t, exact):
            s.found[key] = t
            if exact { s.exact = (s.exact ?? []).union([key]) }
            // The history files have no IDs: they find it by name.
            if x.isrc != nil, s.found[Self.nameKey(x)] == nil { s.found[Self.nameKey(x)] = t }
        case let .maybe(t): s.tried.insert(key); s.check = (s.check ?? []).filter { $0.id != key } + [Check(song: x, track: t, id: key)]
<<<<<<< HEAD
        case .refused: s.tried.insert(key); s.refused = (s.refused ?? []).union([key])
=======
        case let .refused(t):
            let names = notAllowed(t); s.kept = (s.kept ?? [:]).merging([key: t]) { _, b in b }
            s.tried.insert(key); s.refused = (s.refused ?? []).union([key])
            if !names.isEmpty { s.who = (s.who ?? [:]).merging([key: names]) { _, b in b } }
>>>>>>> main
        case .no: s.tried.insert(key); s.missing.append(x)
        case .offline: break
        }
    }
    /// Your answer to a song Shir wasn't sure of.
    func answer(_ c: Check, use: Bool) {
        s.check?.removeAll { $0.id == c.id }
<<<<<<< HEAD
        if use { s.found[c.id] = c.track; s.tried.remove(c.id); place() } else { s.missing.append(c.song) }
=======
        if use { s.found[c.id] = c.track; s.tried.remove(c.id); place() } else { s.missing.append(c.song); s.no = (s.no ?? []).union([c.id]) }
>>>>>>> main
        save()
    }

    private func match(_ x: SpotifyData.Song, _ l: [Track], sure: Bool = false) -> Track? {
        var best: Track?, top = Int.min
        for t in l where t.videoType != "video" && k.ok(t) {
            let n = SpotifyData.score(x, title: t.title, artists: t.artists.map(\.name), album: t.album?.name ?? "", seconds: t.duration)
            if n != 0, !sure || n > 0, n > top { best = t; top = n }
        }
        return best
    }
    /// One request to YouTube, with a pause after it. nil = it isn't answering now.
    private func ask<T>(_ f: () async throws -> T) async -> T? {
        for wait in [0.0, 20, 60] {
            if wait > 0 { note = "YouTube is busy. Trying again in a moment…"; try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
            if Task.isCancelled { return nil }
            if let r = try? await f() { note = nil; try? await Task.sleep(nanoseconds: slow ? 1_200_000_000 : 250_000_000); return r }
            slow = true          // refused once: one at a time with a pause for the rest of this run
        }
        Backend.shared.addLog("spotify: paused, YouTube isn't answering"); place()
        note = "YouTube isn't answering right now. Everything found so far is kept: tap Carry On later."
        return nil
    }
    private var slow = false
    private func work() async -> Bool {
        slow = false
        useAdded()
        var l = todo(); left = l.count
        // Several songs from one album: the album has them all in one go.
        var byAlbum: [String: [SpotifyData.Song]] = [:]
        for x in l where !x.album.isEmpty && x.isrc == nil { byAlbum[x.album + "|" + x.artist, default: []].append(x) }
        for (key, songs) in byAlbum.sorted(by: { $0.value.count > $1.value.count }) where songs.count > 2 && !s.triedAlbums.contains(key) {
            let x = songs[0]
            guard let a = AlbumIndex.shared.find(x.album, 30, k.ok).first(where: { a in SpotifyData.plain(a.title) == SpotifyData.plain(x.album) && a.artists.contains { SpotifyData.plain($0.name) == SpotifyData.plain(x.artist) } }) else { continue }
            guard let p = await ask({ try await Backend.shared.album(a.id) }) else { return false }
            let tracks = p.songs.map { t in var t = t; if t.thumb.isEmpty { t.thumb = p.thumb }; if t.artists.isEmpty { t.artists = p.artists }; if t.album == nil { t.album = AlbumRef(id: a.id, name: p.title) }; return t }
            for x in songs { if let t = match(x, tracks, sure: true) { s.found[Self.key(x)] = t } }
            s.triedAlbums.insert(key); left = todo().count; place(); save()
        }
        l = todo()
        // Songs still wanted, by name: one search often brings up others from the list too.
        var byName: [String: [SpotifyData.Song]] = [:]
        for x in l where x.isrc == nil { byName[SpotifyData.parts(x.title).name, default: []].append(x) }
        var at = 0, since = 0, failed = false
        func next() -> SpotifyData.Song? {
            while at < l.count { at += 1; if s.found[Self.key(l[at - 1])] == nil { return l[at - 1] } }
            return nil
        }
        func one(_ me: Int) async {
            // Three at a time; if YouTube refuses, only the first carries on, slowly.
            while !failed, !Task.isCancelled, me == 0 || !slow, let x = next() {
                if x.isrc == nil {       // from the files: no ID, so by name, and one search may bring up several
                    guard let r = await ask({ try await Backend.shared.search(x.title + " " + x.artist, "song") }) else { failed = true; return }
<<<<<<< HEAD
                    if let t = match(x, r.songs) { s.found[Self.key(x)] = t } else { s.missing.append(x); s.tried.insert(Self.key(x)) }
=======
                    if let t = match(x, r.songs) { s.found[Self.key(x)] = t } else {
                        guard let own = await onChannel(x) else { failed = true; return }
                        if let t = own { s.found[Self.key(x)] = t } else { s.missing.append(x); s.tried.insert(Self.key(x)) }
                    }
>>>>>>> main
                    for t in r.songs { for y in byName[SpotifyData.parts(t.title).name] ?? [] where s.found[Self.key(y)] == nil && !s.tried.contains(Self.key(y)) { if let m = match(y, [t], sure: true) { s.found[Self.key(y)] = m } } }
                } else {
                    let f = await look(x)
                    if case .offline = f { failed = true; return }
                    keep(x, f)
                }
                left = l.count { s.found[Self.key($0)] == nil && !s.tried.contains(Self.key($0)) }
                since += 1; if since >= 15 { since = 0; place(); save() }
            }
        }
        let began = Date(), before = left
        await withTaskGroup(of: Void.self) { g in for me in 0..<3 { g.addTask { await one(me) } } }
        Backend.shared.addLog("spotify: \(before - left) songs looked up in \(Int(-began.timeIntervalSinceNow)) s\(slow ? ", slowed down by YouTube" : "")")
        if failed || Task.isCancelled { place(); save(); return false }
        left = 0; place(); save()
        // Singers Shir doesn't know by Spotify's spelling (Akiva / עקיבא): one of their songs is looked up, and the kosher
        // filter decides by how YouTube spells them, exactly as anywhere else in Shir. Not allowed: the rest is skipped.
        for x in s.other ?? [] where s.found[Self.key(x)] == nil && !(s.notOnList ?? []).contains(x.artist) && !s.tried.contains(Self.key(x)) {
            if Task.isCancelled { save(); return false }
            let f = await look(x)
            if case .offline = f { save(); return false }
            keep(x, f)
            // The song is there, but the filter says no, and he sings it alone: that goes for the singer.
            if case .refused = f, x.others == nil { s.notOnList = (s.notOnList ?? []).union([x.artist]) }
        }
        place(); save()
        for n in s.data.artists where !s.triedSingers.contains(n) {
            // Singers whose songs were just found need no search.
            if let a = s.found.values.lazy.flatMap(\.artists).first(where: { !$0.id.isEmpty && SpotifyData.plain($0.name) == SpotifyData.plain(n) }), let p = try? await Backend.shared.artist(a.id) {
                s.singers.append(ArtistItem(id: a.id, name: p.name.isEmpty ? a.name : p.name, thumb: p.thumb))
                try? await Task.sleep(nanoseconds: 1_200_000_000)
            } else {
                guard let r = await ask({ try await Backend.shared.search(n, "artist") }) else { save(); return false }
                if let a = r.artists.first(where: { SpotifyData.plain($0.name) == SpotifyData.plain(n) && k.ok($0) }) { s.singers.append(a) }
            }
            s.triedSingers.insert(n)
        }
        save()
        return !Task.isCancelled
    }

    // MARK: Into your library
    static func id(_ l: SpotifyData.List) -> String { listId(l.id) }
    private static func listId(_ name: String) -> String { let p = SpotifyData.plain(name); return "spotify-" + (p.isEmpty ? name : p) }
    private func tracks(_ l: [SpotifyData.Song]) -> [Track] { var ids = Set<String>(); return l.compactMap { s.found[Self.key($0)] }.filter { k.ok($0) && ids.insert($0.id).inserted } }
    /// Puts what's been found so far in your library, so playlists show up while the rest is still being looked for.
    /// Only ever adds, and each song once: what you delete meanwhile stays deleted.
    private func place() {
        let lib = Library.shared
        var lists = lib.playlists, made = s.made ?? [], placed = s.placed ?? []
        for p in s.data.lists {
            let all = tracks(p.songs), id = Self.listId(p.id), new = all.filter { !placed.contains(id + "|" + $0.id) }
            guard !new.isEmpty else { continue }
            placed.formUnion(new.map { id + "|" + $0.id })
            if let i = lists.firstIndex(where: { $0.id == id }) {
                made.insert(id)
                let have = Set(lists[i].tracks.map(\.id)); lists[i].tracks += new.filter { !have.contains($0.id) }
                // In Spotify's order; songs you added yourself stay after them.
                let at = Dictionary(all.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
                lists[i].tracks = lists[i].tracks.enumerated().sorted { (at[$0.element.id] ?? Int.max, $0.offset) < (at[$1.element.id] ?? Int.max, $1.offset) }.map(\.element)
            } else if made.insert(id).inserted { lists.append(Playlist(id: id, name: p.name, tracks: new)) }
        }
        if lists != lib.playlists { lib.playlists = lists }
        let liked = Set(lib.liked.map(\.id)), new = tracks(s.likes ?? s.data.liked).filter { !placed.contains("liked|" + $0.id) }
        placed.formUnion(new.map { "liked|" + $0.id })
        let add = new.filter { !liked.contains($0.id) }
        if !add.isEmpty { lib.liked += add }
        s.made = made; s.placed = placed
    }
    /// A playlist Shir has none of the music for: made empty, or left out.
    func decide(_ name: String, create: Bool) {
        s.empty?.removeAll { $0 == name }
        let id = Self.listId(name)
        if create { s.made = (s.made ?? []).union([id]) }
        if create, !Library.shared.playlists.contains(where: { $0.id == id }) { Library.shared.playlists.append(Playlist(id: id, name: name)) }
        save()
    }
    /// Playlists that came over and that you deleted since.
    var deleted: [SpotifyData.List] {
        let made = s.made ?? [], have = Set(Library.shared.playlists.map(\.id))
        return (s.lists ?? s.data.lists).filter { let id = Self.listId($0.id); return made.contains(id) && !have.contains(id) }
    }
    func bringBack(_ l: SpotifyData.List) {
        let id = Self.listId(l.id)
        s.made?.remove(id); s.placed = s.placed?.filter { !$0.hasPrefix(id + "|") }
        place(); save()
    }
    func decideAll(create: Bool) { for n in s.empty ?? [] { decide(n, create: create) } }

    /// Songs of a Spotify playlist that aren't in Shir, and why.
    func missing(from listId: String) -> [(song: SpotifyData.Song, why: String)] {
        guard let l = s.lists?.first(where: { Self.listId($0.id) == listId }) else { return [] }
        let other = Set((s.other ?? []).map(Self.key))
        return l.songs.compactMap { x in
            if s.found[Self.key(x)].map(k.ok) == true { return nil }
            if s.step == .running, !s.tried.contains(Self.key(x)), !(s.notOnList ?? []).contains(x.artist) { return (x, "Still being looked for") }
            if s.check?.contains(where: { $0.id == Self.key(x) }) == true { return (x, "Waiting for you: see Check These on the From Spotify page") }
<<<<<<< HEAD
            if s.refused?.contains(Self.key(x)) == true || (s.notOnList ?? []).contains(x.artist) { return (x, "A singer on it isn't on Shir's kosher list") }
            return (x, other.contains(Self.key(x)) ? "Singer isn't on Shir's kosher list, and not found on YouTube Music" : "Not on YouTube Music")
=======
            if s.no?.contains(Self.key(x)) == true { return (x, "You left it out") }
            if let w = s.who?[Self.key(x)], s.refused?.contains(Self.key(x)) == true { return (x, w.joined(separator: ", ") + (w.count == 1 ? " isn't" : " aren't") + " on Shir's kosher list") }
            if s.refused?.contains(Self.key(x)) == true || (s.notOnList ?? []).contains(x.artist) { return (x, "A singer on it isn't on Shir's kosher list") }
            return (x, other.contains(Self.key(x)) ? "Singer isn't on Shir's kosher list, and not found on YouTube" : "Not on YouTube")
>>>>>>> main
        }
    }
    private func finish() {
        let lib = Library.shared
        place()
        // Songs an earlier import put in the wrong version of go out again; what you added yourself stays.
        if let was = s.was, !was.isEmpty {
            for l in s.data.lists {
                let id = Self.listId(l.id), right = Set(tracks(l.songs).map(\.id))
                guard let i = lib.playlists.firstIndex(where: { $0.id == id }) else { continue }
                let keep = lib.playlists[i].tracks.filter { right.contains($0.id) || !was.contains(id + "|" + $0.id) }
                if keep.count != lib.playlists[i].tracks.count { lib.playlists[i].tracks = keep }
            }
            s.was = nil
        }
        // Songs by kosher singers, but not one of them is on YouTube Music.
        s.empty = (s.empty ?? []) + s.data.lists.filter { l in tracks(l.songs).isEmpty && !lib.playlists.contains { $0.id == Self.listId(l.id) } }.map(\.id).filter { !(s.empty ?? []).contains($0) }
        let have = Set(lib.followed.map(\.id)); var ids = Set<String>(); lib.followed += s.singers.filter { !have.contains($0.id) && k.ok($0) && ids.insert($0.id).inserted }
        let events = plays.compactMap { p in s.found[Self.key(p.song)].map { PlayEvent(t: $0, at: p.at) } }.suffix(20_000)
        if !events.isEmpty { PlayHistory.shared.setImported(Array(events)); Mixes.shared.refresh() }
        s.videos = true; s.step = .done; if s.rules == nil { s.rules = rulesNow }; save()
        Task { rulesChanged() }      // the list may have changed while it was busy
        Backend.shared.addLog("spotify: \(s.found.count) songs found, \(s.missing.count) not, \(s.data.lists.count) playlists, \(events.count) plays")
    }
}

// MARK: - Screen

struct SpotifyImportView: View {
    @ObservedObject var im = SpotifyImport.shared
    @LabState private var picking = false
    @LabState private var asking = false
    @Environment(\.openURL) private var openURL
    private func n(_ c: Int, _ one: String) -> String { c.formatted() + " " + one + (c == 1 ? "" : "s") }
    var body: some View {
        Form {
            switch im.s.step {
            case .none: steps
            case .ready: found
            case .running: progress
            case .done: done
            }
            checks
            empties
<<<<<<< HEAD
=======
            removed
>>>>>>> main
            if im.s.step == .done { if im.s.lists == nil { missing } else { perList } }
            if let t = im.note, im.s.step != .running { Section { Text(t).foregroundStyle(.secondary) } }
        }
        .scrollContentBackground(.hidden).background(Theme.shared.surface)
        .contentMargins(.bottom, 110, for: .scrollContent)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = im.working }
        .onChange(of: im.working) { _, w in UIApplication.shared.isIdleTimerDisabled = w }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .navigationTitle("From Spotify").navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.zip, .json], allowsMultipleSelection: true) { r in if case let .success(u) = r { im.read(u) } }
        .confirmationDialog("Start again with another file?", isPresented: $asking, titleVisibility: .visible) {
            Button("Choose Another File") { im.stop(); picking = true }
        } message: { Text("What's already in your library stays there.") }
    }
    @ViewBuilder private var steps: some View {
        Section(footer: Text("Your playlists, liked songs, singers and top songs, straight from Spotify. Spotify only lets a few chosen accounts connect; everyone else can use the files below. Your full listening history only comes in the files.")) { connect }
        Section(header: Text("1. Ask Spotify for your music"), footer: Text("Sign in, scroll to Download your data, and tick two boxes: Account data (playlists and liked songs) and Extended streaming history (everything you've played). Spotify then sends an email you have to confirm.")) {
            Button("Open Spotify's Privacy Page") { openURL(URL(string: "https://www.spotify.com/account/privacy/")!) }
        }
        Section(header: Text("2. Wait for their emails"), footer: Text("Account data usually takes a few days, the full history up to 30. They can come separately, and you can bring them in one at a time.")) {
            Label("Save each .zip to Files", systemImage: "folder")
        }
        Section(header: Text("3. Bring it in"), footer: Text("The files are read on this phone and aren't sent anywhere. Only kosher music comes over.")) { choose }
    }
    private var connect: some View {
        Button { im.connect() } label: { HStack { Text(im.connecting ?? "Connect Spotify").fontWeight(.semibold); if im.connecting != nil { Spacer(); ProgressView() } } }.disabled(im.connecting != nil || im.reading)
    }
    private var choose: some View {
        Button { picking = true } label: { HStack { Text("Choose the File"); if im.reading { Spacer(); ProgressView() } } }.disabled(im.reading)
    }
    @ViewBuilder private var found: some View {
        let d = im.s.data
        Section(header: Text("In your file"), footer: Text(im.s.dropped > 0 ? "\(n(im.s.dropped, "song")) of \(im.s.total.formatted()) by singers Shir doesn't have \(im.s.dropped == 1 ? "is" : "are") left out." : "")) {
            LabeledContent("Playlists", value: d.lists.count.formatted())
            LabeledContent("Liked songs", value: d.liked.count.formatted())
            LabeledContent("Singers", value: d.artists.count.formatted())
        }
        if !d.closed.isEmpty { Section(header: Text("Not opened by Spotify"), footer: Text("Usually playlists made by someone else.")) { ForEach(Array(d.closed.enumerated()), id: \.offset) { Text($1).foregroundStyle(.secondary) } } }
        if !d.plays.isEmpty {
            Section(header: Text("Listening history"), footer: Text("Used for your mixes: what you played lately counts far more than what you played long ago. It stays on this phone.")) {
                Toggle("Bring over my history", isOn: Binding(get: { im.s.history }, set: { im.set(history: $0) }))
                if im.s.history {
                    Picker("How far back", selection: Binding(get: { im.s.years }, set: { im.set(years: $0) })) { Text("1 year").tag(1); Text("2 years").tag(2); Text("Everything").tag(0) }
                    LabeledContent("Plays", value: im.plays.count.formatted())
                }
            }
        }
        Section(footer: Text("Shir looks each song up, a few hundred every few minutes. Leave it open while it works. If you close it, it carries on next time.")) {
            Button("Bring It Into Shir") { im.start() }.fontWeight(.semibold)
            Button("Choose Another File") { picking = true }.disabled(im.reading)
            connect
        }
    }
    @ViewBuilder private var progress: some View {
        Section(footer: Text(im.note ?? "Keep Shir open: iPhones pause it when you leave, and it carries on when you come back. The screen stays on while this page is open. Playlists show up in Your Library as their songs are found.")) {
            VStack(alignment: .leading, spacing: 10) {
                let got = im.s.found.count + im.s.tried.count
                Text(im.left > 0 ? "\(n(im.left, "song")) to go" : im.working ? "Getting ready…" : "Paused").font(.headline)
                ProgressView(value: Double(got), total: Double(max(1, got + im.left)))
                Text("\(im.s.found.count.formatted()) found").font(.subheadline).foregroundStyle(.secondary)
            }.padding(.vertical, 4)
            if im.working { Button("Stop", role: .destructive) { im.stop() } } else { Button("Carry On") { im.start() } }
        }
    }
    @ViewBuilder private var done: some View {
        Section(footer: Text("They're in Your Library. Got Spotify's other file too? Bring it in the same way: it only adds what's new.")) {
            Label("\(n(Set(im.s.found.values.map(\.id)).count, "song")) brought over", systemImage: "checkmark.circle.fill")
            if let e = im.s.exact, !e.isEmpty { LabeledContent("Matched by the recording's own ID", value: e.count.formatted()) }
            Button("Bring In Another File") { asking = true }
            connect
        }
        if im.notOver > 0 {
            Section(footer: Text("Looks again only for the \(n(im.notOver, "song")) that didn't come over. Everything already here stays as it is. When the kosher list changes, Shir does this by itself for songs it had kept out.")) {
                Button { im.checkAgain() } label: { Label("Check Again", systemImage: "arrow.clockwise") }
            }
        }
    }
    private func clock(_ n: Int?) -> String { n.map { "\($0 / 60):" + String(format: "%02d", $0 % 60) } ?? "?" }
    @ViewBuilder private var checks: some View {
        if let l = im.s.check, !l.isEmpty {
            Section(header: Text("Check these"), footer: Text("Shir found something that looks right but isn't certain, usually another version of the song. Nothing here is added until you say so.")) {
                ForEach(l) { c in
                    VStack(alignment: .leading, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.song.title).font(.headline)
                            Text("Spotify: \(c.song.artist) · \(c.song.album) · \(clock(c.song.seconds))").font(.caption).foregroundStyle(.secondary)
                            Text("Shir: \(c.track.title) · \(c.track.artistLine) · \(c.track.album?.name ?? "") · \(clock(c.track.duration))").font(.caption).foregroundStyle(.secondary)
                        }
                        HStack(spacing: 10) {
                            Button { Player.shared.play([c.track]) } label: { Label("Listen", systemImage: "play.fill") }.buttonStyle(.bordered)
                            Button("Use It") { withAnimation { im.answer(c, use: true) } }.buttonStyle(.borderedProminent)
                            Button("Leave Out") { withAnimation { im.answer(c, use: false) } }.buttonStyle(.bordered)
                        }.controlSize(.small)
                    }.padding(.vertical, 4)
                }
            }
        }
    }
    @ViewBuilder private var removed: some View {
        let l = im.deleted
        if im.s.step == .done, !l.isEmpty {
            Section(header: Text("Playlists you deleted"), footer: Text("They stay deleted, also when you connect Spotify again.")) {
                ForEach(l, id: \.id) { x in HStack { Text(x.name); Spacer(); Button("Bring Back") { withAnimation { im.bringBack(x) } }.buttonStyle(.bordered).controlSize(.small) } }
            }
        }
    }
    private func clock(_ n: Int?) -> String { n.map { "\($0 / 60):" + String(format: "%02d", $0 % 60) } ?? "?" }
    @ViewBuilder private var checks: some View {
        if let l = im.s.check, !l.isEmpty {
            Section(header: Text("Check these"), footer: Text("Shir found something that looks right but isn't certain, usually another version of the song. Nothing here is added until you say so.")) {
                ForEach(l) { c in
                    VStack(alignment: .leading, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.song.title).font(.headline)
                            Text("Spotify: \(c.song.artist) · \(c.song.album) · \(clock(c.song.seconds))").font(.caption).foregroundStyle(.secondary)
                            Text("Shir: \(c.track.title) · \(c.track.artistLine) · \(c.track.album?.name ?? "") · \(clock(c.track.duration))").font(.caption).foregroundStyle(.secondary)
                        }
                        HStack(spacing: 10) {
                            Button { Player.shared.play([c.track]) } label: { Label("Listen", systemImage: "play.fill") }.buttonStyle(.bordered)
                            Button("Use It") { withAnimation { im.answer(c, use: true) } }.buttonStyle(.borderedProminent)
                            Button("Leave Out") { withAnimation { im.answer(c, use: false) } }.buttonStyle(.bordered)
                        }.controlSize(.small)
                    }.padding(.vertical, 4)
                }
            }
        }
    }
    @ViewBuilder private var empties: some View {
        if let l = im.s.empty, !l.isEmpty {
            Section(header: Text("Nothing in Shir for these"), footer: Text("Shir doesn't have any of the music in \(l.count == 1 ? "this playlist" : "these playlists"). Create \(l.count == 1 ? "it" : "them") anyway, empty, or leave \(l.count == 1 ? "it" : "them") out?")) {
                ForEach(l, id: \.self) { n in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(n).font(.headline)
                        HStack(spacing: 10) {
                            Button("Create Anyway") { withAnimation { im.decide(n, create: true) } }.buttonStyle(.borderedProminent)
                            Button("Don't Include") { withAnimation { im.decide(n, create: false) } }.buttonStyle(.bordered)
                        }.controlSize(.small)
                    }.padding(.vertical, 4)
                }
                if l.count > 2 {
                    Button("Create All") { withAnimation { im.decideAll(create: true) } }
                    Button("Don't Include Any") { withAnimation { im.decideAll(create: false) } }
                }
            }
        }
    }
    /// Which songs of each playlist aren't in Shir.
    @ViewBuilder private var perList: some View {
        let l = (im.s.lists ?? []).map { ($0, im.missing(from: SpotifyImport.id($0)).count) }.filter { $0.1 > 0 }
        if !l.isEmpty {
            Section(header: Text("What didn't come over"), footer: Text("Tap a playlist to see each song and why.")) {
                ForEach(l, id: \.0.id) { x, n in NavigationLink { SpotifyMissingView(id: SpotifyImport.id(x), name: x.name) } label: { LabeledContent(x.name, value: "\(x.songs.count - n) of \(x.songs.count)") } }
            }
        }
    }
    @ViewBuilder private var missing: some View {
        if !im.s.missing.isEmpty {
            Section(header: Text("Not found on YouTube Music")) {
                ForEach(Array(im.s.missing.prefix(300).enumerated()), id: \.offset) { _, x in
                    VStack(alignment: .leading, spacing: 2) { Text(x.title); Text(x.artist).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
    }
}

/// The songs of one Spotify playlist that aren't in Shir, with the reason.
struct SpotifyMissingView: View {
    let id: String, name: String
    @ObservedObject var im = SpotifyImport.shared
    var body: some View {
        let l = im.missing(from: id)
        List(Array(l.enumerated()), id: \.offset) { _, x in
            VStack(alignment: .leading, spacing: 3) {
                Text(x.song.title)
                Text(([x.song.artist] + (x.song.others ?? [])).joined(separator: ", ")).font(.subheadline).foregroundStyle(.secondary)
                Text(x.why).font(.caption).foregroundStyle(.secondary)
            }
        }
        .scrollContentBackground(.hidden).background(Theme.shared.surface)
        .contentMargins(.bottom, 110, for: .scrollContent)
        .navigationTitle(name).navigationBarTitleDisplayMode(.inline)
<<<<<<< HEAD
=======
        .toolbar { if im.s.step == .done, im.notOver > 0 { Button { im.checkAgain() } label: { Label("Check Again", systemImage: "arrow.clockwise") } } }
>>>>>>> main
    }
}
