import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A song as Shir's YouTube engine describes it (same JSON as the iPhone app's Track).
struct WTrack: Codable, Hashable {
    struct Ref: Codable, Hashable { var name: String; var id: String? }
    struct AlbumRef: Codable, Hashable { var id: String?; var name: String? }
    var id: String
    var title: String
    var artists: [Ref]
    var album: AlbumRef?
    var thumb: String
    var duration: Int?
    var videoType: String?
}
struct WAlbum: Codable, Hashable, Identifiable { var id: String; var title: String; var artists: [WTrack.Ref]; var year: String?; var thumb: String }
struct WArtist: Codable, Hashable, Identifiable { var id: String; var name: String; var thumb: String }
struct WSearch: Codable { var songs: [WTrack] = []; var albums: [WAlbum] = []; var artists: [WArtist] = [] }
struct WAlbumPage: Codable { var title: String; var artists: [WTrack.Ref]; var year: String; var thumb: String; var songs: [WTrack] }
struct WArtistPage: Codable { var name: String; var thumb: String; var songs: [WTrack]; var albums: [WAlbum] }

/// YouTube Music's search and pages, asked by the Watch itself: no iPhone and no server of ours in between. The iPhone app does the
/// same with a JavaScript library (entry.js), which watchOS can't run, so the parts the Watch needs are read here.
enum Music {
    struct Trouble: Error { let why: String }
    typealias J = [String: Any]
    static let agent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_6) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"
    private static let version = "1.20261201.01.00"
    static let session: URLSession = { let c = URLSessionConfiguration.ephemeral; c.timeoutIntervalForRequest = 15; return URLSession(configuration: c) }()

    private static func ask(_ what: String, _ body: J) async throws -> Any {
        var r = URLRequest(url: URL(string: "https://music.youtube.com/youtubei/v1/\(what)?prettyPrint=false")!); r.httpMethod = "POST"
        for (k, x) in ["Content-Type": "application/json", "User-Agent": agent, "Origin": "https://music.youtube.com", "X-YouTube-Client-Name": "67", "X-YouTube-Client-Version": version] { r.setValue(x, forHTTPHeaderField: k) }
        var b = body; b["context"] = ["client": ["clientName": "WEB_REMIX", "clientVersion": version, "hl": "en", "gl": "US"]]
        r.httpBody = try JSONSerialization.data(withJSONObject: b)
        let (d, resp) = try await session.data(for: r)
        guard (resp as? HTTPURLResponse)?.statusCode == 200, let j = try? JSONSerialization.jsonObject(with: d) else { throw Trouble(why: "YouTube answered \((resp as? HTTPURLResponse)?.statusCode ?? 0)") }
        return j
    }

    // MARK: What the Watch asks for

    static func search(_ q: String, songs: Bool) async throws -> WSearch {
        var b: J = ["query": q]; if songs { b["params"] = "EgWKAQIIAWoKEAkQBRAKEAMQBA==" }
        var r = found(in: try await ask("search", b))
        // RSF has no artist page, and YouTube's results for the name are other people: his song goes first (as on the iPhone).
        if songs, q.trimmingCharacters(in: .whitespaces).lowercased() == "rsf", let m = try? await search("Kaveh El Hashem RSF", songs: true) { r.songs = m.songs.filter { $0.id == "rAqbkJHu1zQ" } + r.songs }
        return r
    }
    static func artist(_ id: String) async throws -> WArtistPage {
        // The page has ten albums; the list next to it has them all.
        async let list = try? ask("browse", ["browseId": "MPAD" + id])
        guard var p = artistPage(try await ask("browse", ["browseId": id])) else { throw Trouble(why: "no artist page") }
        if let l = await list {
            let me = [WTrack.Ref(name: p.name, id: id)]
            let all = found(in: l).albums.map { a in var a = a; if a.artists.isEmpty { a.artists = me }; return a }, have = Set(all.map(\.id))
            p.albums = (all + p.albums.filter { !have.contains($0.id) }).enumerated().sorted { (Int($0.1.year ?? "") ?? 0, -$0.0) > (Int($1.1.year ?? "") ?? 0, -$1.0) }.map(\.1)
        }
        for i in p.albums.indices where p.albums[i].artists.isEmpty { p.albums[i].artists = [WTrack.Ref(name: p.name, id: id)] }
        return p
    }
    static func album(_ id: String) async throws -> WAlbumPage {
        guard var p = albumPage(try await ask("browse", ["browseId": id]), id) else { throw Trouble(why: "no album page") }
        // An album may list a music video in place of its song: YouTube knows the song that goes with it.
        for i in p.songs.indices where p.songs[i].videoType == "video" {
            if let t = try? await upNext(p.songs[i].id).first, t.videoType == "song", t.title == p.songs[i].title { var t = t; t.album = p.songs[i].album; p.songs[i] = t }
            else {
                let v = p.songs[i], ids = Set(v.artists.compactMap(\.id).filter { !$0.isEmpty })
                if var t = (try? await search(v.title + " " + (v.artists.first?.name ?? ""), songs: true))?.songs.first(where: { $0.title == v.title && $0.artists.contains { ids.contains($0.id ?? "-") } }) { t.album = v.album; p.songs[i] = t }
            }
        }
        return p
    }
    /// What YouTube plays after a song: studio songs only.
    static func upNext(_ id: String) async throws -> [WTrack] {
        queue(try await ask("next", ["videoId": id, "playlistId": "RDAMVM" + id, "isAudioOnly": true])).filter { $0.id == id || $0.videoType == "song" }
    }

    // MARK: Words

    private static func get(_ url: String) async -> Data? {
        guard let u = URL(string: url) else { return nil }
        var r = URLRequest(url: u); r.setValue("Shir (personal kosher music app)", forHTTPHeaderField: "User-Agent"); r.timeoutInterval = 10
        guard let (d, resp) = try? await session.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return d
    }
    private static func code(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
    /// Two open lyrics collections, with the same checks as on the iPhone. Lines with their times first.
    static func words(title: String, artists: [String], seconds: Double) async -> (synced: String?, plain: String?)? {
        guard let who = artists.first, !who.isEmpty else { return nil }
        let t = (title, artists, seconds)
        async let a = lrclib(who, t), b = lrcRed(who, t)
        let l = [await a, await b].compactMap { $0 }.filter { LyricsRules.clean(($0.synced ?? "") + " " + ($0.plain ?? "")) }
        return l.first { $0.synced != nil } ?? l.first
    }
    private static func lrclib(_ who: String, _ t: (title: String, artists: [String], seconds: Double)) async -> (synced: String?, plain: String?)? {
        struct Hit: Decodable { var trackName: String?; var artistName: String?; var duration: Double?; var syncedLyrics: String?; var plainLyrics: String? }
        guard let d = await get("https://lrclib.net/api/search?q=" + code(t.title + " " + who)), let l = try? JSONDecoder().decode([Hit].self, from: d) else { return nil }
        let fit = l.filter { LyricsRules.same($0.trackName ?? "", $0.artistName ?? "", $0.duration ?? 0, as: t) }
        return (fit.first { $0.syncedLyrics?.isEmpty == false } ?? fit.first { $0.plainLyrics?.isEmpty == false }).map { ($0.syncedLyrics.flatMap { $0.isEmpty ? nil : $0 }, $0.plainLyrics) }
    }
    private static func lrcRed(_ who: String, _ t: (title: String, artists: [String], seconds: Double)) async -> (synced: String?, plain: String?)? {
        struct Hit: Decodable { var isrc: String?; var title: String?; var artist: String?; var duration: Double? }
        struct Hits: Decodable { var hits: [Hit]? }
        guard let d = await get("https://lrc.red/search.json?q=" + code(t.title + " " + who)), let l = try? JSONDecoder().decode(Hits.self, from: d).hits else { return nil }
        guard let id = l.first(where: { $0.isrc != nil && LyricsRules.same($0.title ?? "", $0.artist ?? "", $0.duration ?? 0, as: t) })?.isrc, let w = await get("https://lrc.red/s/\(code(id)).lrc") else { return nil }
        let lines = String(decoding: w, as: UTF8.self).components(separatedBy: "\n"), timed = lines.filter { $0.range(of: #"^\[\d+:\d"#, options: .regularExpression) != nil }
        return timed.isEmpty ? (nil, lines.filter { !$0.hasPrefix("[") }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)) : (timed.joined(separator: "\n"), nil)
    }

    // MARK: Reading the answers

    /// Every part of an answer with this name, in the order of the page. It doesn't look inside the parts it finds.
    static func parts(_ n: Any?, _ names: Set<String>) -> [(name: String, it: J)] {
        if let l = n as? [Any] { return l.flatMap { parts($0, names) } }
        guard let d = n as? J else { return [] }
        if let k = d.keys.first(where: { names.contains($0) }), let v = d[k] as? J { return [(k, v)] }
        // A dictionary has no order; the lists that make up a page sit in "contents" and the like, one per level.
        return d.keys.sorted().flatMap { ["trackingParams", "menu", "responseContext", "overlay", "playlistItemData"].contains($0) ? [] : parts(d[$0], names) }
    }
    private static func dig(_ n: Any?, _ path: String...) -> Any? {
        var x = n
        for p in path { if let i = Int(p) { let l = x as? [Any]; x = l.flatMap { $0.indices.contains(i) ? $0[i] : nil } } else { x = (x as? J)?[p] } }
        return x
    }
    private static func runs(_ n: Any?) -> [J] { (dig(n, "runs") as? [J]) ?? [] }
    static func text(_ n: Any?) -> String { runs(n).map { $0["text"] as? String ?? "" }.joined() }
    private static func page(_ run: J) -> String { dig(run, "navigationEndpoint", "browseEndpoint", "browseId") as? String ?? "" }
    private static func thumb(_ n: Any?) -> String {
        for (_, t) in parts(n, ["thumbnail", "foregroundThumbnail"]) {
            if let l = t["thumbnails"] as? [J] { return l.last?["url"] as? String ?? "" }
            let x = thumb(t); if !x.isEmpty { return x }
        }
        return ""
    }
    private static func seconds(_ s: String) -> Int? {
        let p = s.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
        guard (2...3).contains(p.count), !p.contains(nil) else { return nil }
        return p.reduce(0) { $0 * 60 + $1! }
    }
    private static func placeholder(_ s: String) -> Bool { ["n/a", "unknown"].contains(s.trimmingCharacters(in: .whitespaces).lowercased()) }
    private static let kinds: Set<String> = ["song", "video", "single", "album", "ep", "artist", "playlist", "episode", "podcast"]
    /// The singers in a line of text: the ones with a page of their own, otherwise from the words ("Artist • Album • 4:14").
    private static func singers(_ r: [J]) -> [WTrack.Ref] {
        let linked = r.filter { page($0).hasPrefix("UC") }.map { WTrack.Ref(name: $0["text"] as? String ?? "", id: page($0)) }.filter { !$0.name.isEmpty && !placeholder($0.name) }
        if !linked.isEmpty { return linked }
        let line = r.map { $0["text"] as? String ?? "" }.joined().components(separatedBy: " • ").map { $0.trimmingCharacters(in: .whitespaces) }
        let name = kinds.contains((line.first ?? "").lowercased()) ? (line.count > 1 ? line[1] : "") : line.first ?? ""
        guard !name.isEmpty, seconds(name) == nil, name.range(of: #"^(19|20)\d\d$|\d\S* (views|plays)$"#, options: .regularExpression) == nil else { return [] }
        return name.replacingOccurrences(of: " & ", with: ",").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !placeholder($0) }.map { WTrack.Ref(name: $0, id: "") }
    }
    private static func watch(_ n: Any?) -> (id: String, video: Bool)? {
        guard let w = parts(n, ["watchEndpoint"]).first?.it, let id = w["videoId"] as? String, id.count == 11 else { return nil }
        let t = dig(w, "watchEndpointMusicSupportedConfigs", "watchEndpointMusicConfig", "musicVideoType") as? String ?? ""
        return (id, !t.isEmpty && !t.hasSuffix("ATV"))
    }
    /// EKEV put this one out under his earlier name, "Gavriel", which other people use too: it's his (as in entry.js).
    private static func his(_ id: String, _ a: [WTrack.Ref]) -> [WTrack.Ref] { id == "YPYjUs99I-U" ? [WTrack.Ref(name: "EKEV", id: "UCVlfqjN9vvYNKUFGF8AnaTw")] : a }

    /// Songs, albums and singers in search results or a page.
    static func found(in n: Any?) -> WSearch {
        var o = WSearch()
        for (name, x) in parts(n, ["musicCardShelfRenderer", "musicResponsiveListItemRenderer", "musicTwoRowItemRenderer"]) {
            switch name {
            case "musicCardShelfRenderer":           // the big "top result", with some more under it
                let t = text(x["title"]), id = runs(x["title"]).first.map(page) ?? "", sub = runs(x["subtitle"])
                if id.hasPrefix("UC") { o.artists.append(WArtist(id: id, name: t, thumb: thumb(x["thumbnail"]))) }
                else if id.hasPrefix("MPRE") { o.albums.append(WAlbum(id: id, title: t, artists: singers(sub), year: year(sub), thumb: thumb(x["thumbnail"]))) }
                else if let w = watch(x["title"]) { o.songs.append(WTrack(id: w.id, title: t, artists: his(w.id, singers(sub)), album: album(sub), thumb: thumb(x["thumbnail"]), duration: length(sub), videoType: w.video ? "video" : "song")) }
                let more = found(in: x["contents"]); o.songs += more.songs; o.albums += more.albums; o.artists += more.artists
            case "musicResponsiveListItemRenderer":
                let id = dig(x, "navigationEndpoint", "browseEndpoint", "browseId") as? String ?? "", c = columns(x), sub = c.dropFirst().flatMap { $0 }
                if id.hasPrefix("MPRE") { o.albums.append(WAlbum(id: id, title: c.first.map(join) ?? "", artists: singers(sub), year: year(sub), thumb: thumb(x["thumbnail"]))) }
                else if id.hasPrefix("UC") { o.artists.append(WArtist(id: id, name: c.first.map(join) ?? "", thumb: thumb(x["thumbnail"]))) }
                else if let s = song(x) { o.songs.append(s) }
            default:
                let id = dig(x, "navigationEndpoint", "browseEndpoint", "browseId") as? String ?? "", sub = runs(x["subtitle"]), t = text(x["title"])
                if id.hasPrefix("MPRE") { o.albums.append(WAlbum(id: id, title: t, artists: sub.filter { page($0).hasPrefix("UC") }.map { WTrack.Ref(name: $0["text"] as? String ?? "", id: page($0)) }, year: year(sub), thumb: thumb(x["thumbnailRenderer"]))) }
                else if id.hasPrefix("UC") { o.artists.append(WArtist(id: id, name: t, thumb: thumb(x["thumbnailRenderer"]))) }
            }
        }
        var had = Set<String>(); func once(_ id: String) -> Bool { had.insert(id).inserted }
        o.songs = o.songs.filter { once($0.id) }; o.albums = o.albums.filter { once($0.id) }; o.artists = o.artists.filter { once($0.id) }
        return o
    }
    private static func join(_ r: [J]) -> String { r.map { $0["text"] as? String ?? "" }.joined() }
    private static func columns(_ x: J) -> [[J]] { (x["flexColumns"] as? [J] ?? []).map { runs(dig($0, "musicResponsiveListItemFlexColumnRenderer", "text")) } }
    private static func year(_ r: [J]) -> String { r.compactMap { $0["text"] as? String }.last { $0.range(of: #"^\s*(19|20)\d\d\s*$"#, options: .regularExpression) != nil }?.trimmingCharacters(in: .whitespaces) ?? "" }
    private static func album(_ r: [J]) -> WTrack.AlbumRef? { r.first { page($0).hasPrefix("MPRE") }.map { WTrack.AlbumRef(id: page($0), name: $0["text"] as? String) } }
    private static func length(_ r: [J]) -> Int { r.compactMap { ($0["text"] as? String).flatMap(seconds) }.last ?? 0 }
    private static func song(_ x: J) -> WTrack? {
        let c = columns(x), sub = c.dropFirst().flatMap { $0 }
        guard let first = c.first, let w = watch(first) ?? watch(x["overlay"]) ?? (dig(x, "playlistItemData", "videoId") as? String).map({ ($0, false) }) else { return nil }
        let fixed = (x["fixedColumns"] as? [J] ?? []).flatMap { runs(dig($0, "musicResponsiveListItemFixedColumnRenderer", "text")) }
        // The singers are in the second column; the others hold the album and how often it was played.
        return WTrack(id: w.id, title: join(first), artists: his(w.id, singers(c.count > 1 ? c[1] : [])), album: album(sub), thumb: thumb(x["thumbnail"]), duration: length(fixed.isEmpty ? sub : fixed), videoType: w.video ? "video" : "song")
    }
    static func artistPage(_ n: Any?) -> WArtistPage? {
        guard let h = parts(dig(n, "header"), ["musicImmersiveHeaderRenderer", "musicVisualHeaderRenderer", "musicHeaderRenderer"]).first?.it else { return nil }
        let c = dig(n, "contents"), shelf = parts(c, ["musicShelfRenderer", "musicCarouselShelfRenderer"]).first { $0.name == "musicShelfRenderer" }?.it
        // Of the rows sideways only the albums: videos carry just the main singer, so a duet couldn't be judged.
        return WArtistPage(name: text(h["title"]), thumb: thumb(h["thumbnail"] ?? h["foregroundThumbnail"]), songs: shelf.map { found(in: $0).songs.filter { $0.videoType != "video" } } ?? [], albums: found(in: c).albums)
    }
    static func albumPage(_ n: Any?, _ id: String) -> WAlbumPage? {
        let c = dig(n, "contents")
        guard let h = parts(c, ["musicResponsiveHeaderRenderer"]).first?.it ?? parts(dig(n, "header"), ["musicDetailHeaderRenderer"]).first?.it else { return nil }
        let title = text(h["title"]), strap = runs(h["straplineTextOne"]), art = strap.isEmpty ? singers(runs(h["subtitle"])) : strapped(strap), pic = thumb(h["thumbnail"])
        let shelf = parts(c, ["musicShelfRenderer"]).first?.it
        let songs = (shelf.map { found(in: $0).songs } ?? []).map { s in var s = s; if s.artists.isEmpty { s.artists = his(s.id, art) }; if s.thumb.isEmpty { s.thumb = pic }; s.album = WTrack.AlbumRef(id: id, name: title); return s }
        return WAlbumPage(title: title, artists: art, year: year(runs(h["subtitle"])), thumb: pic, songs: songs)
    }
    /// Small labels have the artist as plain words without a page: then those, or the kosher filter would hide every song on it.
    private static func strapped(_ r: [J]) -> [WTrack.Ref] {
        let linked = r.filter { page($0).hasPrefix("UC") }.map { WTrack.Ref(name: $0["text"] as? String ?? "", id: page($0)) }
        if !linked.isEmpty { return linked }
        return join(r).replacingOccurrences(of: " • ", with: ",").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0.lowercased() != "various artists" && !placeholder($0) }.map { WTrack.Ref(name: $0, id: "") }
    }
    static func queue(_ n: Any?) -> [WTrack] {
        parts(n, ["playlistPanelVideoWrapperRenderer", "playlistPanelVideoRenderer"]).compactMap { name, x in
            // YouTube pairs a song with its music video; of a pair, the song.
            let both = name == "playlistPanelVideoRenderer" ? [x] : parts([x["primaryRenderer"] ?? [:], x["counterpart"] ?? []], ["playlistPanelVideoRenderer"]).map(\.it)
            let l = both.compactMap { v -> WTrack? in
                guard let id = v["videoId"] as? String else { return nil }
                let by = runs(v["longBylineText"]), video = watch(v["navigationEndpoint"])?.video ?? false
                return WTrack(id: id, title: text(v["title"]), artists: his(id, singers(by)), album: album(by), thumb: thumb(["thumbnail": v["thumbnail"] ?? [:]]), duration: seconds(text(v["lengthText"])) ?? 0, videoType: video ? "video" : "song")
            }
            return l.first { $0.videoType == "song" } ?? l.first
        }
    }
}
