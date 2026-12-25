import SwiftUI
import UIKit

/// Downloads and caches artwork. Replaces AsyncImage, which uses the shared network session: after Shir has been
/// in the background its connections can be dead, and AsyncImage then gives up for good (artwork stayed blank).
/// Here the session is renewed when the app comes back, every failure is retried once, and images that failed
/// load again as soon as the app is active.
@MainActor final class ImageStore {
    static let shared = ImageStore()
    private let cache = NSCache<NSURL, UIImage>()
    private var session = ImageStore.makeSession()
    private var inflight: [URL: Task<UIImage?, Never>] = [:]
    private static func makeSession() -> URLSession {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 12
        c.requestCachePolicy = .returnCacheDataElseLoad
        c.urlCache = saved
        return URLSession(configuration: c)
    }
<<<<<<< HEAD
=======
    /// Covers already downloaded, in a folder of their own. One for every session: a new one per session, all on the same
    /// folder, got in each other's way and covers were downloaded again.
    nonisolated private static let saved = URLCache(memoryCapacity: 20 << 20, diskCapacity: 300 << 20,
        directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("artwork", isDirectory: true))
    private var renewedAt = Date()
    /// A session with new connections, at most every 10 seconds: each new one has to connect to every server again.
    private func renewed() -> URLSession {
        if Date().timeIntervalSince(renewedAt) > 10 { let old = session; session = Self.makeSession(); renewedAt = Date(); Self.retire(old) }
        return session
    }
    /// Pictures the server says don't exist: not asked for again, and no reason to doubt the connection.
    private var gone: Set<URL> = []
    func isGone(_ url: URL) -> Bool { gone.contains(url) }
    private enum Got { case data(Data), none, failed }
    nonisolated private static func get(_ s: URLSession, _ url: URL) async -> Got {
        guard let (d, r) = try? await s.data(from: url) else { return .failed }
        let code = (r as? HTTPURLResponse)?.statusCode ?? 200
        return code < 400 ? .data(d) : code == 404 || code == 410 || code == 400 ? .none : .failed
    }
    /// Asks, and if there's no answer within 2 seconds asks again over a new connection; the first answer counts. A connection
    /// that has quietly died used to cost 12 seconds, twice.
    private func fetch(_ url: URL) async -> Got {
        let first = session
        return await withTaskGroup(of: Got.self) { g in
            g.addTask { await Self.get(first, url) }
            g.addTask {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { return .failed }
                return await Self.get(await self.renewed(), url)
            }
            for await r in g { if case .failed = r { continue }; g.cancelAll(); return r }
            return .failed
        }
    }
    /// The same picture in another size, if it's here: shown until the right one comes.
    private var sizes: [String: URL] = [:]
    private static func base(_ url: URL) -> String {
        let s = url.absoluteString
        if s.contains("ytimg.com/vi") { return url.deletingLastPathComponent().absoluteString }
        return s.range(of: "=w").map { String(s[..<$0.lowerBound]) } ?? s
    }
    func other(_ url: URL?) -> UIImage? { url.flatMap { sizes[Self.base($0)] }.flatMap { cache.object(forKey: $0 as NSURL) } }
    private func keep(_ img: UIImage, _ url: URL) {
        cache.setObject(img, forKey: url as NSURL, cost: Int(img.size.width * img.scale * img.size.height * img.scale) * 4)
        if sizes.count > 3000 { sizes = [:] }
        sizes[Self.base(url)] = url
    }
>>>>>>> main
    /// Closes a session once nothing can still be about to use it: starting a download in a closed one ends the app.
    nonisolated static func retire(_ old: URLSession) { DispatchQueue.global().asyncAfter(deadline: .now() + 30) { old.finishTasksAndInvalidate() } }
    init() {
        cache.countLimit = 400
        cache.totalCostLimit = 110 << 20
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let old = ImageStore.shared.session
<<<<<<< HEAD
                ImageStore.shared.session = ImageStore.makeSession()
=======
                ImageStore.shared.session = ImageStore.makeSession(); ImageStore.shared.renewedAt = Date()
>>>>>>> main
                ImageStore.retire(old)
            }
        }
    }
    func cached(_ url: URL?) -> UIImage? { url.flatMap { cache.object(forKey: $0 as NSURL) } }
    func load(_ url: URL) async -> UIImage? {
        if let i = cached(url) { return i }
        if let t = inflight[url] { return await t.value }
        if let f = OwnSongs.cover(url) {
            guard let i = UIImage(contentsOfFile: f.path) else { return nil }
            cache.setObject(i, forKey: url as NSURL); return i
        }
        let t = Task { @MainActor () -> UIImage? in
            if !gone.contains(url) {
                switch await fetch(url) {
                case let .data(d):
                    if let img = await Task.detached(priority: .userInitiated, operation: { UIImage(data: d)?.preparingForDisplay() }).value { keep(img, url); return img }
                case .none: gone.insert(url)
                case .failed: return nil
                }
<<<<<<< HEAD
                if url.lastPathComponent == "hq720.jpg" { return await load(url.deletingLastPathComponent().appendingPathComponent("mqdefault.jpg")) }   // older videos have no sharp one
                if attempt == 0 { let old = session; session = ImageStore.makeSession(); ImageStore.retire(old) }
=======
>>>>>>> main
            }
            if url.lastPathComponent == "hq720.jpg" { return await load(url.deletingLastPathComponent().appendingPathComponent("mqdefault.jpg")) }   // older videos have no sharp one
            return nil
        }
        inflight[url] = t
        let img = await t.value
        inflight[url] = nil
        return img
    }
}

/// Same use as AsyncImage(url:content:placeholder:).
struct RemoteImage<Content: View, Placeholder: View>: View {
    let url: URL?
    @ViewBuilder let content: (Image) -> Content
    @ViewBuilder let placeholder: () -> Placeholder
    @LabState private var img: UIImage?
    @LabState private var attempt = 0
    init(url: URL?, @ViewBuilder content: @escaping (Image) -> Content, @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.url = url; self.content = content; self.placeholder = placeholder
    }
    var body: some View {
        let shown = ImageStore.shared.cached(url) ?? img ?? ImageStore.shared.other(url)
        ZStack {
            if let shown { content(Image(uiImage: shown)).transition(.opacity) } else { placeholder().transition(.opacity) }
        }
        .task(id: "\(url?.absoluteString ?? "")#\(attempt)") {
            guard let url else { img = nil; return }
            if let c = ImageStore.shared.cached(url) { img = c; return }
            img = nil
            // Still on screen and no answer: keep trying, instead of leaving it empty until the app is opened again.
            for wait in [0.0, 2, 5, 10, 20, 40] {
                if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
                if Task.isCancelled { return }
                if let i = await ImageStore.shared.load(url) { withAnimation(.easeOut(duration: 0.22)) { img = i }; return }
                if ImageStore.shared.isGone(url) { return }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if img == nil && url != nil { attempt += 1 }
        }
    }
}
