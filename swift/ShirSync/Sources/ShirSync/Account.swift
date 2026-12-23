import Foundation
import Security

struct LibPlaylist: Codable, Identifiable, Hashable { var id: String; var name: String; var tracks: [Track] }

/// Your Shir account: only reads your library, never changes it. If Shir is on this phone and signed in, so is Shir Sync.
@MainActor final class Account: ObservableObject {
    static let shared = Account()
    private let key = "AIzaSyA1u1HqDb_R6izO1ABS0-LK3fiWZFQ2cxA"     // Shir's public web key; the server's rules decide access
    struct Lib: Codable { var liked: [Track] = []; var playlists: [LibPlaylist] = []; var downloads: [Track] = []; var followed: [ArtistItem] = [] }
    @Published private(set) var lib = Lib()
    @Published private(set) var email: String?
    @Published private(set) var checked = false
    @Published private(set) var loading = false
    @Published private(set) var verified = true
    private var uid = "", token = "", until = Date.distantPast
    var signedIn: Bool { email != nil }
    init() {
        email = UserDefaults.standard.string(forKey: "email"); uid = UserDefaults.standard.string(forKey: "uid") ?? ""
        if email != nil { checked = true }
        Task {
            if Self.get("shirSyncToken") == nil, !UserDefaults.standard.bool(forKey: "signedOut"), let t = Self.get("shirRefreshToken") { Self.set(t, "shirSyncToken") }
            await refresh(); checked = true
        }
    }
    private func post(_ u: String, _ body: Data, _ type: String) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: u + "?key=" + key)!); r.httpMethod = "POST"; r.httpBody = body; r.setValue(type, forHTTPHeaderField: "Content-Type"); r.timeoutInterval = 15
        let (d, _) = try await URLSession.shared.data(for: r); let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
        if let e = (j["error"] as? [String: Any])?["message"] as? String {
            if u.contains("securetoken") { if e.contains("INVALID") || e.contains("EXPIRED") || e.contains("DISABLED") || e.contains("NOT_FOUND") { throw SignedOut() }; throw Fail("Couldn't reach your account.") }
            if e.contains("INVALID") || e.contains("NOT_FOUND") { throw Fail("Email or password is wrong.") }
            throw Fail(e.contains("TOO_MANY") ? "Too many tries. Wait a few minutes and try again." : "Couldn't sign in. Try again.")
        }
        return j
    }
    private struct SignedOut: Error {}
    private func auth(_ m: String, _ b: [String: Any]) async throws -> [String: Any] { try await post("https://identitytoolkit.googleapis.com/v1/accounts:" + m, JSONSerialization.data(withJSONObject: b), "application/json") }
    func signIn(_ e: String, _ p: String) async throws {
        let j = try await auth("signInWithPassword", ["email": e, "password": p, "returnSecureToken": true])
        guard let t = j["idToken"] as? String, let r = j["refreshToken"] as? String, let id = j["localId"] as? String else { throw Fail("Couldn't sign in. Try again.") }
        Self.set(r, "shirSyncToken"); token = t; until = Date().addingTimeInterval(3300); save(id, j["email"] as? String ?? e)
        UserDefaults.standard.set(false, forKey: "signedOut"); await refresh()
    }
    func reset(_ e: String) async throws { _ = try await auth("sendOobCode", ["requestType": "PASSWORD_RESET", "email": e]) }
    private func save(_ id: String, _ e: String) { uid = id; email = e; UserDefaults.standard.set(id, forKey: "uid"); UserDefaults.standard.set(e, forKey: "email") }
    private func forget() {
        Self.delete("shirSyncToken"); token = ""; until = .distantPast; uid = ""; email = nil; lib = Lib()
        UserDefaults.standard.removeObject(forKey: "uid"); UserDefaults.standard.removeObject(forKey: "email")
    }
    func signOut() { forget(); UserDefaults.standard.set(true, forKey: "signedOut") }     // Shir itself stays signed in
    func refresh() async {
        guard let r = Self.get("shirSyncToken") else { email = nil; return }
        guard !loading else { return }
        loading = true; defer { loading = false }
        do {
            if Date() > until {
                let j = try await post("https://securetoken.googleapis.com/v1/token", Data("grant_type=refresh_token&refresh_token=\(r)".utf8), "application/x-www-form-urlencoded")
                guard let t = j["id_token"] as? String else { throw Fail("Couldn't reach your account.") }
                token = t; until = Date().addingTimeInterval(3300)
            }
            let u = ((try await auth("lookup", ["idToken": token]))["users"] as? [[String: Any]])?.first
            guard let id = u?["localId"] as? String else { return }
            save(id, u?["email"] as? String ?? email ?? ""); verified = u?["emailVerified"] as? Bool ?? false
            var q = URLRequest(url: URL(string: "https://firestore.googleapis.com/v1/projects/shir-admin/databases/(default)/documents/users/" + id)!)
            q.setValue("Bearer " + token, forHTTPHeaderField: "Authorization"); q.cachePolicy = .reloadIgnoringLocalCacheData
            let (d, _) = try await URLSession.shared.data(for: q)
            if let f = ((try JSONSerialization.jsonObject(with: d)) as? [String: Any])?["fields"] as? [String: Any], let s = (f["library"] as? [String: Any])?["stringValue"] as? String,
               let l = try? JSONDecoder().decode(Lib.self, from: Data(s.utf8)) { lib = l }
        } catch is SignedOut { forget() } catch { Backend.shared.addLog("account: \(error.localizedDescription)") }
    }
    /// Every song played in Shir on this account (users/{uid}/plays, which only you can read), with when.
    func plays() async -> [(Track, Double)]? {
        guard Self.get("shirSyncToken") != nil else { return nil }
        for _ in 0..<60 where loading { try? await Task.sleep(nanoseconds: 250_000_000) }      // still signing in at launch
        if token.isEmpty { await refresh() }
        guard !uid.isEmpty, !token.isEmpty else { return nil }
        let iso = ISO8601DateFormatter(), frac = ISO8601DateFormatter(); frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var out: [(Track, Double)] = [], page: String?
        for _ in 0..<20 {
            var c = URLComponents(string: "https://firestore.googleapis.com/v1/projects/shir-admin/databases/(default)/documents/users/\(uid)/plays")!
            c.queryItems = [URLQueryItem(name: "pageSize", value: "300")] + (page.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? [])
            var r = URLRequest(url: c.url!); r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            guard let (d, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200, let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
                Backend.shared.addLog("plays couldn't be read"); return out.isEmpty ? nil : out }
            for doc in j["documents"] as? [[String: Any]] ?? [] {
                guard let f = doc["fields"] as? [String: Any] else { continue }
                func str(_ k: String) -> String { (f[k] as? [String: Any])?["stringValue"] as? String ?? "" }
                func list(_ k: String) -> [String] { (((f[k] as? [String: Any])?["arrayValue"] as? [String: Any])?["values"] as? [[String: Any]] ?? []).compactMap { $0["stringValue"] as? String } }
                let id = str("songId"), when = (f["at"] as? [String: Any])?["timestampValue"] as? String ?? ""
                guard !id.isEmpty, let at = frac.date(from: when) ?? iso.date(from: when) else { continue }
                let ids = list("artistIds"), al = str("albumId")
                out.append((Track(id: id, title: str("title"), artists: list("artists").enumerated().map { ArtistRef(name: $1, id: ids.indices.contains($0) ? ids[$0] : "") },
                    album: al.isEmpty ? nil : AlbumRef(id: al, name: str("album")), thumb: str("art"), duration: Int((f["length"] as? [String: Any])?["integerValue"] as? String ?? "0") ?? 0, videoType: nil), at.timeIntervalSince1970))
            }
            page = j["nextPageToken"] as? String; if page == nil { break }
        }
        Backend.shared.addLog("plays: \(out.count) read"); return out
    }
    #if DEBUG
    func demo(_ l: Lib) { email = "demo@shir"; lib = l; checked = true; verified = true }
    #endif
    private static func q(_ k: String) -> [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrAccount: k] }
    static func get(_ k: String) -> String? {
        var o: AnyObject?; var a = q(k); a[kSecReturnData] = true; a[kSecMatchLimit] = kSecMatchLimitOne
        return SecItemCopyMatching(a as CFDictionary, &o) == errSecSuccess ? (o as? Data).map { String(decoding: $0, as: UTF8.self) } : nil
    }
    static func set(_ v: String, _ k: String) { delete(k); var a = q(k); a[kSecValueData] = Data(v.utf8); a[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock; SecItemAdd(a as CFDictionary, nil) }
    static func delete(_ k: String) { SecItemDelete(q(k) as CFDictionary) }
}
