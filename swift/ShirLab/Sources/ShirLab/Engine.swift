import Foundation
import WebKit
import AVFoundation
import MediaPlayer

struct Song: Identifiable, Hashable { let id: String; let title: String; let artist: String; let thumb: String }

/// Runs the YouTube JavaScript backend (youtubei.js + googlevideo + bgutils) in a hidden WKWebView.
/// All its network requests come back here (no CORS), and audio bytes are streamed to a local file.
@MainActor
final class Engine: NSObject, ObservableObject, WKScriptMessageHandler, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
    static let shared = Engine()
    @Published var results: [Song] = []
    @Published var status = "Starting…"
    @Published var nowPlaying = ""
    @Published var isPlaying = false
    @Published var log: [String] = []

    let webView: WKWebView
    private var player: AVPlayer?
    private var file: FileHandle?
    private var fileURL: URL?
    private var bytes = 0
    private var expected = 0
    private var started = false
    private let session = URLSession(configuration: .ephemeral)

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        cfg.mediaTypesRequiringUserActionForPlayback = []
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 2, height: 2), configuration: cfg)
        super.init()
        cfg.userContentController.add(self, name: "shir")
        cfg.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "net")
        webView.navigationDelegate = self
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        webView.loadHTMLString("<!DOCTYPE html><html><head><meta charset=utf-8></head><body></body></html>",
                               baseURL: URL(string: "https://www.youtube.com/"))
        let rc = MPRemoteCommandCenter.shared()
        rc.playCommand.addTarget { [weak self] _ in self?.player?.play(); self?.isPlaying = true; return .success }
        rc.pauseCommand.addTarget { [weak self] _ in self?.player?.pause(); self?.isPlaying = false; return .success }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let url = Bundle.module.url(forResource: "shir", withExtension: "js"),
              let js = try? String(contentsOf: url, encoding: .utf8) else { status = "shir.js missing"; return }
        webView.evaluateJavaScript(js) { [weak self] _, err in
            if let err { self?.status = "JS load error: \(err)"; return }
            self?.webView.evaluateJavaScript("shir.init()")
        }
    }

    func search(_ q: String) {
        status = "Searching…"
        call("shir.search", q)
    }

    func play(_ s: Song) {
        player?.pause(); player = nil; started = false; bytes = 0; expected = 0
        nowPlaying = "\(s.title) — \(s.artist)"
        status = "Loading…"
        call("shir.play", s.id)
    }

    func togglePause() {
        guard let p = player else { return }
        if isPlaying { p.pause() } else { p.play() }
        isPlaying.toggle()
    }

    private func call(_ fn: String, _ arg: String) {
        let a = String(data: try! JSONSerialization.data(withJSONObject: [arg]), encoding: .utf8)!
        webView.evaluateJavaScript("\(fn)(...\(a))")
    }

    private func addLog(_ s: String) { log.append(s); if log.count > 60 { log.removeFirst() } }

    // Messages from JS.
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let d = m.body as? [String: Any], let type = d["type"] as? String else { return }
        switch type {
        case "loaded": addLog("js loaded")
        case "log": let t = d["text"] as? String ?? ""; addLog(t); if t == "innertube ready" { status = "Ready" }
        case "error": let t = d["text"] as? String ?? "?"; status = "Error"; addLog("ERROR " + t)
        case "results":
            results = (d["items"] as? [[String: Any]] ?? []).map {
                Song(id: $0["id"] as? String ?? "", title: $0["title"] as? String ?? "",
                     artist: $0["artist"] as? String ?? "", thumb: $0["thumb"] as? String ?? "") }
            status = "\(results.count) results"
        case "start":
            expected = d["length"] as? Int ?? 0
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(d["videoId"] as? String ?? "a").m4a")
            try? FileManager.default.removeItem(at: url)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            fileURL = url; file = try? FileHandle(forWritingTo: url)
            addLog("start \(d["mime"] as? String ?? "") \(expected) bytes")
        case "chunk":
            if let s = d["data"] as? String, let data = Data(base64Encoded: s) {
                file?.write(data); bytes += data.count
                status = expected > 0 ? "Buffering \(bytes * 100 / expected)%" : "Buffering \(bytes / 1024) KB"
            }
        case "done":
            try? file?.close(); file = nil
            addLog("done \(bytes) bytes")
            startPlayback()
        default: break
        }
    }

    private func startPlayback() {
        guard let url = fileURL, !started else { return }
        started = true
        try? AVAudioSession.sharedInstance().setActive(true)
        let p = AVPlayer(url: url)
        player = p; p.play(); isPlaying = true; status = "Playing"
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [MPMediaItemPropertyTitle: nowPlaying]
    }

    // Network bridge: JS fetch -> URLSession.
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
            for (k, v) in http?.allHeaderFields ?? [:] { headers["\(k)"] = "\(v)" }
            let reply: [String: Any] = ["status": http?.statusCode ?? 599, "headers": headers,
                                        "body": (data ?? Data()).base64EncodedString()]
            DispatchQueue.main.async {
                if let err, http == nil { replyHandler(nil, err.localizedDescription) } else { replyHandler(reply, nil) }
            }
        }.resume()
    }
}
