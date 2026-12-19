import Foundation
import AVFoundation
import UIKit

/// One song's audio download. Bytes go to `<dest>.part`; on completion the file moves to `dest`.
/// While it's running, StreamLoader serves the bytes to AVPlayer so playback starts almost at once.
@MainActor
final class DownloadJob {
    let id = UUID().uuidString
    let videoId: String
    let dest: URL
    let part: URL
    private(set) var length = 0          // total size (from the stream's format), 0 until known
    private(set) var written = 0
    private(set) var durationMs: Double = 0
    private(set) var done = false
    private(set) var error: String?
    /// Downloaded by the app itself, so it carries on when the hidden page restarts.
    var native = false
    /// The direct link and the file's first bytes, for LongSong.
    var link: URL?, head: Data?
    /// The song is already playing from the link: fetch the rest in small steps, so it doesn't compete with the sound.
    var gentle = false
    private let writer: FileHandle?
    private var waiters: [CheckedContinuation<URL, Error>] = []
    private var startWaiters: [CheckedContinuation<Void, Error>] = []
    var onUpdate: [() -> Void] = []
    /// Plain link to the first ~1 MB of the song, for an instant start (see Player).
    private(set) var preview: (url: URL, length: Int, durationMs: Double)?
    private var previewWaiters: [CheckedContinuation<Void, Never>] = []
    func setPreview(_ url: URL, length: Int, durationMs: Double) {
        preview = (url, length, durationMs); previewWaiters.forEach { $0.resume() }; previewWaiters = []
    }
    /// Waits up to `timeout` seconds for the preview link (nil if it didn't come or real audio already flows).
    func waitPreview(timeout: Double) async -> (url: URL, length: Int, durationMs: Double)? {
        if preview == nil && !done && error == nil {
            let t = Task { @MainActor [weak self] in try? await Task.sleep(nanoseconds: UInt64(timeout * 1e9)); self?.previewWaiters.forEach { $0.resume() }; self?.previewWaiters = [] }
            await withCheckedContinuation { previewWaiters.append($0) }
            t.cancel()
        }
        return done ? nil : preview
    }

    init(videoId: String, dest: URL) {
        self.videoId = videoId; self.dest = dest
        part = dest.appendingPathExtension("part")
        try? FileManager.default.removeItem(at: part)
        FileManager.default.createFile(atPath: part.path, contents: nil)
        writer = try? FileHandle(forWritingTo: part)
        // Started from the car with the phone locked, iOS can freeze Shir before the first sound comes out
        // (nothing is playing yet), and the download stops until the phone is opened. This asks iOS to keep
        // running until the song is downloaded (iOS allows about 30 s; by then the song is playing).
        bg = UIApplication.shared.beginBackgroundTask(withName: "Shir song") { [weak self] in
            MainActor.assumeIsolated { self?.endBackground() }
        }
    }
    private var bg: UIBackgroundTaskIdentifier = .invalid
    private func endBackground() { if bg != .invalid { UIApplication.shared.endBackgroundTask(bg); bg = .invalid } }

    func started(length: Int, durationMs: Double = 0) { self.length = length; self.durationMs = durationMs; startWaiters.forEach { $0.resume() }; startWaiters = []; notify() }
    func append(_ d: Data) { guard !done, error == nil else { return }; writer?.write(d); written += d.count; if length == 0 { length = 0 }; notify() }
    func complete() {
        guard !done, error == nil else { return }   // a newer job may already be using the same file
        try? writer?.close()
        if length == 0 || length < written { length = written }
        try? FileManager.default.removeItem(at: dest)
        try? FileManager.default.moveItem(at: part, to: dest)
        done = true; endBackground()
        waiters.forEach { $0.resume(returning: dest) }; waiters = []
        startWaiters.forEach { $0.resume() }; startWaiters = []
        notify()
    }
    func fail(_ msg: String) {
        guard !done, error == nil else { return }
        try? writer?.close(); error = msg; endBackground()
        let e = NSError(domain: "Shir", code: 2, userInfo: [NSLocalizedDescriptionKey: msg])
        waiters.forEach { $0.resume(throwing: e) }; waiters = []
        startWaiters.forEach { $0.resume(throwing: e) }; startWaiters = []
        notify()
    }
    private func notify() { onUpdate.forEach { $0() } }

    func finished() async throws -> URL {
        if done { return dest }
        if let error { throw NSError(domain: "Shir", code: 2, userInfo: [NSLocalizedDescriptionKey: error]) }
        return try await withCheckedThrowingContinuation { waiters.append($0) }
    }
    /// Waits until the total length is known (the stream started).
    func waitStarted() async throws {
        if length > 0 || done { return }
        if let error { throw NSError(domain: "Shir", code: 2, userInfo: [NSLocalizedDescriptionKey: error]) }
        try await withCheckedThrowingContinuation { startWaiters.append($0) }
    }
}

/// Serves a DownloadJob to AVPlayer through a custom URL scheme, answering byte-range requests as data arrives.
final class StreamLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private let job: DownloadJob
    private let reader: FileHandle?
    private var pending: [AVAssetResourceLoadingRequest] = []
    private let lock = NSLock()
    private var logged = 0

    @MainActor init(job: DownloadJob) {
        self.job = job
        reader = try? FileHandle(forReadingFrom: job.part)   // stays valid after the file is renamed
        super.init()
        job.onUpdate.append { [weak self] in self?.serve() }
    }

    @MainActor func asset() -> AVURLAsset {
        let a = AVURLAsset(url: URL(string: "shirstream://\(job.id)/audio.m4a")!)
        a.resourceLoader.setDelegate(self, queue: .main)
        return a
    }

    func resourceLoader(_ r: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource req: AVAssetResourceLoadingRequest) -> Bool {
        lock.lock(); pending.append(req); let n = logged; logged += 1; lock.unlock()
        if n < 6, let dr = req.dataRequest {
            let off = dr.requestedOffset, len = dr.requestsAllDataToEndOfResource ? "end" : String(dr.requestedLength)
            MainActor.assumeIsolated { Backend.shared.addLog("timing: AV asks \(off)+\(len) have \(job.written)/\(job.length)") }
        }
        MainActor.assumeIsolated { serve() }
        return true
    }

    func resourceLoader(_ r: AVAssetResourceLoader, didCancel req: AVAssetResourceLoadingRequest) {
        lock.lock(); pending.removeAll { $0 === req }; lock.unlock()
    }

    @MainActor private func serve() {
        lock.lock(); let reqs = pending; lock.unlock()
        var finished: [AVAssetResourceLoadingRequest] = []
        for req in reqs {
            if let e = job.error { req.finishLoading(with: NSError(domain: "Shir", code: 2, userInfo: [NSLocalizedDescriptionKey: e])); finished.append(req); continue }
            if let info = req.contentInformationRequest {
                guard job.length > 0 else { continue }
                info.contentType = AVFileType.mp4.rawValue
                info.contentLength = Int64(job.length)
                info.isByteRangeAccessSupported = true
            }
            guard let dr = req.dataRequest else { req.finishLoading(); finished.append(req); continue }
            let start = Int(dr.currentOffset)
            let end = dr.requestsAllDataToEndOfResource ? job.length : Int(dr.requestedOffset) + dr.requestedLength
            let available = job.written
            if start < available, start < end {
                let n = min(available, end) - start
                if let reader { try? reader.seek(toOffset: UInt64(start)); if let d = try? reader.read(upToCount: n), !d.isEmpty { dr.respond(with: d) } }
            }
            let target = end > 0 ? end : job.length
            if Int(dr.currentOffset) >= target && target > 0 || (job.done && Int(dr.currentOffset) >= job.written) {
                req.finishLoading(); finished.append(req)
            }
        }
        if !finished.isEmpty { lock.lock(); pending.removeAll { r in finished.contains { $0 === r } }; lock.unlock() }
    }
}
