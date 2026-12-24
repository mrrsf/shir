import Foundation
import AuthenticationServices
import CryptoKit

/// "Connect Spotify": you sign in on Spotify's own page and Shir reads your playlists, liked songs, singers and top songs, once.
/// Nothing is kept afterwards. Spotify only allows accounts that were added to Shir's app on its developer site;
/// everyone else uses the files.
@MainActor final class SpotifyConnect: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = SpotifyConnect()
    struct Problem: LocalizedError { var errorDescription: String? }
    private let client = "63f552cd209548268ec3247313c714ce", back = "shir://spotify-callback"
    private var session: ASWebAuthenticationSession?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }
    private static func url64(_ d: Data) -> String { d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }

    /// nil = you closed the page.
    func read(_ progress: @escaping (String) -> Void) async throws -> SpotifyData? {
        let secret = Self.url64(Data((0..<48).map { _ in UInt8.random(in: 0...255) })), state = UUID().uuidString
        var c = URLComponents(string: "https://accounts.spotify.com/authorize")!
        c.queryItems = [.init(name: "client_id", value: client), .init(name: "response_type", value: "code"), .init(name: "redirect_uri", value: back), .init(name: "state", value: state),
                        .init(name: "code_challenge_method", value: "S256"), .init(name: "code_challenge", value: Self.url64(Data(SHA256.hash(data: Data(secret.utf8))))),
                        .init(name: "scope", value: "user-library-read playlist-read-private playlist-read-collaborative user-follow-read user-top-read user-read-recently-played")]
        let page = c.url!
        let answer: URL? = try await withCheckedThrowingContinuation { k in
            let s = ASWebAuthenticationSession(url: page, callbackURLScheme: "shir") { u, e in
                if let u { k.resume(returning: u) }
                else if (e as? ASWebAuthenticationSessionError)?.code == .canceledLogin { k.resume(returning: nil) }
                else { k.resume(throwing: e ?? Problem(errorDescription: "Spotify's page didn't open.")) }
            }
            s.presentationContextProvider = self; session = s
            if !s.start() { k.resume(throwing: Problem(errorDescription: "Spotify's page didn't open.")) }
        }
        session = nil
        guard let answer else { return nil }
        let q = URLComponents(url: answer, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ n: String) -> String? { q.first { $0.name == n }?.value }
        if value("error") == "access_denied" { return nil }
        guard value("state") == state, let code = value("code") else { throw Problem(errorDescription: "Spotify didn't finish signing in. Try again.") }
        progress("Signing in…")
        var r = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!); r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var f = URLComponents(); f.queryItems = [.init(name: "grant_type", value: "authorization_code"), .init(name: "code", value: code), .init(name: "redirect_uri", value: back), .init(name: "client_id", value: client), .init(name: "code_verifier", value: secret)]
        r.httpBody = Data((f.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        let (d, _) = try await URLSession.shared.data(for: r)
        guard let token = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["access_token"] as? String else { throw Problem(errorDescription: "Spotify didn't finish signing in. Try again.") }
        return try await library(token, progress)
    }

    private func get(_ u: String, _ token: String) async throws -> [String: Any] {
        guard let url = URL(string: u.hasPrefix("https://api.spotify.com/") ? u : "https://api.spotify.com/v1/" + u) else { return [:] }
        for _ in 0..<4 {
            var r = URLRequest(url: url); r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (d, resp) = try await URLSession.shared.data(for: r); let h = resp as? HTTPURLResponse
            switch h?.statusCode ?? 0 {
            case 200: return (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            case 429:
                let wait = Double(h?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 5
                guard wait < 60 else { throw Problem(errorDescription: "Spotify wants a break. Try again later.") }
                try await Task.sleep(nanoseconds: UInt64((wait + 1) * 1e9))
            case let c:
                Backend.shared.addLog("spotify: HTTP \(c) \(url.path) \(String(decoding: d.prefix(160), as: UTF8.self))")
                throw Refused(code: c)
            }
        }
        throw Problem(errorDescription: "Spotify wants a break. Try again later.")
    }
    private struct Refused: Error { var code: Int }
    /// Every page of a list.
    private func all(_ u: String, _ token: String, in key: String? = nil) async throws -> [[String: Any]] {
        var out: [[String: Any]] = [], next: String? = u
        while let n = next, out.count < 10_000 {
            let j = try await get(n, token), p = key.flatMap { j[$0] as? [String: Any] } ?? j
            out += p["items"] as? [[String: Any]] ?? []; next = p["next"] as? String
        }
        return out
    }
    private func song(_ d: [String: Any]?) -> SpotifyData.Song? {
        guard let d, d["type"] as? String != "episode", let t = d["name"] as? String, let a = (d["artists"] as? [[String: Any]])?.first?["name"] as? String, !t.isEmpty, !a.isEmpty else { return nil }
        return .init(title: t, artist: a, album: (d["album"] as? [String: Any])?["name"] as? String ?? "", seconds: (d["duration_ms"] as? Double).map { Int(($0 / 1000).rounded()) },
                     others: ((d["artists"] as? [[String: Any]])?.dropFirst().compactMap { $0["name"] as? String }).flatMap { $0.isEmpty ? nil : $0 },
                     isrc: ((d["external_ids"] as? [String: Any])?["isrc"] as? String).map { $0.uppercased().filter { $0.isLetter || $0.isNumber } }.flatMap { $0.count == 12 ? $0 : nil })
    }
    private func library(_ token: String, _ progress: (String) -> Void) async throws -> SpotifyData {
        var out = SpotifyData()
        progress("Reading your liked songs…")
        do { out.liked = try await all("me/tracks?limit=50", token).compactMap { song($0["track"] as? [String: Any] ?? $0["item"] as? [String: Any]) } }
        catch let e as Refused {
            throw Problem(errorDescription: e.code == 403 ? "Spotify doesn't allow this account to connect yet. Bring your music in with the files below: they work for everyone." : "Spotify didn't answer (\(e.code)). Try again later.")
        }
        progress("Reading your playlists…")
        for p in (try? await all("me/playlists?limit=50", token)) ?? [] {
            guard let id = p["id"] as? String, let name = p["name"] as? String else { continue }
            progress("Reading “\(name)”…")
            // Spotify only opens up your own playlists; ones you follow by others come back empty or refused.
            let s = ((try? await all("playlists/\(id)/items?limit=50", token)) ?? []).compactMap { song($0["item"] as? [String: Any] ?? $0["track"] as? [String: Any]) }
            if s.isEmpty { out.closed.append(name) } else { out.lists.append(.init(name: name, songs: s)) }
        }
        progress("Reading what you play most…")
        var top: [SpotifyData.Song] = [], seen = Set<SpotifyData.Song>()
        for t in ["short_term", "medium_term"] { top += ((try? await get("me/top/tracks?limit=50&time_range=\(t)", token))?["items"] as? [[String: Any]] ?? []).compactMap(song).filter { seen.insert($0).inserted } }
        if !top.isEmpty { out.lists.append(.init(name: "Top Songs from Spotify", songs: top)) }
        out.artists = ((try? await all("me/following?type=artist&limit=50", token, in: "artists")) ?? []).compactMap { $0["name"] as? String }
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; let plain = ISO8601DateFormatter()
        for e in (try? await get("me/player/recently-played?limit=50", token))?["items"] as? [[String: Any]] ?? [] {
            if let s = song(e["track"] as? [String: Any]), let w = e["played_at"] as? String, let at = iso.date(from: w) ?? plain.date(from: w) { out.plays.append(.init(song: s, at: at.timeIntervalSince1970)) }
        }
        out.plays.sort { $0.at < $1.at }
        return out
    }
}
