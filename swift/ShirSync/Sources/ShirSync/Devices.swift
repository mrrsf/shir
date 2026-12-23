import Foundation
import ImageCaptureCore
import SwiftUI

struct Fail: LocalizedError { var m: String; init(_ m: String) { self.m = m }; var errorDescription: String? { m } }
struct DeviceSong: Identifiable, Hashable { var path: [String]; var size: Int; var handle: UInt32 = 0
    var id: String { path.joined(separator: "/") }
    var title: String { String((path.last ?? "").dropLast(4)) }
    var folder: String { path.dropLast().joined(separator: " · ") }
}

/// Anything on the device, for the file browser.
struct FileItem: Identifiable, Hashable {
    enum Ref: Hashable { case url(URL), handle(UInt32) }
    var ref: Ref, name: String, isFolder: Bool, size: Int, date: Date?
    var id: Ref { ref }
    var ext: String { (name as NSString).pathExtension.lowercased() }
}

/// Something plugged in that songs can go on. Songs live in a "Shir" folder; anything else only changes when someone deletes it in the file browser.
@MainActor protocol SyncTarget: AnyObject {
    func space() async -> (free: Int64, total: Int64)?
    func songs() async throws -> [DeviceSong]
    func write(_ data: Data, _ path: [String]) async throws
    func delete(_ s: DeviceSong) async throws
    /// True: playlists go as files that name the songs, and a song is stored once. False: as folders, for players that can't read those.
    var playlistFiles: Bool { get }
    /// What's in a folder (nil: the top). `soFar` gets what's been found so far, for folders with thousands of photos.
    func list(_ folder: FileItem?, soFar: @escaping ([FileItem]) -> Void) async throws -> [FileItem]
    /// A copy of a file on this iPhone, to open or share.
    func fetch(_ f: FileItem) async throws -> URL
    func erase(_ f: FileItem) async throws
}
/// Where copies for opening and sharing go; emptied when the browser is opened.
enum Copies {
    static let dir = FileManager.default.temporaryDirectory.appendingPathComponent("opened", isDirectory: true)
    static func clear() { try? FileManager.default.removeItem(at: dir) }
    static func place(_ name: String) throws -> URL {
        let d = dir.appendingPathComponent(UUID().uuidString, isDirectory: true); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); return d.appendingPathComponent(safeName(name, max: 120))
    }
}
extension SyncTarget { var playlistFiles: Bool { false } }

// MARK: MP3 player or memory card (shows up as a drive in Files)

@MainActor final class DriveTarget: SyncTarget {
    let root: URL, shir: URL, name: String
    private let scoped: Bool
    init(_ u: URL) {
        scoped = u.startAccessingSecurityScopedResource(); root = u
        shir = u.lastPathComponent == "Shir" ? u : u.appendingPathComponent("Shir", isDirectory: true)
        let v = try? u.resourceValues(forKeys: [.volumeLocalizedNameKey, .volumeNameKey])
        name = v?.volumeLocalizedName ?? v?.volumeName ?? u.lastPathComponent
    }
    deinit { if scoped { root.stopAccessingSecurityScopedResource() } }
    /// Folders on the iPhone itself or in iCloud: not what anyone means by "the player".
    var onThisPhone: Bool {
        let k: Set<URLResourceKey> = [.volumeTotalCapacityKey]
        let a = try? root.resourceValues(forKeys: k).volumeTotalCapacity, b = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: k).volumeTotalCapacity
        return a != nil && a == b
    }
    nonisolated static func off<T: Sendable>(_ f: @escaping @Sendable () throws -> T) async throws -> T { try await Task.detached(priority: .userInitiated, operation: f).value }
    func present() async -> Bool { let r = root; return (try? await Self.off { (try? r.checkResourceIsReachable()) == true }) ?? false }
    func space() async -> (free: Int64, total: Int64)? {
        let r = root
        return try? await Self.off {
            var u = r; u.removeAllCachedResourceValues()
            let v = try u.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey])
            return (Int64(v.volumeAvailableCapacity ?? 0), Int64(v.volumeTotalCapacity ?? 0))
        }
    }
    func songs() async throws -> [DeviceSong] {
        let base = shir
        return try await Self.off {
            guard let e = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.fileSizeKey]) else { return [] }
            let n = base.standardizedFileURL.pathComponents.count
            var out: [DeviceSong] = []
            while let u = e.nextObject() as? URL {
                guard u.pathExtension.lowercased() == "mp3" else { continue }
                if u.lastPathComponent.hasPrefix("._") { try? FileManager.default.removeItem(at: u); continue }   // junk some players list as songs
                out.append(DeviceSong(path: Array(u.standardizedFileURL.pathComponents.dropFirst(n)), size: (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0))
            }
            return out
        }
    }
    func write(_ data: Data, _ path: [String]) async throws {
        let base = shir
        try await Self.off {
            let to = path.reduce(base) { $0.appendingPathComponent($1) }, dir = to.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            // Written under another name first, so pulling the cable never leaves half a song that looks whole.
            let tmp = dir.appendingPathComponent("shir-copying.tmp")
            try? FileManager.default.removeItem(at: tmp)
            FileManager.default.createFile(atPath: tmp.path, contents: nil)
            let h = try FileHandle(forWritingTo: tmp)
            do { try h.write(contentsOf: data); try h.synchronize(); try h.close() } catch { try? h.close(); try? FileManager.default.removeItem(at: tmp); throw error }
            try? FileManager.default.removeItem(at: to)
            try FileManager.default.moveItem(at: tmp, to: to)
        }
    }
    func delete(_ s: DeviceSong) async throws {
        let base = shir
        try await Self.off {
            let u = s.path.reduce(base) { $0.appendingPathComponent($1) }
            try FileManager.default.removeItem(at: u)
            var d = u.deletingLastPathComponent()      // empty album and artist folders go too
            while d.standardizedFileURL.pathComponents.count > base.standardizedFileURL.pathComponents.count,
                  let c = try? FileManager.default.contentsOfDirectory(atPath: d.path), c.isEmpty { try? FileManager.default.removeItem(at: d); d.deleteLastPathComponent() }
        }
    }
}

extension DriveTarget {
    func list(_ folder: FileItem?, soFar: @escaping ([FileItem]) -> Void) async throws -> [FileItem] {
        var at = root; if case let .url(u)? = folder?.ref { at = u }
        let dir = at
        return try await Self.off {
            try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey], options: [.skipsHiddenFiles]).map { u in
                let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
                return FileItem(ref: .url(u), name: u.lastPathComponent, isFolder: v?.isDirectory ?? false, size: v?.fileSize ?? 0, date: v?.contentModificationDate)
            }
        }
    }
    func fetch(_ f: FileItem) async throws -> URL {
        guard case let .url(u) = f.ref else { throw Fail("This file isn't on the player any more.") }
        return try await Self.off { let to = try Copies.place(f.name); try FileManager.default.copyItem(at: u, to: to); return to }
    }
    func erase(_ f: FileItem) async throws {
        guard case let .url(u) = f.ref else { return }
        try await Self.off { try FileManager.default.removeItem(at: u) }
    }
}

// MARK: Android phone (nothing installed on it): the cable's photo/file transfer protocol

@MainActor final class PhoneTarget: SyncTarget {
    let cam: ICCameraDevice
    private(set) var storages: [PTP.Storage] = []
    @Published var storage: UInt32 = 0
    private var tid: UInt32 = 100
    private var folders: [String: UInt32] = [:]
    var playlistFiles: Bool { true }
    private(set) var home = "Music"
    init(_ c: ICCameraDevice) { cam = c }

    private func send(_ op: PTP.Op, _ p: [UInt32] = [], out: Data? = nil, expect: Int = 0) async throws -> PTP.Reply {
        tid += 1
        let cmd = PTP.command(op, tid, p), c = cam, limit = 20 + Double(max(out?.count ?? 0, expect)) / 100_000
        let once = Once()
        let blobs: [Data] = try await withCheckedThrowingContinuation { k in
            c.requestSendPTPCommand(cmd, outData: out) { a, b, e in
                guard once.first() else { return }
                if let e { k.resume(throwing: e) } else { k.resume(returning: [a, b]) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + limit) { if once.first() { k.resume(throwing: Fail("The phone stopped answering. Unlock it, then unplug and plug in again.")) } }
        }
        guard let r = PTP.reply(blobs) else { throw Fail("The phone's answer couldn't be read.") }
        guard r.code == PTP.ok else { log("ptp \(op) -> \(String(r.code, radix: 16))"); throw Refused(code: r.code) }
        return r
    }
    struct Refused: LocalizedError { var code: UInt16
        var errorDescription: String? {
            switch code {
            case 0x200C: "The phone is full."
            case 0x200E, 0x200F, 0x2005: "The phone doesn't allow files to be put on it this way (\(String(code, radix: 16)))."
            default: "The phone refused (\(String(code, radix: 16)))."
            }
        }
    }
    private func log(_ s: String) { Backend.shared.addLog(s) }

    func open() async throws {
        let ids = PTP.list(try await send(.storageIDs).data).filter { $0 & 0xFFFF != 0 }
        guard !ids.isEmpty else { throw Fail("Unlock the Android phone, pull down its notifications, tap the USB one and choose File transfer or Photo transfer.") }
        storages = []
        for i in ids { if let r = try? await send(.storageInfo, [i]) { storages.append(PTP.storage(r.data, i)) } }
        storages.removeAll { $0.readOnly }
        guard let f = storages.first else { throw Fail("The phone doesn't allow files to be put on it.") }
        if !storages.contains(where: { $0.id == storage }) { storage = f.id }
    }
    func use(_ id: UInt32) { storage = id; folders = [:] }
    private func children(_ parent: UInt32) async throws -> [PTP.Object] {
        var out: [PTP.Object] = []
        for h in PTP.list(try await send(.handles, [storage, 0, parent]).data) { if let r = try? await send(.objectInfo, [h]) { out.append(PTP.object(r.data, h)) } }
        return out
    }
    private func make(_ name: String, in p: UInt32) async throws -> UInt32 {
        let r = try await send(.sendInfo, [storage, p], out: PTP.info(storage: storage, parent: p, name: name, format: PTP.folder, size: 0))
        guard r.params.count >= 3 else { throw Fail("Couldn't make a folder on the phone.") }
        return r.params[2]
    }
    /// Music/Shir; in photo-transfer mode Android only opens Pictures and DCIM, so it goes there. The music player finds it either way.
    private func shirFolder(create: Bool) async throws -> UInt32? {
        if let h = folders[""] { return h }
        let top = try await children(PTP.root).filter(\.isFolder)
        func named(_ n: String) -> UInt32? { top.first { $0.name.lowercased() == n.lowercased() }?.handle }
        var homes = ["Music", "Pictures", "DCIM"].compactMap { n in named(n).map { (n, $0) } }
        for (n, h) in homes { if let s = try await children(h).first(where: { $0.isFolder && $0.name == "Shir" }) { folders[""] = s.handle; home = n; return s.handle } }
        guard create else { return nil }
        if named("Music") == nil, let m = try? await make("Music", in: PTP.root) { homes.insert(("Music", m), at: 0) }
        var last: Error = Fail("Couldn't find a place for music on the phone.")
        for (n, h) in homes { do { let s = try await make("Shir", in: h); folders[""] = s; home = n; return s } catch { last = error } }
        throw last
    }
    func space() async -> (free: Int64, total: Int64)? {
        guard let r = try? await send(.storageInfo, [storage]) else { return nil }
        let s = PTP.storage(r.data, storage); return (s.free, s.total)
    }
    func songs() async throws -> [DeviceSong] {
        guard let s = try await shirFolder(create: false) else { return [] }
        var out: [DeviceSong] = [], todo: [(UInt32, [String])] = [(s, [])]
        while let (h, p) = todo.popLast() {
            for o in try await children(h) {
                if o.isFolder { folders[(p + [o.name]).joined(separator: "/")] = o.handle; todo.append((o.handle, p + [o.name])) }
                else if o.name.lowercased().hasSuffix(".mp3") { out.append(DeviceSong(path: p + [o.name], size: o.size, handle: o.handle)) }
            }
        }
        return out
    }
    func write(_ data: Data, _ path: [String]) async throws {
        guard var at = try await shirFolder(create: true) else { return }
        var key = ""
        for f in path.dropLast() {
            key += (key.isEmpty ? "" : "/") + f
            if let h = folders[key] { at = h; continue }
            if let h = try await children(at).first(where: { $0.isFolder && $0.name == f })?.handle { at = h } else { at = try await make(f, in: at) }
            folders[key] = at
        }
        let song = path.last!.hasSuffix(".mp3")
        if !song, let old = try await children(at).first(where: { $0.name == path.last! }) { _ = try? await send(.delete, [old.handle, 0]) }      // a newer copy of a playlist
        let r = try await send(.sendInfo, [storage, at], out: PTP.info(storage: storage, parent: at, name: path.last!, format: song ? PTP.mp3 : 0xBA11, size: data.count))
        do { _ = try await send(.send, [], out: data) } catch {
            if r.params.count >= 3 { _ = try? await send(.delete, [r.params[2], 0]) }     // no half songs left behind
            throw error
        }
    }
    func delete(_ s: DeviceSong) async throws { _ = try await send(.delete, [s.handle, 0]) }

    func list(_ folder: FileItem?, soFar: @escaping ([FileItem]) -> Void) async throws -> [FileItem] {
        var at = PTP.root; if case let .handle(h)? = folder?.ref { at = h }
        let when = DateFormatter(); when.locale = Locale(identifier: "en_US_POSIX"); when.dateFormat = "yyyyMMdd'T'HHmmss"
        var out: [FileItem] = []
        for h in PTP.list(try await send(.handles, [storage, 0, at]).data) {
            try Task.checkCancellation()
            guard let r = try? await send(.objectInfo, [h]) else { continue }
            let o = PTP.object(r.data, h)
            if !o.name.hasPrefix(".") { out.append(FileItem(ref: .handle(h), name: o.name, isFolder: o.isFolder, size: o.size, date: when.date(from: String(o.modified.prefix(15))))) }
            if out.count % 60 == 0 { soFar(out) }
        }
        return out
    }
    func fetch(_ f: FileItem) async throws -> URL {
        guard case let .handle(h) = f.ref else { throw Fail("This file isn't on the phone any more.") }
        guard f.size < 400 << 20 else { throw Fail("This file is too big to copy over the cable this way (over 400 MB).") }
        let r = try await send(.get, [h], expect: f.size)
        guard r.data.count >= f.size else { throw Fail("Only part of the file arrived. Try again.") }
        let to = try Copies.place(f.name); try r.data.write(to: to); return to
    }
    func erase(_ f: FileItem) async throws { guard case let .handle(h) = f.ref else { return }; _ = try await send(.delete, [h, 0]); folders = [:] }
}
final class Once: @unchecked Sendable { private let l = NSLock(); private var used = false
    func first() -> Bool { l.lock(); defer { l.unlock() }; if used { return false }; used = true; return true } }

// MARK: What's plugged in

@MainActor final class Devices: NSObject, ObservableObject {
    static let shared = Devices()
    enum Kind: String { case player, phone }
    enum State: Equatable { case none, connecting, ready, trouble(String) }
    @Published var kind: Kind { didSet { UserDefaults.standard.set(kind.rawValue, forKey: "kind") } }
    @Published private(set) var state: State = .none
    @Published private(set) var name = ""
    @Published private(set) var target: SyncTarget?
    @Published private(set) var free: Int64 = 0
    @Published private(set) var total: Int64 = 0
    @Published private(set) var songs: [DeviceSong] = []
    @Published private(set) var loading = false
    @Published var warnOnPhone = false
    private var browser: ICDeviceBrowser?
    private var session: ICCameraDevice?
    var busy = false
    var ready: Bool { state == .ready }
    var phoneStorages: [PTP.Storage] { (target as? PhoneTarget)?.storages ?? [] }

    override init() {
        kind = Kind(rawValue: UserDefaults.standard.string(forKey: "kind") ?? "") ?? .player
        super.init()
        if kind == .phone { startPhone() }
        Task { while true { await self.watch(); try? await Task.sleep(nanoseconds: 2_000_000_000) } }
    }
    func choose(_ k: Kind) {
        guard k != kind, !busy else { return }
        kind = k; clear()
        if k == .phone { startPhone() } else { stopPhone() }
    }
    private func clear() { target = nil; state = .none; name = ""; songs = []; free = 0; total = 0 }

    /// The player last used comes back by itself when it's plugged in again; one that's pulled out goes away.
    private func watch() async {
        guard kind == .player, !busy else { return }
        if let d = target as? DriveTarget { if await !d.present(), !busy { clear() }; return }
        guard let b = UserDefaults.standard.data(forKey: "drive") else { return }
        var stale = false
        guard let u = try? URL(resolvingBookmarkData: b, bookmarkDataIsStale: &stale) else { return }
        let d = DriveTarget(u)
        if await d.present(), target == nil, kind == .player { await attach(d) }
    }
    func pick(_ u: URL, anyway: Bool = false) {
        let d = DriveTarget(u)
        if d.onThisPhone && !anyway { warnOnPhone = true; return }
        if let b = try? u.bookmarkData() { UserDefaults.standard.set(b, forKey: "drive") }
        Task { await attach(d) }
    }
    private func attach(_ d: DriveTarget) async { target = d; name = d.name; state = .ready; await refresh() }

    func refresh() async {
        guard let t = target else { return }
        loading = true; defer { loading = false }
        if let s = await t.space() { free = s.free; total = s.total }
        do { songs = try await t.songs().sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending } } catch { Backend.shared.addLog("list: \(error.localizedDescription)") }
    }
    /// Deletes files or folders picked in the browser. Returns what went wrong, if anything did.
    func erase(_ list: [FileItem]) async -> String? {
        guard let t = target, !busy else { return "Wait until the songs have been sent." }
        busy = true; defer { busy = false }
        var problem: String?
        for f in list { do { try await t.erase(f) } catch { problem = "\u{2068}\(f.name)\u{2069}: \(error.localizedDescription)" } }
        await refresh(); return problem
    }
    func updateSpace() async { if let s = await target?.space() { free = s.free; total = s.total } }
    func remove(_ list: [DeviceSong]) async -> String? {
        guard let t = target, !busy else { return nil }
        busy = true; defer { busy = false }
        var problem: String?
        for s in list { do { try await t.delete(s) } catch { problem = error.localizedDescription } }
        await refresh(); return problem
    }
    func useStorage(_ id: UInt32) { guard let p = target as? PhoneTarget, !busy else { return }; p.use(id); objectWillChange.send(); Task { await refresh() } }
    #if DEBUG
    func demo(_ t: SyncTarget, _ n: String) async { kind = .player; target = t; name = n; state = .ready; await refresh() }
    #endif

    // Android
    func startPhone() {
        guard browser == nil else { return }
        let b = ICDeviceBrowser(); b.delegate = self; browser = b
        // Not on every device (the simulator has no cable support): asking anyway would crash.
        guard b.responds(to: NSSelectorFromString("requestControlAuthorizationWithCompletion:")), b.responds(to: NSSelectorFromString("requestContentsAuthorizationWithCompletion:")) else {
            state = .trouble("This device can't talk to an Android phone over a cable. Use a memory card instead."); return
        }
        b.requestControlAuthorization { s in
            Task { @MainActor in
                guard self.browser === b else { return }
                if s == ICAuthorizationStatus.denied || s == .restricted { self.state = .trouble("Allow it in the iPhone's Settings, Apps, Shir Sync, Camera. iOS uses that permission for cables.") }
                else { b.requestContentsAuthorization { _ in Task { @MainActor in if self.browser === b { b.start() } } } }
            }
        }
    }
    func stopPhone() { session?.requestCloseSession(); session = nil; browser?.stop(); browser?.delegate = nil; browser = nil }
    func retryPhone() { guard !busy else { return };  stopPhone(); clear(); startPhone() }
    fileprivate func found(_ c: ICCameraDevice) {
        guard kind == .phone, session == nil else { return }
        Backend.shared.addLog("cable: \(c.name ?? "device"), can \(c.capabilities.joined(separator: ","))")
        session = c; c.delegate = self; state = .connecting; name = c.name ?? "Android phone"; c.requestOpenSession()
    }
    fileprivate func opened(_ e: Error?) async {
        guard let c = session else { return }
        if let e { state = .trouble("Couldn't talk to the phone: \(e.localizedDescription)"); return }
        let t = PhoneTarget(c)
        do { try await t.open(); target = t; state = .ready; await refresh() }
        catch { Backend.shared.addLog("cable open: \(error)"); state = .trouble(error.localizedDescription) }
    }
    fileprivate func gone(_ d: ICDevice) { if d === session { session = nil; clear() } }
}

extension Devices: ICDeviceBrowserDelegate, ICCameraDeviceDelegate {
    nonisolated private func main(_ f: @escaping @MainActor () -> Void) { DispatchQueue.main.async { MainActor.assumeIsolated(f) } }
    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) { if let c = device as? ICCameraDevice { main { self.found(c) } } }
    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) { main { self.gone(device) } }
    nonisolated func device(_ device: ICDevice, didOpenSessionWithError error: Error?) { main { Task { await self.opened(error) } } }
    nonisolated func device(_ device: ICDevice, didCloseSessionWithError error: Error?) { main { self.gone(device) } }
    nonisolated func didRemove(_ device: ICDevice) { main { self.gone(device) } }
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    nonisolated func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    nonisolated func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {}
    nonisolated func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) { main { if self.target == nil { Task { await self.opened(nil) } } } }
    nonisolated func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
}
