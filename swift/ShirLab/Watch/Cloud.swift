import Foundation
import ShirKosher
import Security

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
    var song: Song {
        var s = Song(id: id, title: title, artist: artists.map(\.name).joined(separator: ", "), art: Cloud.art(thumb), dur: duration ?? 0)
        s.artistId = artists.first { !($0.id ?? "").isEmpty }?.id; s.albumId = album?.id; s.albumName = album?.name; s.videoType = videoType
        return s
    }
}
struct WAlbum: Codable, Hashable, Identifiable { var id: String; var title: String; var artists: [WTrack.Ref]; var year: String?; var thumb: String }
struct WArtist: Codable, Hashable, Identifiable { var id: String; var name: String; var thumb: String }
struct WSearch: Codable { var songs: [WTrack] = []; var albums: [WAlbum] = []; var artists: [WArtist] = [] }
struct WAlbumPage: Codable { var title: String; var artists: [WTrack.Ref]; var year: String; var thumb: String; var songs: [WTrack] }
struct WArtistPage: Codable { var name: String; var thumb: String; var songs: [WTrack]; var albums: [WAlbum] }

/// The Watch on its own: your Shir account (handed over by the iPhone once), the library synced from it,
/// and Shir's streaming server (on Raphael's Pi) for browsing, searching and playing without the iPhone.
@MainActor final class Cloud: ObservableObject {
    static let shared = Cloud()
    nonisolated static let server = "https://shir.number11pool.xyz"
    private let apiKey = "AIzaSyA1u1HqDb_R6izO1ABS0-LK3fiWZFQ2cxA"

    @Published private(set) var uid: String? = UserDefaults.standard.string(forKey: "w.uid")
    @Published private(set) var email: String? = UserDefaults.standard.string(forKey: "w.email")
    @Published private(set) var liked: [Song] = []
    @Published private(set) var recent: [Song] = []
    @Published private(set) var playlists: [(id: String, name: String, songs: [Song])] = []
    @Published private(set) var artists: [WArtist] = []
    @Published private(set) var synced: Date?
    @Published var offline = false
    var signedIn: Bool { uid != nil && Keychain.get("w.refresh") != nil }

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
        if uid != u { uid = u; UserDefaults.standard.set(u, forKey: "w.uid"); Task { await syncLibrary() } }
        email = a["email"] as? String; UserDefaults.standard.set(email, forKey: "w.email")
    }
    func signOut() {
        uid = nil; idToken = nil; Keychain.delete("w.refresh"); liked = []; recent = []; playlists = []; artists = []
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
        var r = URLRequest(url: c.url!); r.timeoutInterval = 30
        r.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        do {
            let (d, resp) = try await URLSession.shared.data(for: r)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else { throw URLError(code == 401 ? .userAuthenticationRequired : .badServerResponse) }
            offline = false
            return try JSONDecoder().decode(T.self, from: d)
        } catch { if (error as? URLError)?.code != .userAuthenticationRequired { offline = true }; throw error }
    }
    /// Where the Watch streams a song from (the token rides in the address, as AVPlayer can't add headers).
    func audioURL(_ id: String) async throws -> URL {
        URL(string: "\(Self.server)/audio/\(id).m4a?t=\(try await token())")!
    }

    // MARK: Kosher filter (same rules as the iPhone app)

    func ok(_ t: WTrack) -> Bool {
        if t.videoType == "video" { return false }
        return kosher.allowsSong(KosherSong(id: t.id, title: t.title, artists: t.artists.map(\.name), musicVideoType: t.videoType, artistIds: t.artists.map { $0.id ?? "" }))
    }
    func ok(_ a: WAlbum) -> Bool { kosher.allows(.album(KosherAlbum(id: a.id, title: a.title, artists: a.artists.map(\.name), artistIds: a.artists.map { $0.id ?? "" }))) }
    func ok(_ a: WArtist) -> Bool { kosher.allows(.artist(name: a.name, id: a.id)) }

    func search(_ q: String) async throws -> WSearch {
        async let all = call("search", ["q": q], as: WSearch.self)
        async let songs = call("search", ["q": q, "type": "song"], as: WSearch.self)
        var r = try await all
        let more = (try? await songs) ?? WSearch()
        let have = Set(r.songs.map(\.id)); r.songs += more.songs.filter { !have.contains($0.id) }
        r.songs = r.songs.filter(ok); r.albums = r.albums.filter(ok); r.artists = r.artists.filter(ok)
        return r
    }
    func album(_ id: String) async throws -> WAlbumPage {
        var p = try await call("album", ["id": id], as: WAlbumPage.self); p.songs = p.songs.filter(ok); return p
    }
    func artist(_ id: String) async throws -> WArtistPage {
        var p = try await call("artist", ["id": id], as: WArtistPage.self); p.songs = p.songs.filter(ok); p.albums = p.albums.filter(ok); return p
    }
    func radio(_ id: String) async -> [Song] {
        ((try? await call("upnext", ["id": id], as: [WTrack].self)) ?? []).filter(ok).map(\.song)
    }

    // MARK: Library (same account document the iPhone syncs: users/{uid} in Firestore)

    private var docURL: URL? { uid.map { URL(string: "https://firestore.googleapis.com/v1/projects/shir-admin/databases/(default)/documents/users/\($0)")! } }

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
