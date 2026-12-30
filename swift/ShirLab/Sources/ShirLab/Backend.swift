import Foundation
import WebKit
import UIKit

// MARK: - Models (plain data from the JavaScript backend)

struct ArtistRef: Codable, Hashable { var name: String; var id: String }
struct AlbumRef: Codable, Hashable { var id: String; var name: String }

extension Track {
    /// The cover of the album the song is on (AlbumCovers: also when YouTube files it under a single), else the one that came
    /// with it; without any, its full album's or the video's own picture.
    var hasCover: Bool { !thumb.isEmpty && !thumb.contains("i.ytimg.com") }
    var art: String { AlbumCovers.album(of: self)?.thumb ?? own }
    private var own: String { hasCover ? thumb : FullAlbums.known[id]?.thumb ?? (thumb.isEmpty ? "https://i.ytimg.com/vi/\(id)/mqdefault.jpg" : thumb) }
}

/// The full album of a song that came without a cover of its own. Found once per song while it plays,
/// kept between launches (it never changes).
enum FullAlbums {
    struct Entry: Codable { var id: String; var name: String; var thumb: String }
    static var known: [String: Entry] = {
        guard let d = UserDefaults.standard.data(forKey: "fullAlbums2") else { return [:] }
        return (try? JSONDecoder().decode([String: Entry].self, from: d)) ?? [:]
    }()
    static var checked = Set<String>()
    static func remember(_ songId: String, _ e: Entry) {
        if known.count > 2000 { known = [:] }
        known[songId] = e
        if let d = try? JSONEncoder().encode(known) { UserDefaults.standard.set(d, forKey: "fullAlbums2") }
    }
    /// No album, or the album is just this song (a single).
    static func maybeSingle(_ t: Track) -> Bool {
        func n(_ s: String) -> String { String(String.UnicodeScalarView(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })) }
        guard let a = t.album, !a.name.isEmpty else { return true }
        return n(a.name) == n(t.title)
    }
}
struct Track: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var artists: [ArtistRef]
    var album: AlbumRef?
    var thumb: String
    var duration: Int
    var videoType: String?
    var plays: String? = nil
    var artistLine: String { artists.map(\.name).joined(separator: ", ") }
}

struct AlbumItem: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var artists: [ArtistRef]
    var year: String?
    var thumb: String
    var kind: String? = nil
}

struct ArtistItem: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var thumb: String
}

struct SearchResults: Codable { var songs: [Track] = []; var albums: [AlbumItem] = []; var artists: [ArtistItem] = [] }
struct ArtistPage: Codable { var name: String; var thumb: String; var songs: [Track]; var albums: [AlbumItem]; var artists: [ArtistItem]; var videos: [Track]? = nil; var pendingVideos: [Track]? = nil; var about: String? = nil; var fullAlbums: Bool? = nil }
struct AlbumPage: Codable { var title: String; var artists: [ArtistRef]; var year: String; var thumb: String; var songs: [Track]; var kind: String? = nil
    /// "Single", "EP" or "Album".
    var label: String { kind ?? "Album" }
}

/// The exact day an album came out, remembered between launches (it never changes).
@MainActor final class ReleaseDates: ObservableObject {
    static let shared = ReleaseDates()
    @Published private var days: [String: String] = UserDefaults.standard.dictionary(forKey: "releaseDates") as? [String: String] ?? [:]
    private var asked: Set<String> = []
    /// "9 August 2026" (in the phone's own style); just the year until the day is known, or if it can't be found.
    func text(_ id: String, _ p: AlbumPage) -> String {
        guard let d = days[id], let date = Self.parse.date(from: d) else { return p.year }
        return Self.show.string(from: date)
    }
    func exact(_ id: String) -> Bool { days[id] != nil }
    func find(_ id: String, _ p: AlbumPage) async {
        guard id.hasPrefix("MPRE"), !Uploads.isUpload(album: id), days[id] == nil, !p.year.isEmpty, !p.songs.isEmpty, asked.insert(id).inserted else { return }
        do {
            guard let d = try await Backend.shared.call("releaseDate", [p.title, p.artists.map(\.name), p.year, p.songs.map(\.id)], as: String?.self), Self.parse.date(from: d) != nil else { return }
            if days.count > 3000 { days = [:] }
            days[id] = d; UserDefaults.standard.set(days, forKey: "releaseDates")
        } catch { asked.remove(id) }
    }
    private static let parse: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = Calendar(identifier: .gregorian); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyy-MM-dd"; return f }()
    private static let show: DateFormatter = { let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian); f.timeZone = TimeZone(identifier: "UTC"); f.dateStyle = .long; f.timeStyle = .none; return f }()
}

/// Artists whose official YouTube picture is only a letter or the blank default one: the picture to show instead, found by the old picture's
/// address so it works everywhere (search, artist page, recent searches, library).
let artistPhotos = [
    "AIdro_kY7HNCIB1hMEbSkhx4bGBhrUZ1uiDvY4GknlXlCViV400":   // Itzik Dadya: cover of his album FOREVER
        "https://yt3.googleusercontent.com/s0H4wb5kixZVyI4s4O4-KFHEfN8ssAUeNmyXqm0yN0IZs4MgWfyIHwDoY52Nl6d4TFFCqiJJUowNlgcS",
    "AIdro_nUXRKBadMWsWAh1tE7bjdsJTL0FpvOBs93W2Tt8VU":      // Abie Rotenberg: cover of Journeys, Vol. 5
        "https://yt3.googleusercontent.com/K1wxz6kT6vif4PaHknHwUsYBK64dcRyposegmbrrxyhtq1gvObY7zFvd4hXziUJCWGXzCvVt_Ak3TaVQ3g",
]
/// Covers with a face to zoom in on when they're shown in a circle.
func zoomPhoto(_ s: String) -> Bool { s.contains("AIdro_kY7HNCIB1hMEbSkhx4bGBhrUZ1uiDvY4GknlXlCViV400") }
func betterPhoto(_ s: String) -> String? { artistPhotos.first { s.contains($0.key) }?.value }

/// Bigger artwork from a YouTube thumbnail URL (they come in at 60px).
func artURL(_ s: String, _ size: Int = 544) -> URL? {
    guard !s.isEmpty else { return nil }
    if let better = betterPhoto(s) { return URL(string: better + "=w\(size)-h\(size)-l90-rj") }
    // A video's own picture: the sharp one for big sizes (ImageStore falls back when a video doesn't have it).
    if let m = s.range(of: #"ytimg\.com/vi(_webp)?/[A-Za-z0-9_-]{11}"#, options: .regularExpression) {
        return URL(string: "https://i.ytimg.com/vi/\(s[m].suffix(11))/\(size > 240 ? "hq720" : "mqdefault").jpg")
    }
    let r = s.replacingOccurrences(of: #"=w\d+-h\d+"#, with: "=w\(size)-h\(size)", options: .regularExpression)
    return URL(string: r.hasPrefix("//") ? "https:" + r : r)
}

// MARK: - Backend: hidden WKWebView running youtubei.js + googlevideo + bgutils

struct EngineTimeout: Error {}
/// Runs `op`, throwing EngineTimeout if it takes longer than `seconds`.
@MainActor func withTimeout<T>(_ seconds: Double, _ op: @escaping @MainActor () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T?.self) { g in
        g.addTask { @MainActor in try await op() }
        g.addTask { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)); return nil }
        defer { g.cancelAll() }
        guard let first = try await g.next(), let v = first else { throw EngineTimeout() }
        return v
    }
}

@MainActor
final class Backend: NSObject, ObservableObject, WKScriptMessageHandler, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
    static let shared = Backend()
    #if SWIFT_PACKAGE
    static let resourceBundle = Bundle.module      // xtool / SwiftPM build on the Pi
    #else
    static let resourceBundle = Bundle.main        // Xcode build on GitHub
    #endif
    @Published var ready = false
    @Published var log: [String] = []
    let webView: WKWebView
    /// Holds the page in the app's window (see HiddenWeb). The car takes it out of the window, see carMode.
    let holder = UIView(frame: CGRect(x: 0, y: 0, width: 2, height: 2))
    func carMode(_ on: Bool) {
        if on, webView.superview != nil { webView.removeFromSuperview(); addLog("carplay: engine out of the phone's window") }
        if !on, webView.superview == nil { holder.addSubview(webView); addLog("carplay: engine back in the phone's window") }
        if on { checkAlive() }
    }
    /// Network session for everything the YouTube engine fetches. Replaced with a fresh one whenever the app comes
    /// back from the background: iOS drops the open connections while Shir is away, and requests on the old ones
    /// would hang until they time out (pages stuck loading while songs still played).
    nonisolated(unsafe) private var session: URLSession = Backend.makeSession()
    nonisolated static func makeSession() -> URLSession {
        let c = URLSessionConfiguration.default
        c.httpCookieStorage = HTTPCookieStorage.shared
        c.timeoutIntervalForRequest = 12
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }
    func freshSession() {
        let old = session
        session = Backend.makeSession()
        ImageStore.retire(old)
    }
    private var readyWaiters: [CheckedContinuation<Void, Never>] = []

    // Audio download jobs (see DownloadJob).
    private var jobs: [String: DownloadJob] = [:]

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        cfg.preferences.inactiveSchedulingPolicy = .none   // started from the car, this page is never in a window: keep it running
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 2, height: 2), configuration: cfg)
        super.init()
        holder.addSubview(webView)
        cfg.userContentController.add(self, name: "shir")
        cfg.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "net")
        webView.navigationDelegate = self
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        loadPage()
        // iOS may kill the hidden page while Shir is in the background; check it whenever the app comes back.
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.freshSession(); self?.checkAlive() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.freshSession() }
        }
    }

    private var starts = 0, startedAt = Date()
    /// If the engine isn't up in time it's started again from scratch, a little more patiently each time. Without this one failed
    /// start left it off, and songs waited minutes for iOS to close the page.
    private func loadPage() {
        starts += 1; startedAt = Date()
        let me = starts, patience = UInt64(min(60, 20 + tries * 15)); tries += 1
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: patience * 1_000_000_000)
            guard let self, self.starts == me, !self.ready else { return }
            self.restarting = false; self.freshSession(); self.restartEngine("not ready after \(patience) s")
        }
        webView.loadHTMLString("<!DOCTYPE html><html><head><meta charset=utf-8></head><body></body></html>",
                               baseURL: URL(string: "https://www.youtube.com/"))
    }

    private var restarting = false, tries = 0
    /// Starts the YouTube engine again from scratch. Downloads the page was running fail, so the player retries them.
    func restartEngine(_ why: String) {
        guard !restarting else { return }
        restarting = true
        addLog("engine restart: " + why)
        // Never got ready: songs asked for meanwhile haven't started, they simply go on waiting for the new page.
        let lost = ready ? jobs.filter { !$0.value.native } : [:]
        jobs = jobs.filter { lost[$0.key] == nil }
        ready = false
        for (_, j) in lost { j.fail("engine restarted") }
        webView.stopLoading()
        loadPage()
    }

    /// Asks the page a trivial question; false if it doesn't answer within 2.5 s.
    func pingPage() async -> Bool {
        await withTaskGroup(of: Bool.self) { g in
            g.addTask { @MainActor in (try? await self.webView.callAsyncJavaScript("return typeof shir === 'object'", arguments: [:], in: nil, contentWorld: .page)) as? Bool ?? false }
            g.addTask { try? await Task.sleep(nanoseconds: 2_500_000_000); return false }
            let first = await g.next() ?? false; g.cancelAll(); return first
        }
    }
    /// The page can be gone (killed in the background) or frozen: restart it if it doesn't answer.
    func checkAlive() {
        guard ready else {
            // Coming back to an engine that has been trying for a while: a clean start on the fresh connection.
            if Date().timeIntervalSince(startedAt) > 8 { restarting = false; restartEngine("still not ready after coming back") }
            return
        }
        Task { if !(await pingPage()) { restartEngine("no answer after coming back") } }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { restarting = false; restartEngine("page was closed by iOS") }

    /// Sign-in keys never go into the log: it gets copied and sent around.
    func addLog(_ text: String) {
        let s = text.replacingOccurrences(of: #"(?i)(usertoken|signature|access_token|token|key)=[^&\s,>"]+"#, with: "$1=…", options: .regularExpression)
        log.append(s); if log.count > 200 { log.removeFirst(log.count - 200) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let url = Self.resourceBundle.url(forResource: "shir", withExtension: "js"),
              let js = try? String(contentsOf: url, encoding: .utf8) else { addLog("shir.js missing"); return }
        webView.evaluateJavaScript(js) { [weak self] _, err in
            if let err { self?.addLog("JS load error: \(err)"); return }
            self?.webView.evaluateJavaScript("shir.init()")
        }
    }

    func waitReady() async {
        if ready { return }
        await withCheckedContinuation { readyWaiters.append($0) }
    }

    /// Calls `shir.<fn>(args...)` and decodes the JSON result.
    func call<T: Decodable>(_ fn: String, _ args: [Any], as: T.Type) async throws -> T {
        await waitReady()
        let argData = try JSONSerialization.data(withJSONObject: args)
        let argJSON = String(data: argData, encoding: .utf8)!
        let r: Any?
        do {
            r = try await withTimeout(25) {
                try await self.webView.callAsyncJavaScript("return JSON.stringify(await shir.\(fn)(...\(argJSON)))",
                                                           arguments: [:], in: nil, contentWorld: .page)
            }
        } catch is EngineTimeout {
            if Task.isCancelled { throw CancellationError() }   // the screen that asked is gone; the engine is fine
            // No answer for 25 s: if the page itself doesn't answer either, it's stuck; restart it and try once more.
            if await pingPage() { throw EngineTimeout() }
            restartEngine("call \(fn) got no answer")
            await waitReady()
            r = try await webView.callAsyncJavaScript("return JSON.stringify(await shir.\(fn)(...\(argJSON)))",
                                                      arguments: [:], in: nil, contentWorld: .page)
        } catch {
            // The page died or lost its state: restart it and try once more.
            let ns = error as NSError
            guard ns.domain == WKError.errorDomain, ns.code == WKError.webContentProcessTerminated.rawValue || ns.code == WKError.javaScriptExceptionOccurred.rawValue && "\(ns.userInfo)".contains("shir") || ns.code == WKError.unknown.rawValue else { throw error }
            restartEngine("call \(fn) failed")
            await waitReady()
            r = try await webView.callAsyncJavaScript("return JSON.stringify(await shir.\(fn)(...\(argJSON)))",
                                                      arguments: [:], in: nil, contentWorld: .page)
        }
        guard let s = r as? String, let d = s.data(using: .utf8) else { throw NSError(domain: "Shir", code: 1) }
        return try JSONDecoder().decode(T.self, from: d)
    }

    func search(_ q: String, _ type: String?) async throws -> SearchResults {
        try await call("search", [q, type ?? NSNull()], as: SearchResults.self)
    }
    // Pages already opened come back instantly from memory (kept 30 min); opening one twice at once shares one request.
    private var artistPages: [String: (Date, ArtistPage)] = [:]
    private var albumPages: [String: (Date, AlbumPage)] = [:]
    private var artistLoads: [String: Task<ArtistPage, Error>] = [:]
    private var albumLoads: [String: Task<AlbumPage, Error>] = [:]
    func cachedArtist(_ id: String) -> ArtistPage? { artistPages[id].flatMap { Date().timeIntervalSince($0.0) < 1800 ? Uploads.shared.adding(to: $0.1, id) : nil } }
    func cachedAlbum(_ id: String) -> AlbumPage? { albumPages[id].flatMap { Date().timeIntervalSince($0.0) < 1800 ? $0.1 : nil } }
    func artist(_ id: String) async throws -> ArtistPage {
        if Uploads.isUpload(artist: id) { return try await Uploads.shared.artist(id) }
        if let c = cachedArtist(id) { return c }
        if let t = artistLoads[id] { return Uploads.shared.adding(to: try await t.value, id) }
        let t = Task { try await self.call("artist", [id], as: ArtistPage.self) }
        artistLoads[id] = t; defer { artistLoads[id] = nil }
        let p = try await t.value; artistPages[id] = (Date(), p); AlbumCovers.learn(ArtistRef(name: p.name, id: id), p); return Uploads.shared.adding(to: p, id)
    }
    /// Full song list + credit-checked music videos, fetched after the page is already showing.
    func artistMore(_ id: String, _ page: ArtistPage) async -> ArtistPage {
        if Uploads.isUpload(artist: id) { return page }
        struct More: Codable { var songs: [Track]; var videos: [Track]; var albums: [AlbumItem]? = nil }
        guard let pending = try? JSONEncoder().encode(page.pendingVideos ?? []), let pv = try? JSONSerialization.jsonObject(with: pending),
              let m = try? await call("artistMore", [id, page.name, pv, page.fullAlbums != true], as: More.self) else { return page }
        var p = page
        let have = Set(p.songs.map(\.id)); p.songs += m.songs.filter { !have.contains($0.id) }
        p.videos = m.videos; p.pendingVideos = nil
        if let full = m.albums, !full.isEmpty { let ids = Set(full.map(\.id)); p.albums = releases(full + p.albums.filter { !ids.contains($0.id) }, .all); p.fullAlbums = true }
        artistPages[id] = (Date(), p)
        return Uploads.shared.adding(to: p, id)
    }
    func album(_ id: String) async throws -> AlbumPage {
        if Uploads.isUpload(album: id) { return try await Uploads.shared.page(id) }
        if OwnSongs.isOwn(album: id) { if let p = OwnSongs.shared.page(id) { return p }; throw CancellationError() }
        if let c = cachedAlbum(id) { return c }
        if let t = albumLoads[id] { return try await t.value }
        let t = Task { try await self.call("album", [id], as: AlbumPage.self) }
        albumLoads[id] = t; defer { albumLoads[id] = nil }
        let p = try await t.value; albumPages[id] = (Date(), p); AlbumCovers.teach(id, p); return p
    }
    /// Which album each song is on, remembered between launches (it never changes).
    private lazy var songAlbums: [String: String] = UserDefaults.standard.dictionary(forKey: "songAlbums") as? [String: String] ?? [:]
    func knownAlbum(_ t: Track) -> String? { if let e = AlbumCovers.album(of: t) { return e.id }; return if let a = t.album, a.id.hasPrefix("MPRE") { a.id } else { songAlbums[t.id] } }
    /// An album page by its id, or the album `song` is on. A song with no album gives a page with just that song.
    func album(_ id: String, song: Track?) async throws -> (id: String, page: AlbumPage) {
        guard let t = song else { let p = try await album(id); Player.shared.readySongs(p.songs); return (id, p) }
        var real = knownAlbum(t)
        if real == nil, let found = try await call("songAlbum", [t.id], as: String?.self), !found.isEmpty {
            real = found
            if songAlbums.count > 1500 { songAlbums = [:] }
            songAlbums[t.id] = found; UserDefaults.standard.set(songAlbums, forKey: "songAlbums")
        }
        if let real { let p = try await album(real); Player.shared.readySongs(p.songs); return (real, p) }
        return ("", AlbumPage(title: t.title, artists: t.artists, year: "", thumb: t.art, songs: [t]))
    }
    func upNext(_ id: String) async throws -> [Track] { if Uploads.isUpload(id) || OwnSongs.isOwn(id) { return await Uploads.shared.upNext(id) }; return try await call("upNext", [id], as: [Track].self) }
    /// Gets streaming details for songs the user is likely to tap next (skips ones already cached).
    func prepare(_ tracks: [Track]) {
        let ids = tracks.prefix(6).map(\.id).filter { !Library.shared.hasAudio($0) && !Uploads.isUpload($0) && !OwnSongs.isOwn($0) }
        guard !ids.isEmpty else { return }
        Task { _ = try? await call("prepare", [ids], as: Bool.self) }
    }

    /// Starts downloading a song's audio (AAC/m4a). The job can be played while it downloads (StreamLoader).
    func startDownload(_ videoId: String, to dest: URL) -> DownloadJob {
        let job = DownloadJob(videoId: videoId, dest: dest)
        if Uploads.isUpload(videoId) { Uploads.shared.download(job); return job }
        // Your own files are only on the phone they were added on: nothing to fetch.
        if OwnSongs.isOwn(videoId) { job.fail("this song's file isn't on this phone"); return job }
        jobs[job.id] = job
        Task {
            await waitReady()
            let a = String(data: try! JSONSerialization.data(withJSONObject: [job.id, videoId]), encoding: .utf8)!
            webView.evaluateJavaScript("shir.fetchAudio(...\(a)); 0", completionHandler: nil)
        }
        return job
    }

    nonisolated static let ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_6) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"
    nonisolated func rangeGet(_ url: URL, _ from: Int, _ to: Int) async throws -> (Int, Data) {
        var r = URLRequest(url: url)
        r.timeoutInterval = 12
        r.setValue("bytes=\(from)-\(to)", forHTTPHeaderField: "Range")
        r.setValue(Self.ua, forHTTPHeaderField: "User-Agent")
        let (d, resp) = try await URLSession.shared.data(for: r)
        return ((resp as? HTTPURLResponse)?.statusCode ?? 0, d)
    }
    /// Streams the first ~1 MB of a plain link into a throwaway job (for the instant start).
    func startPreview(_ videoId: String, url: URL, length: Int, durationMs: Double) -> DownloadJob {
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("\(videoId)-preview.m4a")
        let job = DownloadJob(videoId: videoId, dest: dest)
        job.started(length: length, durationMs: durationMs)
        Task {
            var r = URLRequest(url: url)
            r.setValue("bytes=0-\(min(length, 1_048_576) - 1)", forHTTPHeaderField: "Range")
            do {
                let (bytes, resp) = try await URLSession.shared.bytes(for: r)
                guard let h = resp as? HTTPURLResponse, h.statusCode == 206 || h.statusCode == 200 else { job.fail("preview \((resp as? HTTPURLResponse)?.statusCode ?? 0)"); return }
                var buf = Data(); buf.reserveCapacity(65_536)
                for try await b in bytes { buf.append(b); if buf.count >= 65_536 { job.append(buf); buf.removeAll(keepingCapacity: true) } }
                if !buf.isEmpty { job.append(buf) }
                // Not complete(): the rest of the song comes from the main stream.
            } catch { job.fail(error.localizedDescription) }
        }
        return job
    }

    /// Plain range download of a direct link. Before writing anything it checks that YouTube serves past the
    /// first megabyte (links without a valid token stop there); if not, it falls back to the SABR stream.
    private func directDownload(_ job: DownloadJob, url: URL, length: Int, durationMs: Double) {
        job.native = true
        Task {
            let t0 = Date()
            do {
                async let head = rangeGet(url, 0, min(length, 262_144) - 1)
                async let probe: (Int, Data)? = length > 1_200_000 ? rangeGet(url, 1_100_000, 1_100_001) : nil
                let (hs, hd) = try await head
                let p = try await probe
                guard hs == 206 || hs == 200, p == nil || p!.0 == 206 else {
                    throw NSError(domain: "Shir", code: 3, userInfo: [NSLocalizedDescriptionKey: "direct refused \(hs)/\(p?.0 ?? 0)"])
                }
                addLog(String(format: "timing \(job.videoId): direct first bytes %.2fs", Date().timeIntervalSince(t0)))
                job.link = url; job.head = hd
                job.started(length: length, durationMs: durationMs)
                job.append(hd)
                // Rest of the song: 512 KB pieces, 4 downloading at once, handed to the player in order.
                var off = hd.count
                let piece = 524_288
                var starts: [Int] = []
                var x = off; while x < length { starts.append(x); x += piece }
                var tasks: [Int: Task<Data, Error>] = [:]
                let get: (Int) -> Task<Data, Error> = { [weak self] st in
                    Task.detached {
                        guard let self else { throw CancellationError() }
                        // Patchy signal (driving): try this piece again for a while instead of giving up the whole song.
                        for wait in [0, 0.5, 1, 2, 4, 6] {
                            if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
                            do {
                                let (code, d) = try await self.rangeGet(url, st, min(length, st + piece) - 1)
                                if (code == 206 || code == 200) && !d.isEmpty { return d }
                                if code == 403 || code == 410 { break }      // the link itself is no good any more
                            } catch is CancellationError { throw CancellationError() } catch {}
                        }
                        throw NSError(domain: "Shir", code: 4, userInfo: [NSLocalizedDescriptionKey: "direct piece \(st) refused"])
                    }
                }
                for (i, st) in starts.enumerated() {
                    var k = i; while k < min(starts.count, i + (job.gentle ? 1 : 4)) { if tasks[k] == nil { tasks[k] = get(starts[k]) }; k += 1 }
                    let d = try await tasks[i]!.value
                    tasks[i] = nil
                    job.append(d); off = st + d.count
                }
                guard off >= length else { throw NSError(domain: "Shir", code: 4, userInfo: [NSLocalizedDescriptionKey: "direct cut at \(off)"]) }
                jobs.removeValue(forKey: job.id)?.complete()
            } catch {
                if job.written == 0 {
                    addLog("direct off for \(job.videoId): \(error.localizedDescription) – using SABR")
                    await waitReady()
                    job.native = false
                    let a = String(data: try! JSONSerialization.data(withJSONObject: [job.id, job.videoId, true]), encoding: .utf8)!
                    webView.evaluateJavaScript("shir.fetchAudio(...\(a)); 0", completionHandler: nil)
                } else {
                    addLog("direct broke for \(job.videoId): \(error.localizedDescription)")
                    jobs.removeValue(forKey: job.id)?.fail(error.localizedDescription)
                }
            }
        }
    }

    /// Downloads a song's audio to `dest` and returns it when complete.
    func download(_ videoId: String, to dest: URL) async throws -> URL {
        try await startDownload(videoId, to: dest).finished()
    }

    // Messages from JS.
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let d = m.body as? [String: Any], let type = d["type"] as? String else { return }
        let job = d["job"] as? String ?? ""
        switch type {
        case "log":
            let t = d["text"] as? String ?? ""
            addLog(t)
            if t == "innertube ready" { ready = true; restarting = false; tries = 0; readyWaiters.forEach { $0.resume() }; readyWaiters = [] }
        case "error": addLog("ERROR " + (d["text"] as? String ?? ""))
        case "preview":
            if let j = jobs[job], let u = d["url"] as? String, let url = URL(string: u) {
                j.setPreview(url, length: d["length"] as? Int ?? 0, durationMs: d["durationMs"] as? Double ?? 0)
            }
        case "direct":
            if let j = jobs[job], let u = d["url"] as? String, let url = URL(string: u) {
                directDownload(j, url: url, length: d["length"] as? Int ?? 0, durationMs: d["durationMs"] as? Double ?? 0)
            }
        case "start": jobs[job]?.started(length: d["length"] as? Int ?? 0, durationMs: d["durationMs"] as? Double ?? 0)
        case "chunk":
            if let s = d["data"] as? String, let data = Data(base64Encoded: s) { jobs[job]?.append(data) }
        case "done": jobs.removeValue(forKey: job)?.complete()
        case "failed":
            let t = d["text"] as? String ?? "failed"
            addLog("download failed: " + t)
            jobs.removeValue(forKey: job)?.fail(t)
        default: break
        }
    }

    // Network bridge: JS fetch -> URLSession (no CORS).
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let d = m.body as? [String: Any], let s = d["url"] as? String, let url = URL(string: s) else {
            replyHandler(nil, "bad request"); return }
        var req = URLRequest(url: url)
        req.httpMethod = d["method"] as? String ?? "GET"
        for (k, v) in d["headers"] as? [String: String] ?? [:] { req.setValue(v, forHTTPHeaderField: k) }
        if req.value(forHTTPHeaderField: "User-Agent") == nil { req.setValue(webView.customUserAgent, forHTTPHeaderField: "User-Agent") }
        if let b = d["body"] as? String { req.httpBody = Data(base64Encoded: b) }
        send(req, retry: true, replyHandler)
    }
    /// Runs one request for the page; a timeout or dropped connection is retried once on a fresh session.
    private func send(_ req: URLRequest, retry: Bool, _ replyHandler: @escaping (Any?, String?) -> Void) {
        session.dataTask(with: req) { [weak self] data, resp, err in
            if let e = err as? URLError, resp == nil, retry,
               [.timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost, .secureConnectionFailed].contains(e.code) {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.addLog("net retry after \(e.code.rawValue): \(req.url?.host ?? "")")
                    self.freshSession()
                    self.send(req, retry: false, replyHandler)
                }
                return
            }
            let http = resp as? HTTPURLResponse
            var headers: [String: String] = [:]
            for (k, v) in http?.allHeaderFields ?? [:] where "\(k)".lowercased() != "content-encoding" { headers["\(k)"] = "\(v)" }
            let reply: [String: Any] = ["status": http?.statusCode ?? 599, "headers": headers,
                                        "body": (data ?? Data()).base64EncodedString()]
            DispatchQueue.main.async {
                if let err, http == nil { replyHandler(nil, err.localizedDescription) } else { replyHandler(reply, nil) }
            }
        }.resume()
    }
}
