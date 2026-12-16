import Foundation
import WebKit

// MARK: - Models (plain data from the JavaScript backend)

struct ArtistRef: Codable, Hashable { var name: String; var id: String }
struct AlbumRef: Codable, Hashable { var id: String; var name: String }

struct Track: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var artists: [ArtistRef]
    var album: AlbumRef?
    var thumb: String
    var duration: Int
    var videoType: String?
    var artistLine: String { artists.map(\.name).joined(separator: ", ") }
}

struct AlbumItem: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var artists: [ArtistRef]
    var year: String?
    var thumb: String
}

struct ArtistItem: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var thumb: String
}

struct SearchResults: Codable { var songs: [Track] = []; var albums: [AlbumItem] = []; var artists: [ArtistItem] = [] }
struct ArtistPage: Codable { var name: String; var thumb: String; var songs: [Track]; var albums: [AlbumItem]; var artists: [ArtistItem] }
struct AlbumPage: Codable { var title: String; var artists: [ArtistRef]; var year: String; var thumb: String; var songs: [Track] }

/// Bigger artwork from a YouTube thumbnail URL (they come in at 60px).
func artURL(_ s: String, _ size: Int = 544) -> URL? {
    guard !s.isEmpty else { return nil }
    let r = s.replacingOccurrences(of: #"=w\d+-h\d+"#, with: "=w\(size)-h\(size)", options: .regularExpression)
    return URL(string: r.hasPrefix("//") ? "https:" + r : r)
}

// MARK: - Backend: hidden WKWebView running youtubei.js + googlevideo + bgutils

@MainActor
final class Backend: NSObject, ObservableObject, WKScriptMessageHandler, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
    static let shared = Backend()
    @Published var ready = false
    @Published var log: [String] = []
    let webView: WKWebView
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.httpCookieStorage = HTTPCookieStorage.shared
        return URLSession(configuration: c)
    }()
    private var readyWaiters: [CheckedContinuation<Void, Never>] = []

    // Audio download jobs.
    private struct Job { var file: FileHandle; var url: URL; var cont: CheckedContinuation<URL, Error>; var bytes = 0 }
    private var jobs: [String: Job] = [:]
    var onProgress: ((String, Int) -> Void)?

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 2, height: 2), configuration: cfg)
        super.init()
        cfg.userContentController.add(self, name: "shir")
        cfg.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "net")
        webView.navigationDelegate = self
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        webView.loadHTMLString("<!DOCTYPE html><html><head><meta charset=utf-8></head><body></body></html>",
                               baseURL: URL(string: "https://www.youtube.com/"))
    }

    func addLog(_ s: String) { log.append(s); if log.count > 200 { log.removeFirst(log.count - 200) } }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let url = Bundle.module.url(forResource: "shir", withExtension: "js"),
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
        let r = try await webView.callAsyncJavaScript("return JSON.stringify(await shir.\(fn)(...\(argJSON)))",
                                                      arguments: [:], in: nil, contentWorld: .page)
        guard let s = r as? String, let d = s.data(using: .utf8) else { throw NSError(domain: "Shir", code: 1) }
        return try JSONDecoder().decode(T.self, from: d)
    }

    func search(_ q: String, _ type: String?) async throws -> SearchResults {
        try await call("search", [q, type ?? NSNull()], as: SearchResults.self)
    }
    func artist(_ id: String) async throws -> ArtistPage { try await call("artist", [id], as: ArtistPage.self) }
    func album(_ id: String) async throws -> AlbumPage { try await call("album", [id], as: AlbumPage.self) }
    func upNext(_ id: String) async throws -> [Track] { try await call("upNext", [id], as: [Track].self) }

    /// Downloads a song's audio (AAC/m4a) to `dest` and returns it when complete.
    func download(_ videoId: String, to dest: URL) async throws -> URL {
        await waitReady()
        let job = UUID().uuidString
        let tmp = dest.appendingPathExtension("part")
        try? FileManager.default.removeItem(at: tmp)
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        let fh = try FileHandle(forWritingTo: tmp)
        let url: URL = try await withCheckedThrowingContinuation { cont in
            jobs[job] = Job(file: fh, url: tmp, cont: cont)
            let a = String(data: try! JSONSerialization.data(withJSONObject: [job, videoId]), encoding: .utf8)!
            webView.evaluateJavaScript("shir.fetchAudio(...\(a))")
        }
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: url, to: dest)
        return dest
    }

    // Messages from JS.
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let d = m.body as? [String: Any], let type = d["type"] as? String else { return }
        let job = d["job"] as? String ?? ""
        switch type {
        case "log":
            let t = d["text"] as? String ?? ""
            addLog(t)
            if t == "innertube ready" { ready = true; readyWaiters.forEach { $0.resume() }; readyWaiters = [] }
        case "error": addLog("ERROR " + (d["text"] as? String ?? ""))
        case "chunk":
            if let s = d["data"] as? String, let data = Data(base64Encoded: s), var j = jobs[job] {
                j.file.write(data); j.bytes += data.count; jobs[job] = j
                onProgress?(job, j.bytes)
            }
        case "done":
            if let j = jobs.removeValue(forKey: job) { try? j.file.close(); j.cont.resume(returning: j.url) }
        case "failed":
            let t = d["text"] as? String ?? "failed"
            addLog("download failed: " + t)
            if let j = jobs.removeValue(forKey: job) { try? j.file.close(); j.cont.resume(throwing: NSError(domain: "Shir", code: 2, userInfo: [NSLocalizedDescriptionKey: t])) }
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
        session.dataTask(with: req) { data, resp, err in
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
