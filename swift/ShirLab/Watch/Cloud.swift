import Foundation
import ShirKosher
import Security

extension WTrack {
    var song: Song {
        var s = Song(id: id, title: title, artist: artists.map(\.name).joined(separator: ", "), art: Cloud.art(thumb), dur: duration ?? 0)
        s.artistId = artists.first { !($0.id ?? "").isEmpty }?.id; s.albumId = album?.id; s.albumName = album?.name; s.videoType = videoType
        return s
    }
}

/// The Watch on its own: your Shir account (handed over by the iPhone once), the library synced from it,
/// and the iPhone when it's near, else YouTube Music itself, for browsing, searching (Music.swift) and the songs (Direct.swift). There's no server of ours in it; the
/// one that used to do this is only asked when YouTube doesn't answer the Watch, and nothing waits long for it.
@MainActor final class Cloud: ObservableObject {
    static let shared = Cloud()
    nonisolated static let server = "https://music.shir.invalid"
    private let apiKey = "shir-web-key"

    @Published private(set) var uid: String? = UserDefaults.standard.string(forKey: "w.uid")
    @Published private(set) var email: String? = UserDefaults.standard.string(forKey: "w.email")
    @Published private(set) var liked: [Song] = []
    @Published private(set) var recent: [Song] = []
    @Published private(set) var playlists: [(id: String, name: String, songs: [Song])] = []
    @Published private(set) var artists: [WArtist] = []
    @Published private(set) var synced: Date?
    @Published var offline = false
    #if DEBUG
    nonisolated static let testing = ProcessInfo.processInfo.arguments.contains("-playtest")
    #else
    nonisolated static let testing = false
    #endif
    #if DEBUG
    func demo(_ s: [Song]) {
        liked = s; recent = s; playlists = [("1", "Shabbos", s), ("2", "Kumzitz", s)]
        artists = [WArtist(id: "1", name: "Zusha", thumb: Demo.art), WArtist(id: "2", name: "Beri Weber", thumb: Demo.art)]; shown = true
    }
    private var shown = false
    func demoAccount() { uid = "test" }
    #else
    private let shown = false
    #endif
    var signedIn: Bool { shown || Self.testing || uid != nil && Keychain.get("w.refresh") != nil }

    private var idToken: String?
    private var expiry = Date.distantPast
    private var rawLibrary: [String: Any] = [:]
    let kosher: KosherWhitelist

    init() {
        kosher = KosherWhitelist(settings: UserDefaultsKosherSettings())
        kosher.autoRefresh = false
        if let d = UserDefaults.standard.data(forKey: "w.library") { decodeLibrary(d) }
        Task { await kosher.rules.refresh(); kosher.rulesChanged() }
    }
    nonisolated static func art(_ s: String, _ size: Int = 240) -> String {
        let r = s.replacingOccurrences(of: #"=w\d+-h\d+"#, with: "=w\(size)-h\(size)", options: .regularExpression)
        return r.hasPrefix("//") ? "https:" + r : r
    }

    // MARK: Account (the iPhone sends it over once)

    func takeAuth(_ a: [String: Any]?) {
        guard let a, let rt = a["refresh"] as? String, let u = a["uid"] as? String else {
            if a != nil { signOut() }; return
        }
        if Keychain.get("w.refresh") != rt { Keychain.set(rt, "w.refresh"); idToken = nil }
        if uid != u { rawLibrary = [:]; liked = []; recent = []; playlists = []; artists = []; UserDefaults.standard.removeObject(forKey: "w.library"); uid = u; UserDefaults.standard.set(u, forKey: "w.uid"); Task { await syncLibrary() } }
        email = a["email"] as? String; UserDefaults.standard.set(email, forKey: "w.email")
    }
    func signOut() {
        uid = nil; idToken = nil; rawLibrary = [:]; Keychain.delete("w.refresh"); liked = []; recent = []; playlists = []; artists = []
        for k in ["w.uid", "w.email", "w.library"] { UserDefaults.standard.removeObject(forKey: k) }
    }
    func token() async throws -> String {
        if let t = idToken, Date() < expiry { return t }
        guard let rt = Keychain.get("w.refresh") else { throw URLError(.userAuthenticationRequired) }
        var r = URLRequest(url: URL(string: "https://securetoken.googleapis.com/v1/token?key=\(apiKey)")!)
        r.httpMethod = "POST"; r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = "grant_type=refresh_token&refresh_token=\(rt)".data(using: .utf8)
        let (d, _) = try await URLSession.shared.data(for: r)
        guard let j = try JSONSerialization.jsonObject(with: d) as? [String: Any], let t = j["id_token"] as? String else { throw URLError(.userAuthenticationRequired) }
        idToken = t; expiry = Date().addingTimeInterval(3000)
        if let n = j["refresh_token"] as? String { Keychain.set(n, "w.refresh") }
        return t
    }

    // MARK: Server

    func call<T: Decodable>(_ fn: String, _ q: [String: String], as: T.Type) async throws -> T {
        var c = URLComponents(string: "\(Self.server)/api/\(fn)")!
        c.queryItems = q.map { URLQueryItem(name: $0.key, value: $0.value) }
        var r = URLRequest(url: c.url!); r.timeoutInterval = 10
        r.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        do {
            let (d, resp) = try await URLSession.shared.data(for: r)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else { throw URLError(code == 401 ? .userAuthenticationRequired : .badServerResponse) }
            return try JSONDecoder().decode(T.self, from: d)
        } catch { throw error }
    }
    /// From the iPhone when it's near (it knows more); otherwise from YouTube; from the old server if YouTube doesn't answer.
    private func ask<T: Decodable>(_ fn: String, _ q: [String: String], _ direct: () async throws -> T) async throws -> T {
        if let v = await Phone.shared.ask(fn, q, within: 3, as: T.self) { offline = false; return v }
        do { let v = try await direct(); offline = false; return v }
        catch {
            if (error as? URLError)?.code == .notConnectedToInternet { offline = true; throw error }
            do { let v = try await call(fn, q, as: T.self); offline = false; return v } catch { offline = true; throw error }
        }
    }
    /// The backup when YouTube doesn't answer the Watch (the token rides in the address, as AVPlayer can't add headers).
    /// `why`: what went wrong with YouTube, for the server's log.
    func audioURL(_ id: String, why: String = "") async throws -> URL {
        let w = why.prefix(160).addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return URL(string: "\(Self.server)/audio/\(id).m4a?t=\(try await token())" + (w.isEmpty ? "" : "&why=\(w)"))!
    }

    // MARK: Kosher filter (same rules as the iPhone app)

    func ok(_ t: WTrack) -> Bool {
        if t.videoType == "video" { return false }
        return kosher.allowsSong(KosherSong(id: t.id, title: t.title, artists: t.artists.map(\.name), musicVideoType: t.videoType, artistIds: t.artists.map { $0.id ?? "" }))
    }
    func ok(_ a: WAlbum) -> Bool { kosher.allows(.album(KosherAlbum(id: a.id, title: a.title, artists: a.artists.map(\.name), artistIds: a.artists.map { $0.id ?? "" }))) }
    func ok(_ a: WArtist) -> Bool { kosher.allows(.artist(name: a.name, id: a.id)) }

    func search(_ q: String) async throws -> WSearch {
        async let ups: Void = WatchUploads.shared.load()
        async let all = ask("search", ["q": q]) { try await Music.search(q, songs: false) }
        async let songs = ask("search", ["q": q, "type": "song"]) { try await Music.search(q, songs: true) }
        var r = try await all
        let more = (try? await songs) ?? WSearch(); await ups
        // The list of songs says who sings; among the mixed results some come without that, and can't be judged.
        let full = Dictionary(more.songs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        r.songs = r.songs.map { full[$0.id] ?? $0 }.filter { !$0.artists.isEmpty }
        let have = Set(r.songs.map(\.id)); r.songs += more.songs.filter { !have.contains($0.id) }
        let mine = WatchUploads.shared.search(q)
        r.songs = (mine.songs + r.songs).filter(ok); r.albums = (mine.albums + r.albums).filter(ok); r.artists = r.artists.filter(ok)
        return r
    }
    func album(_ id: String) async throws -> WAlbumPage {
        if id.hasPrefix("MPREup-") {
            await WatchUploads.shared.load()
            guard var p = WatchUploads.shared.album(id) else { throw URLError(.fileDoesNotExist) }
            p.songs = p.songs.filter(ok); return p
        }
        var p = try await ask("album", ["id": id]) { try await Music.album(id) }; p.songs = p.songs.filter(ok); return p
    }
    func artist(_ id: String) async throws -> WArtistPage {
        async let ups: Void = WatchUploads.shared.load()
        var p = try await ask("artist", ["id": id]) { try await Music.artist(id) }; await ups
        let mine = WatchUploads.shared.by(id, p.name)
        p.songs = (p.songs + mine.songs).filter(ok); p.albums = (mine.albums + p.albums).filter(ok); return p
    }
    func radio(_ id: String) async -> [Song] {
        if WatchUploads.isUpload(id) { return WatchUploads.shared.after(id).filter(ok).map(\.song) }
        return ((try? await ask("upnext", ["id": id]) { try await Music.upNext(id) }) ?? []).filter(ok).map(\.song)
    }
    func lyrics(_ s: Song) async -> Words? {
        struct Found: Decodable { var synced: String?; var plain: String? }
        if let f = await Phone.shared.ask("lyrics", ["id": s.id, "title": s.title, "artist": s.artist, "dur": String(s.dur)], within: 8, as: Found.self) {
            if let t = f.synced { let w = Words(synced: t); if !w.lines.isEmpty { return w } }
            if let p = f.plain, !p.isEmpty { return Words(plain: p) }
        }
        guard let f = await Music.words(title: s.title, artists: s.artist.components(separatedBy: ", "), seconds: Double(s.dur)) else { return nil }
        if let t = f.synced { let w = Words(synced: t); if !w.lines.isEmpty { return w } }
        return f.plain.flatMap { $0.isEmpty ? nil : Words(plain: $0) }
    }

    // MARK: Library (same account document the iPhone syncs: users/{uid} in Firestore)

    private var docURL: URL? { uid.map { URL(string: "https://firestore.googleapis.com/v1/projects/shir-project/databases/(default)/documents/users/\($0)")! } }

    func syncLibrary() async {
        guard let u = docURL, let t = try? await token() else { return }
        var r = URLRequest(url: u); r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization"); r.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (d, _) = try? await URLSession.shared.data(for: r),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let f = j["fields"] as? [String: Any],
              let lib = (f["library"] as? [String: Any])?["stringValue"] as? String else { return }
        let data = Data(lib.utf8)
        UserDefaults.standard.set(data, forKey: "w.library")
        decodeLibrary(data)
        synced = Date()
    }
    private func decodeLibrary(_ d: Data) {
        struct PL: Decodable { var id: String; var name: String; var tracks: [WTrack] }
        struct Lib: Decodable { var liked: [WTrack]?; var playlists: [PL]?; var recent: [WTrack]?; var followed: [WArtist]? }
        guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        rawLibrary = o
        guard let l = try? JSONDecoder().decode(Lib.self, from: d) else { return }
        liked = (l.liked ?? []).map(\.song); recent = (l.recent ?? []).map(\.song)
        playlists = (l.playlists ?? []).map { ($0.id, $0.name, $0.tracks.map(\.song)) }
        artists = l.followed ?? []
    }
    func isLiked(_ id: String) -> Bool { liked.contains { $0.id == id } }

    /// Like / unlike from the Watch: changes the account, so the iPhone and every other device get it too.
    func toggleLike(_ s: Song) async {
        guard var lib = rawLibrary as [String: Any]?, let u = docURL, let t = try? await token() else { return }
        var arr = lib["liked"] as? [[String: Any]] ?? []
        if arr.contains(where: { $0["id"] as? String == s.id }) { arr.removeAll { $0["id"] as? String == s.id } }
        else { arr.insert(Self.track(s), at: 0) }
        lib["liked"] = arr
        await write(lib, u, t)
    }
    /// Adds a song the Watch played to Recently played.
    func played(_ s: Song) async {
        guard var lib = rawLibrary as [String: Any]?, !lib.isEmpty, let u = docURL, let t = try? await token() else { return }
        var arr = lib["recent"] as? [[String: Any]] ?? []
        arr.removeAll { $0["id"] as? String == s.id }; arr.insert(Self.track(s), at: 0); lib["recent"] = Array(arr.prefix(50))
        await write(lib, u, t)
    }
    private func write(_ lib: [String: Any], _ u: URL, _ t: String) async {
        guard let data = try? JSONSerialization.data(withJSONObject: lib) else { return }
        let body: [String: Any] = ["fields": [
            "library": ["stringValue": String(decoding: data, as: UTF8.self)],
            "updatedAt": ["integerValue": String(Int64(Date().timeIntervalSince1970 * 1000))],
            "device": ["stringValue": "watch"], "email": ["stringValue": email ?? ""],
        ]]
        var r = URLRequest(url: u); r.httpMethod = "PATCH"
        r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization"); r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        if let (_, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode ?? 500 < 300 {
            UserDefaults.standard.set(data, forKey: "w.library"); decodeLibrary(data)
        }
    }
    nonisolated static func track(_ s: Song) -> [String: Any] {
        var d: [String: Any] = ["id": s.id, "title": s.title, "artists": s.artist.components(separatedBy: ", ").enumerated().map { i, n in ["name": n, "id": i == 0 ? (s.artistId ?? "") : ""] },
                                "thumb": s.art, "duration": s.dur]
        if let a = s.albumId { d["album"] = ["id": a, "name": s.albumName ?? ""] }
        if let v = s.videoType { d["videoType"] = v }
        return d
    }
}

/// A song's words, with the time of each line when known.
struct Words {
    struct Line { var t: Double; var text: String }
    var lines: [Line] = [], plain = ""
    init(plain: String) { self.plain = plain }
    init(synced: String) {
        for raw in synced.components(separatedBy: .newlines) {
            var rest = Substring(raw), times: [Double] = []
            while rest.hasPrefix("["), let e = rest.firstIndex(of: "]") {
                let p = rest[rest.index(after: rest.startIndex) ..< e].split(separator: ":")
                guard p.count == 2, let m = Double(p[0]), let s = Double(p[1]) else { break }
                times.append(m * 60 + s); rest = rest[rest.index(after: e)...]
            }
            let text = rest.replacingOccurrences(of: #"<\d+:\d+(\.\d+)?>"#, with: "", options: .regularExpression).replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespaces)
            lines += times.map { Line(t: $0, text: text) }
        }
        lines.sort { $0.t < $1.t }
    }
}

enum Keychain {
    static func set(_ v: String, _ k: String) {
        delete(k)
        SecItemAdd([kSecClass: kSecClassGenericPassword, kSecAttrAccount: k, kSecValueData: Data(v.utf8),
                    kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock] as CFDictionary, nil)
    }
    static func get(_ k: String) -> String? {
        var out: AnyObject?
        guard SecItemCopyMatching([kSecClass: kSecClassGenericPassword, kSecAttrAccount: k, kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne] as CFDictionary, &out) == errSecSuccess,
              let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func delete(_ k: String) { SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrAccount: k] as CFDictionary) }
}
