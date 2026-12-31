import Foundation

/// Gets songs straight from YouTube, from the Watch itself: no iPhone and no server of ours in between.
/// The same first way as the iPhone app (entry.js visionLink): a visitor ID (a tiny request; the big watch page only if that fails), then one request
/// that answers with a plain audio link. Needs no browser, which watchOS doesn't have.
actor Direct {
    static let shared = Direct()
    struct Refused: Error, CustomStringConvertible { let why: String; var description: String { why } }
    private struct Link { let url: URL, length: Int, until: Date; var loud: Double? = nil }
    private struct Client { let host: String, version: String, agent: String, about: [String: String] }
    private static let agent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_6) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"
    private static let old = ["clientName": "VISIONOS", "clientVersion": "0.1", "deviceMake": "Apple", "deviceModel": "RealityDevice14,1", "osName": "VISION_OS", "osVersion": "1.3", "platform": "MOBILE"]
    private static let clients = [Client(host: "music.youtube.com", version: "0.1", agent: agent, about: old), Client(host: "www.youtube.com", version: "0.1", agent: agent, about: old)]

    private var links: [String: Link] = [:]
    private var asking: [String: Task<Link, Error>] = [:]
    private var visitorTask: Task<String, Error>?
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral; c.timeoutIntervalForRequest = 15; c.waitsForConnectivity = false; return URLSession(configuration: c)
    }()

    /// The song's audio link. `fresh` asks again: a link only works on the connection it was made on (Wi-Fi or mobile data).
    func link(_ id: String, fresh: Bool = false) async throws -> URL { try await find(id, fresh).url }

    /// How loud the song was recorded (LUFS), which comes with its link.
    func loudness(_ id: String) async -> Double? { try? await find(id, false).loud }

    /// The song's audio as one download. YouTube wants a range with an end.
    func request(_ id: String, fresh: Bool = false) async throws -> (URLRequest, length: Int) {
        let l = try await find(id, fresh)
        var r = URLRequest(url: l.url); r.setValue(Self.agent, forHTTPHeaderField: "User-Agent")
        if l.length > 0 { r.setValue("bytes=0-\(l.length - 1)", forHTTPHeaderField: "Range") }
        return (r, l.length)
    }

    private func find(_ id: String, _ fresh: Bool) async throws -> Link {
        #if DEBUG
        // Simulator test: a song from the test machine itself instead of YouTube.
        if ProcessInfo.processInfo.arguments.contains("-testserver") { return Link(url: URL(string: "http://127.0.0.1:8765/test.m4a?\(id)")!, length: 0, until: .distantFuture) }
        #endif
        if resting { throw Refused(why: "resting: YouTube asked for a sign-in") }
        if fresh { links[id] = nil } else if let l = links[id], l.until > Date() { return l }
        if let t = asking[id] { return try await t.value }
        let t = Task { try await self.ask(id) }
        asking[id] = t; defer { asking[id] = nil }
        let l = try await t.value
        if links.count > 100 { links = links.filter { $0.value.until > Date() } }
        links[id] = l
        return l
    }

    /// YouTube asked this Watch to prove it isn't a bot. That is a no: don't ask again for half a day.
    private(set) var resting: Bool {
        get { UserDefaults.standard.double(forKey: "w.restUntil") > Date().timeIntervalSince1970 }
        set { UserDefaults.standard.set(newValue ? Date().timeIntervalSince1970 + 12 * 3600 : 0, forKey: "w.restUntil") }
    }

    private func ask(_ id: String) async throws -> Link {
        var why = "no answer"
        for go in 0 ..< 2 {
            let v = try await visitor(new: go > 0)
            for c in Self.clients {
                var about: [String: String] = c.about; about["hl"] = "en"; about["gl"] = "US"; about["visitorData"] = v
                var r = URLRequest(url: URL(string: "https://\(c.host)/youtubei/v1/player?prettyPrint=false")!); r.httpMethod = "POST"
                for (k, x) in ["Content-Type": "application/json", "User-Agent": c.agent, "X-YouTube-Client-Name": "101", "X-YouTube-Client-Version": c.version, "X-Goog-Visitor-Id": v] { r.setValue(x, forHTTPHeaderField: k) }
                r.httpBody = try JSONSerialization.data(withJSONObject: ["videoId": id, "context": ["client": about], "contentCheckOk": true, "racyCheckOk": true] as [String: Any])
                let (d, _) = try await session.data(for: r)
                guard let a = try? JSONDecoder().decode(Answer.self, from: d) else { why = "unreadable answer"; continue }
                if a.playabilityStatus?.status == "LOGIN_REQUIRED", (a.playabilityStatus?.reason ?? "").contains("bot") { resting = true; throw Refused(why: a.playabilityStatus?.reason ?? "") }
                guard a.playabilityStatus?.status == "OK" else { why = a.playabilityStatus?.reason ?? a.playabilityStatus?.status ?? "refused"; continue }
                let best = (a.streamingData?.adaptiveFormats ?? []).filter { $0.url != nil && ($0.mimeType ?? "").hasPrefix("audio/mp4") }.max { ($0.bitrate ?? 0) < ($1.bitrate ?? 0) }
                guard let best, let u = best.url.flatMap(URL.init(string:)) else { why = "no plain link"; continue }
                let lasts = Double(a.streamingData?.expiresInSeconds ?? "") ?? 3600
                return Link(url: u, length: Int(best.contentLength ?? "") ?? 0, until: Date().addingTimeInterval(max(60, lasts - 1800)), loud: a.playerConfig?.audioConfig?.lufs)
            }
        }
        throw Refused(why: why)
    }
    private struct Answer: Decodable {
        struct Status: Decodable { var status: String?; var reason: String? }
        struct Format: Decodable { var url: String?; var mimeType: String?; var bitrate: Int?; var contentLength: String? }
        struct Streams: Decodable { var expiresInSeconds: String?; var adaptiveFormats: [Format]? }
        /// How loud the song was recorded: YouTube measures it itself.
        struct Audio: Decodable { var trackAbsoluteLoudnessLkfs: Double?; var perceptualLoudnessDb: Double?; var loudnessDb: Double?; var lufs: Double? { trackAbsoluteLoudnessLkfs ?? perceptualLoudnessDb ?? loudnessDb.map { $0 - 14 } } }
        struct Config: Decodable { var audioConfig: Audio? }
        var playabilityStatus: Status?; var streamingData: Streams?; var playerConfig: Config?
    }

    // MARK: Visitor ID (kept for half a day)

    private func visitor(new: Bool) async throws -> String {
        let d = UserDefaults.standard
        if !new, let v = d.string(forKey: "w.visitor"), Date().timeIntervalSince1970 - d.double(forKey: "w.visitorAt") < 12 * 3600 { return v }
        if let t = visitorTask { return try await t.value }
        let session = session
        let t = Task { () throws -> String in
            // The small way: under 1 KB. The watch page is 1.4 MB, too much for a Watch on its own connection.
            var small = "?"
            do {
                var q = URLRequest(url: URL(string: "https://music.youtube.com/youtubei/v1/visitor_id?prettyPrint=false")!); q.httpMethod = "POST"
                let web = "2.20261201.00.00"
                for (k, x) in ["Content-Type": "application/json", "User-Agent": Self.agent, "X-YouTube-Client-Name": "1", "X-YouTube-Client-Version": web] { q.setValue(x, forHTTPHeaderField: k) }
                q.httpBody = try JSONSerialization.data(withJSONObject: ["context": ["client": ["clientName": "WEB", "clientVersion": web, "hl": "en", "gl": "US"]]])
                let (d, r) = try await session.data(for: q)
                let c = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["responseContext"] as? [String: Any]
                if let v = c?["visitorData"] as? String, !v.isEmpty { return v.removingPercentEncoding ?? v }
                small = "\((r as? HTTPURLResponse)?.statusCode ?? 0)/\(d.count)B"
            } catch { small = "\((error as NSError).code)" }
            var r = URLRequest(url: URL(string: "https://www.youtube.com/watch?v=jNQXAC9IVRw&app=desktop")!)
            r.setValue(Self.agent, forHTTPHeaderField: "User-Agent"); r.setValue("text/html", forHTTPHeaderField: "Accept"); r.setValue("SOCS=CAI", forHTTPHeaderField: "Cookie")
            let (data, page) = try await session.data(for: r)
            guard let v = Self.visitorID(in: String(decoding: data, as: UTF8.self)) else { throw Refused(why: "no visitor ID: small \(small), page \((page as? HTTPURLResponse)?.statusCode ?? 0)/\(data.count)B") }
            return v
        }
        visitorTask = t; defer { visitorTask = nil }
        let v = try await t.value
        d.set(v, forKey: "w.visitor"); d.set(Date().timeIntervalSince1970, forKey: "w.visitorAt")
        return v
    }
    static func visitorID(in page: String) -> String? {
        for key in ["\"VISITOR_DATA\":\"", "\"visitorData\":\""] {
            guard let a = page.range(of: key), let b = page[a.upperBound...].firstIndex(of: "\"") else { continue }
            let raw = page[a.upperBound ..< b].replacingOccurrences(of: "\\u003d", with: "=").replacingOccurrences(of: "\\u0026", with: "&")
            if !raw.isEmpty { return raw.removingPercentEncoding ?? raw }
        }
        return nil
    }
}
