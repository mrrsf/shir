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
        c.urlCache = URLCache(memoryCapacity: 20 << 20, diskCapacity: 200 << 20)
        return URLSession(configuration: c)
    }
    /// Closes a session once nothing can still be about to use it: starting a download in a closed one ends the app.
    nonisolated static func retire(_ old: URLSession) { DispatchQueue.global().asyncAfter(deadline: .now() + 30) { old.finishTasksAndInvalidate() } }
    init() {
        cache.countLimit = 400
        cache.totalCostLimit = 110 << 20
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let old = ImageStore.shared.session
                ImageStore.shared.session = ImageStore.makeSession()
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
            for attempt in 0 ..< 2 {
                if let (d, r) = try? await session.data(from: url), (r as? HTTPURLResponse)?.statusCode ?? 200 < 400,
                   let img = await Task.detached(priority: .userInitiated, operation: { UIImage(data: d)?.preparingForDisplay() }).value {
                    cache.setObject(img, forKey: url as NSURL, cost: Int(img.size.width * img.scale * img.size.height * img.scale) * 4); return img
                }
                if url.lastPathComponent == "hq720.jpg" { return await load(url.deletingLastPathComponent().appendingPathComponent("mqdefault.jpg")) }   // older videos have no sharp one
                if attempt == 0 { let old = session; session = ImageStore.makeSession(); ImageStore.retire(old) }
            }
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
        let shown = ImageStore.shared.cached(url) ?? img
        ZStack {
            if let shown { content(Image(uiImage: shown)).transition(.opacity) } else { placeholder().transition(.opacity) }
        }
        .task(id: "\(url?.absoluteString ?? "")#\(attempt)") {
            guard let url else { img = nil; return }
            if let c = ImageStore.shared.cached(url) { img = c; return }
            img = nil
            let i = await ImageStore.shared.load(url)
            withAnimation(.easeOut(duration: 0.22)) { img = i }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if img == nil && url != nil { attempt += 1 }
        }
    }
}
