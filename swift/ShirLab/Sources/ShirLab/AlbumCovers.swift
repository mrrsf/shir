import Foundation

/// Which songs are on a full album. YouTube files a song that came out first as a single under that single, with the single's
/// cover; Spotify and YouTube Music show it as part of its album. Shir reads a singer's albums once, when you open his page or
/// play him, and from then on every one of his songs has its album's cover from the start, everywhere.
enum AlbumCovers {
    struct Entry: Codable { var id: String; var name: String; var thumb: String; var year: String; var seconds: Int; var by: [String]? = nil }      // by: whose album it is
    private struct Saved: Codable { var songs: [String: Entry]; var singers: [String: Date] }
    private static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("albumcovers.json")
    private static var saved: Saved = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved(songs: [:], singers: [:])
    /// Every singer's albums once more after an update that keeps something new about them.
    private static let again: Void = { if UserDefaults.standard.integer(forKey: "albumCoversV") < 1 { saved.singers = [:]; UserDefaults.standard.set(1, forKey: "albumCoversV") } }()
    private static var found: [String: Entry?] = [:]          // song id → its album, so lists scroll smoothly
    private static var busy = Set<String>()

    // MARK: Asking

    /// The album this song is on, if it's known and the song is filed under a single.
    static func album(of t: Track) -> Entry? {
        guard FullAlbums.maybeSingle(t) || t.album == nil else { return nil }
        if let f = found[t.id] { return f }
        let title = key(t.title); var hit: Entry?
        for w in who(t.artists) { if let e = saved.songs[w + "|" + title], e.seconds == 0 || t.duration == 0 || abs(e.seconds - t.duration) <= 8, his(t, e) { hit = e; break } }
        found[t.id] = .some(hit)
        return hit
    }

    /// The album is the song's own first singer's. A song he brought out himself ("Shivti", Gelf & Yosef Gestetner) keeps its own
    /// cover when a singer with him puts it on an album of his later, where he's only the guest.
    private static func his(_ t: Track, _ e: Entry) -> Bool {
        guard t.artists.count > 1, let first = t.artists.first else { return true }
        guard let by = e.by else { return false }          // read before this was kept: known again once his page is read
        return by.isEmpty || !Set(who([first])).isDisjoint(with: by)
    }

    // MARK: Learning

    /// Reads the singer's albums, once a fortnight. Called when his page opens or one of his songs starts.
    @MainActor static func learn(_ singer: ArtistRef, _ page: ArtistPage? = nil) {
        _ = again
        let id = singer.id
        guard id.hasPrefix("UC"), !busy.contains(id), (saved.singers[id] ?? .distantPast).timeIntervalSinceNow < -14 * 86_400 else { return }
        busy.insert(id)
        Task { @MainActor in
            defer { busy.remove(id) }
            var p = page
            if p == nil { p = try? await Backend.shared.artist(id) }
            guard let p else { return }
            let albums = p.albums.filter { ($0.kind ?? "Album") == "Album" && !special($0.title) }.sorted { ($0.year ?? "") > ($1.year ?? "") }.prefix(8)
            var all = true
            for a in albums {          // newest first, one at a time
                guard let x = try? await Backend.shared.album(a.id) else { all = false; break }
                teach(a.id, x, year: a.year, also: [singer, ArtistRef(name: p.name, id: id)])
            }
            if all { saved.singers[id] = Date(); save() }
        }
    }
    /// An album page that's been read: its songs are on it.
    @MainActor static func teach(_ id: String, _ p: AlbumPage, year: String? = nil, also: [ArtistRef] = []) {
        guard id.hasPrefix("MPRE"), (p.kind ?? "Album") == "Album", p.songs.count >= 4, !p.thumb.isEmpty, !special(p.title) else { return }
        let y = p.year.isEmpty ? year ?? "" : p.year, by = who(p.artists); var new = false
        for s in p.songs {
            let e = Entry(id: id, name: p.title, thumb: p.thumb, year: y, seconds: s.duration, by: by), title = key(s.title)
            for w in who(s.artists + p.artists + also) {
                let k = w + "|" + title
                // On two albums: the first one it came out on.
                if let o = saved.songs[k], o.id != id, o.year <= y { continue }
                if saved.songs[k]?.id != id || saved.songs[k]?.thumb != e.thumb || saved.songs[k]?.by != by { saved.songs[k] = e; new = true }
            }
        }
        guard new else { return }
        if saved.songs.count > 20_000 { saved = Saved(songs: [:], singers: [:]) }
        found = [:]; save()
        Library.shared.objectWillChange.send(); Player.shared.coversChanged()      // what's on the screen gets its cover now
    }
    @MainActor private static var saving: Task<Void, Never>?
    @MainActor private static func save() {
        saving?.cancel()
        saving = Task { try? await Task.sleep(nanoseconds: 1_000_000_000); guard !Task.isCancelled else { return }
            let s = saved, f = file
            Task.detached(priority: .utility) { try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true); if let d = try? JSONEncoder().encode(s) { try? d.write(to: f, options: .atomic) } } }
    }

    // MARK: Names

    /// Live albums, remixes and collections aren't where a song belongs.
    private static func special(_ t: String) -> Bool {
        t.range(of: #"\b(live|remix(es|ed)?|best of|greatest|hits|collection|anthology|instrumentals?|karaoke|acapella|a cappella|unplugged|playback|medley)\b|לייב|בהופעה|הופעה|מופע|המיטב|אוסף|להיטים|רמיקס|קריוקי|פלייבק|ווקאלי"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
    /// The title without "(feat. …)", accents and punctuation. "(Live)" and "(… Remix)" stay: they are other recordings.
    private static func key(_ t: String) -> String {
        plain(t.replacingOccurrences(of: #"\s*[\(\[]\s*(feat|ft|with|prod)\b[^\)\]]*[\)\]]"#, with: "", options: [.regularExpression, .caseInsensitive]))
    }
    private static func plain(_ s: String) -> String {
        String(String.UnicodeScalarView(s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && !CharacterSet.nonBaseCharacters.contains($0) }))
    }
    /// A singer by id and by each spelling: "ישי ריבו - Ishay Ribo" is both.
    private static func who(_ l: [ArtistRef]) -> [String] {
        var out: [String] = []
        for a in l {
            if !a.id.isEmpty { out.append(a.id) }
            for n in a.name.replacingOccurrences(of: #"\s+[-–|/]\s+"#, with: "\u{1}", options: .regularExpression).split(separator: "\u{1}") { let k = plain(String(n)); if k.count > 1 { out.append(k) } }
        }
        return Array(NSOrderedSet(array: out)) as? [String] ?? out
    }
}
