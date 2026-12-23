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

