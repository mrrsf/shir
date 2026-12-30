import Foundation
import Security
import UIKit
import SwiftUI

/// Shir accounts (Firebase Authentication, email + password) and library sync (Firestore users/{uid}).
/// Everything goes through the plain REST APIs, so no Firebase SDK is needed. Each account can only read and
/// write its own users/{uid} document (Firestore rules). Password reset / verify emails are sent by Firebase.
@MainActor
final class Account: ObservableObject {
    static let shared = Account()
    private let apiKey = "shir-web-key"   // public web key; the rules decide access
    private let docBase = "https://firestore.googleapis.com/v1/projects/shir-project/databases/(default)/documents/users/"

    @Published private(set) var email: String?
    @Published private(set) var name: String? = UserDefaults.standard.string(forKey: "acctName")
    /// First letter for the round avatar (name, else email).
    var initial: String { String((name?.trimmingCharacters(in: .whitespaces).first ?? email?.first ?? "S")).uppercased() }
    /// A steady colour per account, like Spotify's avatars.
    var color: Color {
        let palette: [Color] = [Color(red: 0.11, green: 0.73, blue: 0.33), Color(red: 0.98, green: 0.55, blue: 0.2), Color(red: 0.55, green: 0.45, blue: 0.95),
                                Color(red: 0.95, green: 0.4, blue: 0.6), Color(red: 0.25, green: 0.7, blue: 0.95), Color(red: 0.95, green: 0.8, blue: 0.25)]
        let h = (uid ?? email ?? "s").unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff }
        return palette[h % palette.count]
    }
    @Published private(set) var uid: String?
    @Published private(set) var emailVerified = false
    /// The verified phone number; phoneMissing is only true once the account has been asked and has none.
    @Published private(set) var phone: String? = UserDefaults.standard.string(forKey: "acctPhone")
    @Published private(set) var phoneMissing = false
    @Published private(set) var phonePutOff = Date().timeIntervalSince1970 < UserDefaults.standard.double(forKey: "acctPhoneLater")
    @Published private(set) var syncing = false
    @Published private(set) var lastSync: Date?
    @Published var syncError: String?
    var signedIn: Bool { uid != nil }

    private var idToken: String?
    private var tokenExpiry = Date.distantPast
    private var lastRemoteStamp: Double = UserDefaults.standard.double(forKey: "acctLastRemoteStamp")
    private var pushTask: Task<Void, Never>?
    private var applyingRemote = false
    let deviceId: String = {
        if let d = UserDefaults.standard.string(forKey: "shirDeviceId") { return d }
        let d = UUID().uuidString; UserDefaults.standard.set(d, forKey: "shirDeviceId"); return d
    }()

    init() {
        email = UserDefaults.standard.string(forKey: "acctEmail")
        uid = UserDefaults.standard.string(forKey: "acctUid")
        emailVerified = UserDefaults.standard.bool(forKey: "acctVerified")
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Account.shared.pull() }
        }
        Task { @MainActor in
            Accounts.tidyUp()
            if self.signedIn {
                // Shir was closed in the middle of signing in: finish that first.
                if Gate.shared.pending { if await Gate.shared.pass() { await self.firstSync(); Connect.shared.start() } } else { await Gate.shared.ask() }
            }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            self.pull()
            while true { try? await Task.sleep(nanoseconds: 60_000_000_000); self.pull() }   // other phones' changes within a minute
        }
    }

    // MARK: Sign in / out

    struct AuthError: LocalizedError { let message: String; var errorDescription: String? { message } }

    private func authCall(_ method: String, _ body: [String: Any]) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "https://identitytoolkit.googleapis.com/v1/accounts:\(method)?key=\(apiKey)")!)
        r.httpMethod = "POST"; r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (d, _) = try await URLSession.shared.data(for: r)
        let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
        if let e = j["error"] as? [String: Any] { throw AuthError(message: Self.friendly(e["message"] as? String ?? "Something went wrong")) }
        return j
    }
    static func friendly(_ code: String) -> String {
        switch code.components(separatedBy: " ").first ?? code {
        case "ADMIN_ONLY_OPERATION", "OPERATION_NOT_ALLOWED": return "Shir is by invitation only. Ask the person who gave it to you to let you in."
        case "EMAIL_EXISTS": return "There's already an account with this email. Sign in instead."
        case "EMAIL_NOT_FOUND", "INVALID_LOGIN_CREDENTIALS", "INVALID_PASSWORD": return "Email or password is wrong."
        case "WEAK_PASSWORD": return "Use a password of at least 6 characters."
        case "INVALID_EMAIL": return "That email address doesn't look right."
        case "TOO_MANY_ATTEMPTS_TRY_LATER": return "Too many tries. Wait a few minutes and try again."
        case "USER_DISABLED": return "This account has been turned off."
        default: return code.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    func signUp(_ email: String, _ password: String) async throws {
        let j = try await authCall("signUp", ["email": email, "password": password, "returnSecureToken": true])
        try store(j)
        _ = try? await authCall("sendOobCode", ["requestType": "VERIFY_EMAIL", "idToken": idToken ?? ""])
        emailVerified = false; UserDefaults.standard.set(false, forKey: "acctVerified")
        guard await Gate.shared.pass() else { return }
        await firstSync()
        Connect.shared.start()
    }
    func signIn(_ email: String, _ password: String) async throws {
        let j = try await authCall("signInWithPassword", ["email": email, "password": password, "returnSecureToken": true])
        try store(j)
        if let t = idToken { await lookup(t) }
        guard await Gate.shared.pass() else { return }          // nothing of the account is read or saved before that
        await firstSync()
        Connect.shared.start()
    }
    /// Saves the name on the account (shown on the profile).
    func setName(_ n: String) async {
        let v = n.trimmingCharacters(in: .whitespaces); guard !v.isEmpty else { return }
        name = v; UserDefaults.standard.set(v, forKey: "acctName")
        if let t = try? await token() { _ = try? await authCall("update", ["idToken": t, "displayName": v, "returnSecureToken": false]) }
    }
    func resetPassword(_ email: String) async throws {
        _ = try await authCall("sendOobCode", ["requestType": "PASSWORD_RESET", "email": email])
    }
    func resendVerification() async throws {
        let t = try await token()
        _ = try await authCall("sendOobCode", ["requestType": "VERIFY_EMAIL", "idToken": t])
    }
    func signOut() {
        let who = uid
        Player.shared.stop()
        Gate.shared.signedOut()
        pushTask?.cancel()
        Connect.shared.stop()
        uid = nil; email = nil; idToken = nil; emailVerified = false; lastSync = nil
        name = nil; phone = nil; phoneMissing = false; phonePutOff = false
        if let who { Accounts.putAway(who) }
        for k in ["acctEmail", "acctUid", "acctVerified", "acctLastRemoteStamp", "acctName", "acctPhone", "acctPhoneLater"] { UserDefaults.standard.removeObject(forKey: k) }
        Keychain.delete("shirRefreshToken")
        lastRemoteStamp = 0
    }

    private func store(_ j: [String: Any]) throws {
        guard let t = j["idToken"] as? String, let rt = j["refreshToken"] as? String, let id = j["localId"] as? String else {
            throw AuthError(message: "Sign-in failed. Try again.") }
        Gate.shared.signingIn()
        if uid != id { if let was = uid { uid = nil; Accounts.putAway(was) }; Accounts.bringBack(id) }
        idToken = t
        tokenExpiry = Date().addingTimeInterval(Double(j["expiresIn"] as? String ?? "3600").map { $0 - 120 } ?? 3400)
        Keychain.set(rt, "shirRefreshToken")
        uid = id; email = j["email"] as? String
        UserDefaults.standard.set(id, forKey: "acctUid"); UserDefaults.standard.set(email, forKey: "acctEmail")
    }

    /// A fresh ID token (they last an hour); refreshed with the saved refresh token.
    func token() async throws -> String {
        if let t = idToken, Date() < tokenExpiry { return t }
        guard let rt = Keychain.get("shirRefreshToken") else { throw AuthError(message: "Signed out") }
        var r = URLRequest(url: URL(string: "https://securetoken.googleapis.com/v1/token?key=\(apiKey)")!)
        r.httpMethod = "POST"; r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = "grant_type=refresh_token&refresh_token=\(rt)".data(using: .utf8)
        let (d, _) = try await URLSession.shared.data(for: r)
        guard let j = try JSONSerialization.jsonObject(with: d) as? [String: Any], let t = j["id_token"] as? String else {
            throw AuthError(message: "Please sign in again") }
        idToken = t
        tokenExpiry = Date().addingTimeInterval((Double(j["expires_in"] as? String ?? "3600") ?? 3600) - 120)
        if let n = j["refresh_token"] as? String { Keychain.set(n, "shirRefreshToken") }
        await lookup(t)
        return t
    }
    private func lookup(_ t: String) async {
        if let info = try? await authCall("lookup", ["idToken": t]), let u = (info["users"] as? [[String: Any]])?.first {
            if let n = u["displayName"] as? String, !n.isEmpty { name = n; UserDefaults.standard.set(n, forKey: "acctName") }
            emailVerified = u["emailVerified"] as? Bool ?? false
            UserDefaults.standard.set(emailVerified, forKey: "acctVerified")
        }
        await loadPhone(t)
    }

    // MARK: Phone number (users/{uid}/private/phone, apart from the library so syncing never overwrites it)

    private func phoneURL() -> URL? { uid.flatMap { URL(string: docBase + $0 + "/private/phone") } }
    private func loadPhone(_ t: String) async {
        phonePutOff = Date().timeIntervalSince1970 < UserDefaults.standard.double(forKey: "acctPhoneLater")
        guard phone == nil, let u = phoneURL() else { return }
        var r = URLRequest(url: u); r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization")
        r.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (d, resp) = try? await URLSession.shared.data(for: r), u == phoneURL() else { return }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { phoneMissing = true; return }
        guard code == 200, let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let f = j["fields"] as? [String: Any],
              let n = (f["number"] as? [String: Any])?["stringValue"] as? String else { return }
        keepPhone(n)
    }
    private func keepPhone(_ n: String) { phone = n; phoneMissing = false; UserDefaults.standard.set(n, forKey: "acctPhone") }
    func savePhone(_ n: String) async throws {
        guard let u = phoneURL() else { throw AuthError(message: "Signed out") }
        var r = URLRequest(url: u); r.httpMethod = "PATCH"
        r.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: ["fields": ["number": ["stringValue": n],
            "verifiedAt": ["integerValue": String(Int64(Date().timeIntervalSince1970 * 1000))]]])
        let (_, resp) = try await URLSession.shared.data(for: r)
        guard ((resp as? HTTPURLResponse)?.statusCode ?? 500) < 300 else { throw AuthError(message: "Couldn't save your number") }
        keepPhone(n)
    }
    /// WhatsApp instead of a text: the server gives a link with a ready-made message, and knows which number sent it.
    private func verifyCall(_ what: String) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "https://music.shir.invalid/verify/" + what)!, timeoutInterval: 15)
        r.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization"); r.cachePolicy = .reloadIgnoringLocalCacheData
        let (d, resp) = try await URLSession.shared.data(for: r)
        guard (resp as? HTTPURLResponse)?.statusCode == 200, let j = try JSONSerialization.jsonObject(with: d) as? [String: Any] else {
            throw AuthError(message: "Can't be reached") }
        return j
    }
    func whatsAppStart() async throws -> URL {
        guard let l = try await verifyCall("start")["link"] as? String, let u = URL(string: l), u.host == "wa.me" else { throw AuthError(message: "Can't be reached") }
        return u
    }
    func whatsAppCheck() async throws -> (phone: String?, expired: Bool) {
        let j = try await verifyCall("check"); return (j["phone"] as? String, j["expired"] as? Bool ?? false)
    }
    /// "Not now": asked again in three days.
    func phoneLater() {
        UserDefaults.standard.set(Date().timeIntervalSince1970 + 3 * 86_400, forKey: "acctPhoneLater"); phonePutOff = true
    }
    /// Asks Firebase again whether the email link has been tapped.
    func refreshVerified() async { if let t = try? await token() { await lookup(t) } }

    // MARK: Library sync

    /// What travels between phones.
    struct Snapshot: Codable {
        var liked: [Track]; var playlists: [Playlist]; var downloads: [Track]; var recent: [Track]; var followed: [ArtistItem]
        var searches: [RecentItem]
    }
    private func snapshot() -> Snapshot {
        let l = Library.shared
        return Snapshot(liked: l.liked, playlists: l.playlists, downloads: l.downloads, recent: l.recent, followed: l.followed,
                        searches: RecentSearches.shared.items)
    }
    private func apply(_ s: Snapshot) {
        applyingRemote = true; defer { applyingRemote = false }
        let l = Library.shared
        l.liked = s.liked; l.playlists = s.playlists; l.recent = s.recent; l.followed = s.followed
        // Downloads list syncs, but the audio itself is fetched again on each phone.
        l.downloads = s.downloads
        s.downloads.filter { !l.hasAudio($0.id) }.prefix(30).forEach { l.download($0) }
        RecentSearches.shared.replaceAll(s.searches)
    }

    /// Called by Library / RecentSearches whenever something changes: uploads a few seconds later.
    func localChanged() {
        guard signedIn, !applyingRemote, !Gate.shared.pending else { return }
        pushTask?.cancel()
        pushTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            await push()
        }
    }

    private func docURL() -> URL? { uid.map { URL(string: docBase + $0)! } }

    private func fetchRemote() async throws -> (Snapshot, Double, String)? {
        guard let u = docURL() else { return nil }
        var r = URLRequest(url: u); r.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        r.cachePolicy = .reloadIgnoringLocalCacheData
        let (d, resp) = try await URLSession.shared.data(for: r)
        guard u == docURL() else { throw CancellationError() }       // someone else signed in meanwhile
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { return nil }
        guard code == 200 else { throw AuthError(message: "Couldn't read your account") }       // never mistaken for an empty account
        guard let j = try JSONSerialization.jsonObject(with: d) as? [String: Any], let f = j["fields"] as? [String: Any],
              let lib = (f["library"] as? [String: Any])?["stringValue"] as? String,
              let s = try? JSONDecoder().decode(Snapshot.self, from: Data(lib.utf8)) else { return nil }
        let stamp = Double((f["updatedAt"] as? [String: Any])?["integerValue"] as? String ?? "0") ?? 0
        let dev = (f["device"] as? [String: Any])?["stringValue"] as? String ?? ""
        return (s, stamp, dev)
    }

    func push() async {
        guard let u = docURL(), !Gate.shared.pending else { return }
        syncing = true; defer { syncing = false }
        do {
            var snap = snapshot(), data = try JSONEncoder().encode(snap)
            // The account holds 1 MB. A very big library goes without the cover addresses (the song's own picture is used instead).
            if data.count > 900_000 {
                func bare(_ l: [Track]) -> [Track] { l.map { t in var t = t; t.thumb = ""; return t } }
                snap.liked = bare(snap.liked); snap.playlists = snap.playlists.map { p in var p = p; p.tracks = bare(p.tracks); return p }
                data = try JSONEncoder().encode(snap)
            }
            let stamp = Date().timeIntervalSince1970 * 1000
            let body: [String: Any] = ["fields": [
                "library": ["stringValue": String(decoding: data, as: UTF8.self)],
                "updatedAt": ["integerValue": String(Int64(stamp))],
                "device": ["stringValue": deviceId],
                "email": ["stringValue": email ?? ""],
            ]]
            var r = URLRequest(url: u); r.httpMethod = "PATCH"
            r.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (_, resp) = try await URLSession.shared.data(for: r)
            guard ((resp as? HTTPURLResponse)?.statusCode ?? 500) < 300 else { throw AuthError(message: "Couldn't save to your account") }
            guard u == docURL() else { return }
            lastRemoteStamp = stamp; UserDefaults.standard.set(stamp, forKey: "acctLastRemoteStamp")
            lastSync = Date(); syncError = nil
        } catch { syncError = error.localizedDescription }
    }

    /// Takes changes made on another phone (newer than what we last saw).
    func pull() {
        guard signedIn, !syncing, !Gate.shared.pending else { return }
        Task {
            guard let (s, stamp, dev) = try? await fetchRemote(), stamp > lastRemoteStamp, dev != deviceId else { return }
            apply(s)
            lastRemoteStamp = stamp; UserDefaults.standard.set(stamp, forKey: "acctLastRemoteStamp")
            lastSync = Date()
        }
    }

    /// Signing in: the account is what counts. What this phone still had of the same account only goes up if the account is empty.
    private func firstSync() async {
        syncing = true
        let got: (Snapshot, Double, String)?
        do { got = try await fetchRemote() } catch { syncing = false; syncError = error.localizedDescription; return }     // couldn't be read: don't save over it
        syncing = false
        Accounts.settle()
        if let (remote, stamp, _) = got {
            apply(remote); lastRemoteStamp = stamp; UserDefaults.standard.set(stamp, forKey: "acctLastRemoteStamp"); lastSync = Date(); syncError = nil
            return
        }
        await push()
    }
}

/// Tiny Keychain wrapper for the refresh token.
enum Keychain {
    static func set(_ v: String, _ k: String) {
        delete(k)
        SecItemAdd([kSecClass: kSecClassGenericPassword, kSecAttrAccount: k, kSecValueData: Data(v.utf8),
                    kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock] as CFDictionary, nil)
    }
    static func get(_ k: String) -> String? {
        var out: AnyObject?
        guard SecItemCopyMatching([kSecClass: kSecClassGenericPassword, kSecAttrAccount: k, kSecReturnData: true,
                                   kSecMatchLimit: kSecMatchLimitOne] as CFDictionary, &out) == errSecSuccess,
              let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func delete(_ k: String) { SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrAccount: k] as CFDictionary) }
}
