import AVFoundation

/// Songs start at once, before they've downloaded.
/// YouTube's audio files are in fragments, and iOS reads through all of one before playing it, so a song only
/// started once all of it was in (1-2 s for a normal song, much longer for a medley). Its first bytes hold an index of every fragment, though: from that we write a small
/// HLS playlist pointing at the same file, and iOS starts after the first fragment. The normal download carries on
/// behind it for next time. If anything about this doesn't work, Player goes back to the normal way.
final class LongSong: NSObject, AVAssetResourceLoaderDelegate {
    /// Every song bigger than this starts this way. It used to be only songs over 6 minutes, on the idea that shorter ones
    /// download so fast it makes no difference - but iOS still waited for the whole file, 1-2 s on every new song.
    static let from = 300_000          // bytes, about 20 seconds of audio
    private let text: Data
    private init(_ t: String) { text = Data(t.utf8) }

    static func make(_ head: Data, _ url: URL, length: Int) -> (item: AVPlayerItem, loader: LongSong)? {
        guard let t = playlist(head, url, length: length) else { return nil }
        let l = LongSong(t), a = AVURLAsset(url: URL(string: "shirlong://song/audio.m3u8")!)
        a.resourceLoader.setDelegate(l, queue: .main)
        return (AVPlayerItem(asset: a), l)
    }

    /// The song's exact length from the index at the start of the file (the sum of its fragments). iOS's own idea of
    /// the length of these files is often a few seconds too long, so it never reached the end and stood still there.
    static func length(_ head: Data) -> Double? {
        let b = [UInt8](head)
        func n(_ o: Int, _ size: Int) -> Int? { o >= 0 && o + size <= b.count ? b[o..<o + size].reduce(0) { $0 << 8 | Int($1) } : nil }
        var o = 0
        while let size = n(o, 4), o + 8 <= b.count, size >= 8 {
            let type = String(decoding: b[o + 4..<o + 8], as: UTF8.self)
            if type == "sidx" {
                guard let version = n(o + 8, 1), let scale = n(o + 16, 4), scale > 0 else { return nil }
                var q = o + 20 + (version == 0 ? 8 : 16)
                guard let count = n(q + 2, 2), count > 0 else { return nil }
                q += 4
                var total = 0
                for _ in 0..<count { guard let dur = n(q + 4, 4) else { return nil }; total += dur; q += 12 }
                return Double(total) / Double(scale)
            }
            if type == "moof" || type == "mdat" { return nil }
            o += size
        }
        return nil
    }
    static func length(file url: URL) -> Double? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        return (try? h.read(upToCount: 65_536)).flatMap { length($0) }
    }

    /// Reads the index ("sidx") at the start of the file. Nil if it isn't exactly what's expected.
    static func playlist(_ head: Data, _ url: URL, length: Int) -> String? {
        let b = [UInt8](head)
        func n(_ o: Int, _ size: Int) -> Int? { o >= 0 && o + size <= b.count ? b[o..<o + size].reduce(0) { $0 << 8 | Int($1) } : nil }
        var o = 0, initEnd = 0
        while let size = n(o, 4), o + 8 <= b.count, size >= 8 {
            let type = String(decoding: b[o + 4..<o + 8], as: UTF8.self)
            if type == "moov" { initEnd = o + size }
            if type == "sidx" {
                guard initEnd > 0, let version = n(o + 8, 1), let scale = n(o + 16, 4), scale > 0 else { return nil }
                var q = o + 20
                guard let first = version == 0 ? n(q + 4, 4) : n(q + 8, 8) else { return nil }
                q += version == 0 ? 8 : 16
                guard let count = n(q + 2, 2), count > 0 else { return nil }
                q += 4
                var at = o + size + first, rows = "", longest = 0.0
                for _ in 0..<count {
                    guard let ref = n(q, 4), let dur = n(q + 4, 4), ref & 0x8000_0000 == 0, ref > 0 else { return nil }
                    let sec = Double(dur) / Double(scale)
                    longest = max(longest, sec)
                    rows += String(format: "#EXTINF:%.5f,\n", sec) + "#EXT-X-BYTERANGE:\(ref)@\(at)\n\(url.absoluteString)\n"
                    at += ref; q += 12
                }
                guard at <= length, length - at < 65_536 else { return nil }   // the index covers the file (a small index box may follow)
                return "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:\(Int(longest.rounded(.up)))\n#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n"
                    + "#EXT-X-INDEPENDENT-SEGMENTS\n#EXT-X-MAP:URI=\"\(url.absoluteString)\",BYTERANGE=\"\(initEnd)@0\"\n" + rows + "#EXT-X-ENDLIST\n"
            }
            if type == "moof" || type == "mdat" { return nil }
            o += size
        }
        return nil
    }

    func resourceLoader(_ r: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource req: AVAssetResourceLoadingRequest) -> Bool {
        if let i = req.contentInformationRequest { i.contentType = "public.m3u-playlist"; i.contentLength = Int64(text.count); i.isByteRangeAccessSupported = false }
        if let d = req.dataRequest {
            let a = min(text.count, Int(d.requestedOffset)), z = d.requestsAllDataToEndOfResource ? text.count : min(text.count, a + d.requestedLength)
            d.respond(with: text.subdata(in: a..<z))
        }
        req.finishLoading()
        return true
    }
}
