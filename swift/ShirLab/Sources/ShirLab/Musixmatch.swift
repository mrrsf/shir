import SwiftUI
import WebKit
import CryptoKit

// Musixmatch synced lyrics, ported from pear-desktop PR #4751.
// Musixmatch no longer hands out anonymous tokens, so the user logs in on musixmatch.com inside an isolated
// web view and the app keeps the user token the website uses. Requests go to the website's own API and are
// signed (HMAC-SHA256) with a key that ships inside the website's _app script.

struct MusixmatchLogin: Codable, Hashable, Sendable {
    var token: String
    /// The app id the token belongs to (if known)
    var appId: String?
}

// MARK: - Stored login

@MainActor final class MusixmatchAuth: ObservableObject {
    static let shared = MusixmatchAuth()
    @Published private(set) var login: MusixmatchLogin?
    /// Bumped by `logout`; a login sheet that started before a logout must not save anything.
    private(set) var generation = 0
    private let key = "musixmatchLogin"

    init() {
        if let s = Keychain.get(key), let l = try? JSONDecoder().decode(MusixmatchLogin.self, from: Data(s.utf8)) { login = l }
    }

    func save(_ l: MusixmatchLogin, generation g: Int) {
        guard g == generation, let d = try? JSONEncoder().encode(l), let s = String(data: d, encoding: .utf8) else { return }
        Keychain.set(s, key)
        login = l
        Backend.shared.addLog("musixmatch: logged in (app id \(l.appId ?? "default"))")
        LyricsStore.shared.reload()
    }

    func logout() {
        generation += 1
        Keychain.delete(key)
        login = nil
        Backend.shared.addLog("musixmatch: logged out")
        LyricsStore.shared.reload()
    }
}

// MARK: - Finding the token

enum MXMToken {
    private static let tokenRE = try! NSRegularExpression(pattern: #"^[A-Za-z0-9_-]{16,}$"#)
    static let defaultAppId = "web-desktop-app-v1.0"

    /// Decodes url-encoding (possibly repeated) and JSON (possibly nested in strings).
    static func decode(_ raw: String) -> Any {
        var value: Any = raw
        for _ in 0..<4 {
            guard let text = value as? String else { break }
            if let dec = text.removingPercentEncoding, dec != text { value = dec; continue }
            guard let j = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed]) else { break }
            value = j
        }
        return value
    }

    /// Every token-like string in a decoded value, with the key it was found under.
    static func collect(_ v: Any, key: String = "", into out: inout [(key: String, token: String)], depth: Int = 0) {
        if depth > 8 { return }
        if let s = v as? String {
            if tokenRE.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil { out.append((key, s)) }
        } else if let a = v as? [Any] {
            for x in a { collect(x, key: key, into: &out, depth: depth + 1) }
        } else if let d = v as? [String: Any] {
            for k in d.keys.sorted() { collect(d[k]!, key: k, into: &out, depth: depth + 1) }
        }
    }

    /// The cookie holds one token per app id, e.g. `{"tokens":{"mxm-com-v1.0":"<token>", ...}}` (url-encoded). A plain token works too.
    static func parseCookie(_ raw: String) -> MusixmatchLogin? {
        var found: [(key: String, token: String)] = []
        collect(decode(raw), into: &found)
        guard let first = found.first else { return nil }
        func pick(_ p: (String) -> Bool) -> (key: String, token: String)? { found.first { p($0.key) } }
        let v = { (k: String) in k.range(of: #"-v\d"#, options: .regularExpression) != nil }
        if let best = pick({ $0 == "mxm-com-v1.0" }) ?? pick({ $0 == defaultAppId })
            ?? pick({ v($0) && $0.range(of: #"-dev$|-pp$"#, options: .regularExpression) == nil }) ?? pick(v) {
            return MusixmatchLogin(token: best.token, appId: best.key)
        }
        return MusixmatchLogin(token: first.token, appId: nil)
    }

    /// The token the website embeds in its HTML (`__NEXT_DATA__`) when the session is logged in.
    static func parseEmbedded(_ html: String) -> MusixmatchLogin? {
        guard let tok = MXM.first(#""auth":\{[^}]*?"userToken":"([^"]+)""#, in: html) else { return nil }
        return MusixmatchLogin(token: tok, appId: MXM.first(#""auth":\{[^}]*?"appId":"([^"]+)""#, in: html))
    }
}

// MARK: - Login sheet

@MainActor final class MusixmatchLoginModel: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKHTTPCookieStoreObserver {
    static let home = URL(string: "https://www.musixmatch.com/")!
    // Google and other sign-in pages refuse embedded web views, so look like Mobile Safari.
    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    @Published var done = false
    @Published var popups: [WKWebView] = []
    @Published var loading = true
    let container = UIView()
    private let config = WKWebViewConfiguration()
    private var web: WKWebView!
    private var timer: Timer?
    private var finished = false
    private let generation: Int

    override init() {
        generation = MusixmatchAuth.shared.generation
        super.init()
        // A fresh, private session every time: an old cookie can't be picked up while the page is still loading,
        // and nothing from the website stays on the phone except the token itself.
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        web = makeWebView(config)
        config.websiteDataStore.httpCookieStore.add(self)
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in Task { @MainActor in self?.check() } }
        web.load(URLRequest(url: Self.home))
    }

    private func makeWebView(_ c: WKWebViewConfiguration) -> WKWebView {
        let w = WKWebView(frame: container.bounds, configuration: c)
        w.customUserAgent = Self.userAgent
        w.navigationDelegate = self
        w.uiDelegate = self
        w.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(w)
        return w
    }

    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) { Task { @MainActor in self.check() } }

    private func check() {
        guard !finished else { return }
        Task { if let l = await readCookie() { finish(l) } }
    }

    private func mxmCookies() async -> [HTTPCookie] {
        await config.websiteDataStore.httpCookieStore.allCookies().filter { $0.domain.hasSuffix("musixmatch.com") }
    }

    private func readCookie() async -> MusixmatchLogin? {
        for c in await mxmCookies() where c.name.lowercased() == "musixmatchusertoken" {
            if let l = MXMToken.parseCookie(c.value) { return l }
        }
        return nil
    }

    private func readEmbedded() async -> MusixmatchLogin? {
        var req = URLRequest(url: Self.home, timeoutInterval: 20)
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let cookies = await mxmCookies()
        if !cookies.isEmpty { req.setValue(cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie") }
        guard let (d, _) = try? await MXM.session.data(for: req), let html = String(data: d, encoding: .utf8) else { return nil }
        return MXMToken.parseEmbedded(html)
    }

    /// Called with a token, or with nil when the user closes the sheet: then the remaining sources are tried.
    func finish(_ login: MusixmatchLogin?) {
        guard !finished else { return }
        finished = true
        timer?.invalidate()
        config.websiteDataStore.httpCookieStore.remove(self)
        Task {
            var l = login
            if l == nil, generation == MusixmatchAuth.shared.generation {
                l = await readCookie()
                if l == nil { l = await readEmbedded() }
                if l == nil {
                    let names = await mxmCookies().map(\.name).joined(separator: ", ")
                    Backend.shared.addLog("musixmatch: login closed without a token (cookies: \(names))")
                }
            }
            // a logout may have happened meanwhile; `save` ignores a login from an older generation
            if let l { MusixmatchAuth.shared.save(l, generation: generation) }
            popups.forEach { $0.removeFromSuperview() }; popups = []
            web.stopLoading()
            done = true
        }
    }

    func closeTopPopup() { if let p = popups.popLast() { p.removeFromSuperview() } }

    // Popups (OAuth windows) share the same private session and sit on top of the page.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard navigationAction.request.url?.scheme == "https" else { return nil }
        let p = makeWebView(configuration)
        popups.append(p)
        return p
    }

    func webViewDidClose(_ webView: WKWebView) {
        guard let i = popups.firstIndex(of: webView) else { return }
        popups.remove(at: i).removeFromSuperview()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        let s = navigationAction.request.url?.scheme ?? ""
        return ["https", "about", "blob", "data"].contains(s) ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { if webView === web { loading = false }; check() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { if webView === web { loading = false } }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { if webView === web { loading = false } }
}

private struct MXMWebHost: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}

struct MusixmatchLoginView: View {
    @StateObject private var m = MusixmatchLoginModel()
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            MXMWebHost(view: m.container)
                .ignoresSafeArea(edges: .bottom)
                .overlay { if m.loading { ProgressView() } }
                .navigationTitle("Musixmatch login")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if m.popups.isEmpty { Button("Close") { m.finish(nil) } }
                        else { Button { m.closeTopPopup() } label: { Label("Back", systemImage: "chevron.left") } }
                    }
                }
        }
        .onChange(of: m.done) { if m.done { dismiss() } }
        .onDisappear { m.finish(nil) }
    }
}

/// Settings controls: log in / log out.
struct MusixmatchSection: View {
    @ObservedObject var auth = MusixmatchAuth.shared
    @LabState private var showLogin = false
    var body: some View {
        Section(header: Text("Lyrics"), footer: Text(auth.login == nil
            ? "Musixmatch has synced lyrics for many songs, but it needs a free Musixmatch account. Log in once and Shir keeps the login on this phone."
            : "Musixmatch lyrics are on. Logging out removes the login from this phone.")) {
            if auth.login != nil {
                LabeledContent("Musixmatch", value: "Logged in")
                Button("Log out of Musixmatch", role: .destructive) { auth.logout() }
            } else {
                Button("Log in to Musixmatch") { showLogin = true }
            }
        }
        .sheet(isPresented: $showLogin) { MusixmatchLoginView() }
    }
}

// MARK: - API

enum MXM {
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.timeoutIntervalForResource = 20
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()

    static func first(_ pattern: String, in s: String, last: Bool = false) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ms = re.matches(in: s, range: NSRange(s.startIndex..., in: s))
        guard let m = last ? ms.last : ms.first, let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    static func all(_ pattern: String, in s: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range(at: 1), in: s).map { String(s[$0]) } }
    }

    /// The start of a non-JSON reply as one line, to see what a refusal page says (no token is ever in it).
    static func snippet(_ d: Data) -> String {
        let t = String(decoding: d.prefix(4000), as: UTF8.self)
        let title = first(#"<title>([^<]{1,120})</title>"#, in: t)
        let s = (title ?? t).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        return String(s.prefix(100))
    }

    /// Same output as JS `URLSearchParams` (application/x-www-form-urlencoded).
    static func form(_ s: String) -> String {
        var out = ""
        for b in s.utf8 {
            switch b {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2A, 0x2D, 0x2E, 0x5F: out.append(Character(UnicodeScalar(b)))
            case 0x20: out += "+"
            default: out += String(format: "%%%02X", b)
            }
        }
        return out
    }

    /// Same output as JS `encodeURIComponent` for a base64 string.
    static func component(_ s: String) -> String {
        s.replacingOccurrences(of: "+", with: "%2B").replacingOccurrences(of: "/", with: "%2F").replacingOccurrences(of: "=", with: "%3D")
    }
}

struct MXMTrack: Sendable {
    var id: Int, name: String, artist: String
    var length: Double?, instrumental: Bool, hasLyrics: Bool, hasSubtitles: Bool
}

struct MXMError: Error, CustomStringConvertible { var description: String }

actor MusixmatchAPI {
    static let shared = MusixmatchAPI()

    static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"
    private let base = "https://www.musixmatch.com/ws/1.1/"
    private let defaultAppId = "mxm-com-v1.0"
    private let savedKey = "musixmatchSecret"
    private static let secretTTL: TimeInterval = 6 * 3600

    /// The signing key. `refreshed` is set when it was fetched because the previous one was rejected;
    /// such a key isn't replaced again until the API has accepted it once.
    struct Secret: Sendable { var id = UUID(); var secret: String; var version: String?; var refreshed: Bool }
    private struct Saved: Codable { var secret: String; var version: String?; var expires: Date }

    private var secret: Secret?
    private var loading: Task<Secret, Error>?

    func searchTracks(track: String, artist: String, login: MusixmatchLogin) async throws -> [MXMTrack] {
        let body = try await query("track.search", [("q_track", track), ("q_artist", artist), ("f_has_lyrics", "true"),
                                                  ("s_track_rating", "desc"), ("page_size", "10"), ("page", "1")], login: login)
        let list = (body as? [String: Any])?["track_list"] as? [[String: Any]] ?? []
        return list.compactMap { x in
            guard let t = x["track"] as? [String: Any], let id = t["track_id"] as? Int,
                  let name = t["track_name"] as? String, let artist = t["artist_name"] as? String else { return nil }
            let flag = { (k: String) in ((t[k] as? NSNumber)?.intValue ?? 0) != 0 }
            return MXMTrack(id: id, name: name, artist: artist, length: (t["track_length"] as? NSNumber)?.doubleValue,
                            instrumental: flag("instrumental"), hasLyrics: flag("has_lyrics"), hasSubtitles: flag("has_subtitles"))
        }
    }

    func subtitle(_ id: Int, login: MusixmatchLogin) async throws -> String? {
        let body = try await query("track.subtitles.get", [("track_id", String(id)), ("subtitle_format", "lrc")], login: login)
        let list = (body as? [String: Any])?["subtitle_list"] as? [[String: Any]]
        let s = (list?.first?["subtitle"] as? [String: Any])?["subtitle_body"] as? String
        return s?.isEmpty == false ? s : nil
    }

    func lyrics(_ id: Int, login: MusixmatchLogin) async throws -> String? {
        let body = try await query("track.lyrics.get", [("track_id", String(id))], login: login)
        let s = ((body as? [String: Any])?["lyrics"] as? [String: Any])?["lyrics_body"] as? String
        return s?.isEmpty == false ? s : nil
    }

    /// Set once musixmatch.com has refused the app's own requests: from then on they go through the web view.
    private var useWeb = UserDefaults.standard.double(forKey: "musixmatchWebUntil") > Date().timeIntervalSince1970
    /// Gets the web view and the signing key ready, so the first song doesn't have to wait for them.
    func warmUp() async {
        if useWeb { await MXMWebTransport.shared.prepare() }
        _ = try? await getSecret()
    }

    private func get(_ url: String, headers: [String: String]) async throws -> (Int, Data) {
        guard let u = URL(string: url) else { throw MXMError(description: "bad url") }
        let site = u.host == "www.musixmatch.com"
        let webHeaders = headers.filter { $0.key.lowercased().hasPrefix("x-mxm") }   // the browser sets its own User-Agent etc.
        if useWeb, site { return try await MXMWebTransport.get(url, headers: webHeaders) }
        var req = URLRequest(url: u, timeoutInterval: 20)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let status: Int, data: Data
        do {
            let (d, r) = try await MXM.session.data(for: req)
            (status, data) = ((r as? HTTPURLResponse)?.statusCode ?? 0, d)
        } catch let e as URLError where e.code == .timedOut {
            throw MXMError(description: "Musixmatch request timed out")
        }
        // Musixmatch's bot protection blocks some networks unless the request comes from a real browser.
        if site, [403, 429, 503].contains(status), data.first != UInt8(ascii: "{") {
            let why = MXM.snippet(data)
            await MainActor.run { Backend.shared.addLog("musixmatch: site refused the app (HTTP \(status): \(why)), using the web view") }
            useWeb = true
            UserDefaults.standard.set(Date().addingTimeInterval(3 * 86400).timeIntervalSince1970, forKey: "musixmatchWebUntil")     // don't knock there again first
            return try await MXMWebTransport.get(url, headers: webHeaders)
        }
        return (status, data)
    }

    private func query(_ endpoint: String, _ params: [(String, String)], login: MusixmatchLogin, retryWith: Secret? = nil) async throws -> Any? {
        let used: Secret
        if let retryWith { used = retryWith } else { used = try await getSecret() }
        var all: [(String, String)] = [("app_id", login.appId?.isEmpty == false ? login.appId! : defaultAppId), ("usertoken", login.token), ("format", "json")]
        all += params
        let url = base + endpoint + "?" + all.map { MXM.form($0.0) + "=" + MXM.form($0.1) }.joined(separator: "&")
        let signed = url + "&signature=" + MXM.component(Self.sign(url, used.secret)) + "&signature_protocol=sha256"

        var h = ["User-Agent": Self.userAgent, "Referer": "https://www.musixmatch.com/"]
        if let v = used.version { h["x-mxm-app-version"] = v }
        let (status, data) = try await get(signed, headers: h)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let msg = json["message"] as? [String: Any],
              let code = ((msg["header"] as? [String: Any])?["status_code"] as? NSNumber)?.intValue else {
            throw MXMError(description: "Musixmatch returned an invalid response (HTTP \(status): \(MXM.snippet(data)))")
        }
        if code == 401 || code == 403 {
            // The signing key, the app id or the user token could each be the cause, so the login is never touched here.
            if let next = try await refreshSecret(used) { return try await query(endpoint, params, login: login, retryWith: next) }
            throw MXMError(description: "Musixmatch rejected the request (status \(code)). If this keeps happening, log in to Musixmatch again in Settings.")
        }
        // accepted: a later rejection may be a real key rotation again
        if secret?.id == used.id { secret?.refreshed = false }
        guard code == 200 else { return nil }   // 404 etc: nothing found
        return msg["body"]
    }

    /// Fetches a new signing key after `rejected` was refused, at most once until a key has been accepted.
    private func refreshSecret(_ rejected: Secret) async throws -> Secret? {
        if rejected.refreshed { return nil }
        if secret?.id == rejected.id || secret == nil {
            secret = nil; loading = nil
            UserDefaults.standard.removeObject(forKey: savedKey)
            return try await getSecret(force: true)
        }
        return try await getSecret()   // another request already replaced it
    }

    private func getSecret(force: Bool = false) async throws -> Secret {
        if let secret { return secret }
        let task = loading ?? Task { try await self.loadSecret(force: force) }
        loading = task
        do {
            let s = try await task.value
            if secret == nil { secret = s }
            return secret!
        } catch {
            loading = nil
            throw error
        }
    }

    private func loadSecret(force: Bool) async throws -> Secret {
        if !force, let d = UserDefaults.standard.data(forKey: savedKey), let s = try? JSONDecoder().decode(Saved.self, from: d), s.expires > Date() {
            return Secret(secret: s.secret, version: s.version, refreshed: false)
        }
        let (_, page) = try await get("https://www.musixmatch.com/search", headers: ["User-Agent": Self.userAgent, "Cookie": "mxm_bab=AB"])
        let html = String(decoding: page, as: UTF8.self)
        // The key lives in the _app script (older Next.js builds). Since the site moved to Turbopack (Dec 2026) the
        // chunks have hashed names, so then every chunk on the page is checked, _app first.
        let site = URL(string: "https://www.musixmatch.com/")!
        let app = MXM.first(#"src="([^"]*/_next/static/chunks/pages/_app-[^"]+\.js)""#, in: html, last: true)
        let chunks = MXM.all(#"src="([^"]*/_next/static/chunks/[^"]+\.js)""#, in: html).filter { $0 != app }
        var appURL: String?, enc: String?
        for path in ([app].compactMap { $0 } + chunks) {
            guard let u = URL(string: path, relativeTo: site)?.absoluteString,
                  let (status, js) = try? await get(u, headers: ["User-Agent": Self.userAgent]), status == 200,
                  let e = MXM.first(#"from\(\s*"(.*?)"\s*\.split"#, in: String(decoding: js, as: UTF8.self)) else { continue }
            appURL = u; enc = e; break
        }
        guard let appURL, let enc else {
            throw MXMError(description: app == nil && chunks.isEmpty ? "Musixmatch: could not find the app script" : "Musixmatch: could not find the signing key")
        }
        var b64 = String(enc.reversed())
        while b64.count % 4 != 0 { b64 += "=" }
        guard let bytes = Data(base64Encoded: b64) else { throw MXMError(description: "Musixmatch: bad signing key") }
        // like JS atob(): one character per byte
        let key = String(String.UnicodeScalarView(bytes.map { Unicode.Scalar($0) }))
        let version = MXM.first(#"/prod/([\d.]+)/"#, in: appURL)
        if let d = try? JSONEncoder().encode(Saved(secret: key, version: version, expires: Date().addingTimeInterval(Self.secretTTL))) {
            UserDefaults.standard.set(d, forKey: savedKey)
        }
        return Secret(secret: key, version: version, refreshed: force)
    }

    /// base64(HMAC-SHA256(url + yyyymmdd)), with the UTC date like the website (the local one failed after midnight).
    static func sign(_ url: String, _ secret: String) -> String {
        let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyyMMdd"
        let mac = HMAC<SHA256>.authenticationCode(for: Data((url + f.string(from: Date())).utf8), using: SymmetricKey(data: Data(secret.utf8)))
        return Data(mac).base64EncodedString()
    }
}

// MARK: - Provider

enum Musixmatch {
    /// How far (seconds) a Musixmatch track's length may differ from the playing song.
    static let durationTolerance = 10.0
    /// Musixmatch honeypot / fallback tracks: 115264642 Coldplay - Paradise, 226291677 Drake - NOKIA (dummy lyrics).
    static let honeypots: Set<Int> = [115264642, 226291677]

    static func cleanTitle(_ t: String) -> String {
        t.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*(official|video|audio|lyric|live|remaster|version|clip|hd|4k|feat\.?|ft\.?)[^\)\]]*[\)\]]"#,
                               with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\s*-\s*.*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    private static func norm(_ s: String) -> String {
        s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .replacingOccurrences(of: #"[\x{0591}-\x{05C7}]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// Synced first, then closest length; anything over 10s off, honeypots and instrumentals are dropped.
    static func pick(_ tracks: [MXMTrack], duration: Double, title: String, artists: [String], sameTitle strict: Bool = false) -> MXMTrack? {
        let want = norm(cleanTitle(title))
        func same(_ t: MXMTrack) -> Bool { let g = norm(t.name); return !g.isEmpty && !want.isEmpty && (g.contains(want) || want.contains(g)) }
        // A different title is only trusted if it shares a real word with ours, or is in another script (English vs
        // Hebrew name). "דרך העושים מאהבה (Live)" once got "אל תעזבי ידיים Live": same length, only "live" in common.
        let filler: Set<String> = ["live", "remix", "version", "acoustic", "feat", "ft", "the", "a", "and", "לייב", "רמיקס", "גרסה", "עם"]
        func words(_ s: String) -> Set<String> { Set(norm(s).lowercased().split(separator: " ").map(String.init).filter { $0.count >= 2 && !filler.contains($0) }) }
        func hebrew(_ s: String) -> Bool { s.unicodeScalars.contains { $0.value >= 0x05D0 && $0.value <= 0x05EA } }
        func related(_ t: MXMTrack) -> Bool {
            if same(t) { return true }
            let a = cleanTitle(title), b = t.name
            if hebrew(a) != hebrew(b) { return true }
            return !words(a).isDisjoint(with: words(b))
        }
        return tracks
            .filter { !honeypots.contains($0.id) && !$0.instrumental && ($0.hasLyrics || $0.hasSubtitles) && related($0) }
            .map { t in (t, duration > 0 && (t.length ?? 0) > 0 ? abs(t.length! - duration) : 0) }
            // Another singer's song can have the same title and length ("Where You Are"), so the singer must match. If
            // the names are in different alphabets and can't be compared: exactly the same title, and the same length.
            .filter { c in
                switch SameArtist.any(artists, c.0.artist) {
                case true?: return true
                case false?: return false
                case nil: return norm(c.0.name) == want && duration > 0 && (c.0.length ?? 0) > 0 && c.1 <= 2
                }
            }
            // The same title may be a few seconds further off (a longer intro on YouTube's copy).
            .filter { $0.1 <= durationTolerance || ($0.1 <= 30 && same($0.0)) }
            // Without a length to compare, insist on the same title so a wrong song's lyrics are never shown.
            .filter { c in
                if !strict, duration > 0, (c.0.length ?? 0) > 0 { return true }
                return same(c.0)
            }
            .sorted { ($0.0.hasSubtitles ? 1 : 0, -$0.1) > ($1.0.hasSubtitles ? 1 : 0, -$1.1) }
            .first?.0
    }

    private static func subtitle(_ t: MXMTrack, _ login: MusixmatchLogin) async -> String? {
        guard t.hasSubtitles else { return nil }
        return (try? await MusixmatchAPI.shared.subtitle(t.id, login: login)) ?? nil
    }
    private static func plainLyrics(_ t: MXMTrack, _ login: MusixmatchLogin) async -> String? {
        guard t.hasLyrics else { return nil }
        return (try? await MusixmatchAPI.shared.lyrics(t.id, login: login)) ?? nil
    }

    /// "(Live)" isn't a name: searching for it once gave "דרך העושים מאהבה (Live)" the words of "שקט - Live".
    static func onlyFiller(_ s: String) -> Bool {
        let filler: Set<String> = ["live", "remix", "version", "acoustic", "acapella", "official", "video", "audio", "music", "lyrics", "lyric", "remastered", "remaster",
                                   "cover", "single", "edit", "radio", "extended", "original", "feat", "ft", "the", "a", "in", "at", "from", "לייב", "רמיקס", "גרסה", "חי", "הופעה", "קליפ", "רשמי", "מתוך"]
        return norm(s).split(separator: " ").allSatisfy { filler.contains(String($0)) || Int($0) != nil }
    }
    /// The names inside and outside brackets on their own (English and Hebrew titles), if different from the whole.
    static func otherNames(_ title: String) -> [String] {
        let inside = MXM.first(#"[\(\[]([^\)\]]+)[\)\]]"#, in: title) ?? ""
        let outside = title.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
        var out: [String] = []
        for n in [outside, inside].map({ $0.trimmingCharacters(in: .whitespaces) }) where n.count >= 2 && n != cleanTitle(title) && !out.contains(n) && !onlyFiller(n) { out.append(n) }
        return out
    }
    /// The lyrics, or why there are none. `failed`: it couldn't be asked, so it's worth asking again.
    struct Answer: Sendable { var result: LyricsResult?; var why: String?; var failed = false }
    static func lyrics(title: String, artist: String, artists: [String], duration: Double, login: MusixmatchLogin) async -> Answer {
        let api = MusixmatchAPI.shared
        let note = { (m: String) in Task { @MainActor in Backend.shared.addLog("musixmatch: " + m) } }
        do {
            var tracks = try await api.searchTracks(track: cleanTitle(title), artist: artist, login: login)
            var found = pick(tracks, duration: duration, title: title, artists: artists)
            // "Apiryoin (אפריון)": try each name on its own, then title and artist in one query.
            if found == nil {
                for q in otherNames(title) where found == nil {
                    tracks = try await api.searchTracks(track: q, artist: artist, login: login)
                    found = pick(tracks, duration: duration, title: q, artists: artists, sameTitle: true)
                }
            }
            guard let t = found else {
                _ = note("nothing for \(title) (\(tracks.count) found: \(tracks.prefix(3).map { "\($0.name) – \($0.artist) \(Int($0.length ?? 0))s" }.joined(separator: "; ")))")
                return Answer(why: "Musixmatch doesn't have this song")
            }
            _ = note("\(title) → \(t.name) – \(t.artist) (\(t.id))\(t.hasSubtitles ? ", synced" : "")")
            let s = await subtitle(t, login)
            let p = s == nil ? await plainLyrics(t, login) : nil      // only needed without synced ones
            if s != nil || p != nil { return Answer(result: LyricsResult(source: "Musixmatch", synced: s, plain: p)) }
            _ = note("\(t.name): listed, but no words given (Musixmatch isn't authorized to show them)")
            return Answer(why: "Musixmatch isn't allowed to show these lyrics")
        } catch {
            let msg = "musixmatch: \(error)"
            await MainActor.run { Backend.shared.addLog(msg) }
            return Answer(why: "Musixmatch couldn't be reached", failed: true)
        }
    }
}

// MARK: - Browser transport

/// A hidden web view on musixmatch.com. Requests made from inside the page are real Safari requests with the
/// site's own cookies (including any bot-check cookie it sets), which networks that block apps still let through.
@MainActor final class MXMWebTransport: NSObject, WKNavigationDelegate {
    static let shared = MXMWebTransport()
    private var web: WKWebView?
    private var ready = false
    func prepare() async { await ensure() }
    /// A tiny page of the site: requests only have to come from its address. The full home page (slow) is loaded only if it refuses.
    private static let small = URL(string: "https://www.musixmatch.com/robots.txt")!
    private var waiters: [CheckedContinuation<Void, Never>] = []

    static func get(_ url: String, headers: [String: String]) async throws -> (Int, Data) {
        try await shared.fetch(url, headers: headers)
    }

    private func ensure() async {
        if ready, web != nil { return }
        if web == nil {
            // The default (persistent) store keeps the site's bot-check cookie between launches. It's separate from
            // the login sheet, which uses its own private session.
            let cfg = WKWebViewConfiguration()
            cfg.preferences.inactiveSchedulingPolicy = .none
            let w = WKWebView(frame: CGRect(x: 0, y: 0, width: 2, height: 2), configuration: cfg)
            w.customUserAgent = MusixmatchLoginModel.userAgent
            w.navigationDelegate = self
            Backend.shared.holder.addSubview(w)
            web = w
            w.load(URLRequest(url: Self.small))
            Task { try? await Task.sleep(nanoseconds: 20_000_000_000); self.markReady() }   // never wait forever
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func markReady() {
        ready = true
        let w = waiters; waiters = []
        w.forEach { $0.resume() }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { markReady() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { markReady() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { markReady() }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { ready = false; web?.removeFromSuperview(); web = nil }

    private func fetch(_ url: String, headers: [String: String]) async throws -> (Int, Data) {
        await ensure()
        guard let web else { throw MXMError(description: "Musixmatch web view unavailable") }
        let api = url.contains("/ws/1.1/")
        for attempt in 0..<3 {
            let r = try await web.callAsyncJavaScript("""
                const ctl = new AbortController(); const t = setTimeout(() => ctl.abort(), 20000);
                try { const r = await fetch(url, { headers: h, credentials: 'include', cache: 'no-store', signal: ctl.signal });
                      return [r.status, await r.text()]; }
                finally { clearTimeout(t); }
                """, arguments: ["url": url, "h": headers], in: nil, contentWorld: .defaultClient)
            guard let a = r as? [Any], a.count == 2, let status = (a[0] as? NSNumber)?.intValue, let body = a[1] as? String else {
                throw MXMError(description: "Musixmatch web view gave no answer")
            }
            // A bot check that is still being solved answers with an HTML page: give it a moment and try again.
            if api, [403, 429, 503].contains(status), !body.hasPrefix("{"), attempt < 2 {
                if attempt == 0 { web.load(URLRequest(url: MusixmatchLoginModel.home)) }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                continue
            }
            return (status, Data(body.utf8))
        }
        throw MXMError(description: "Musixmatch web view: still refused")
    }
}
