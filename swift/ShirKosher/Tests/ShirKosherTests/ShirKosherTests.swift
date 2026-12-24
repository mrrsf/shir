import Foundation
import XCTest
@testable import ShirKosher

/// Every expectation here was produced by running the Kotlin code itself (Tools/gen_expected.sh builds an oracle
/// from the real KosherWhitelist/KosherRemoteRules/KosherSearch sources and runs it on the JVM).
final class ShirKosherTests: XCTestCase {
    static func load(_ name: String) -> [String: Any] {
        let url = Bundle.module.url(forResource: name, withExtension: "json")!
        return try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }
    static let cases = load("cases")
    static let expected = load("expected")

    func strings(_ k: String, _ src: [String: Any] = cases) -> [String] { src[k] as! [String] }
    func exp(_ k: String) -> [Any] { Self.expected[k] as! [Any] }

    func rules(_ any: Any) -> KosherRemoteRules.Rules {
        if let s = any as? String, s == "defaults" { return KosherRemoteRules.defaults }
        let o = any as! [String: Any]
        return .init(trusted: o["trusted"] as! [String], blocked: o["blocked"] as! [String],
                     extraArtists: o["extraArtists"] as! [String], extraFemale: o["extraFemale"] as! [String],
                     adminPasswordHash: o["adminPasswordHash"] as! String)
    }

    func dict(_ r: KosherRemoteRules.Rules?) -> NSDictionary? {
        guard let r else { return nil }
        return ["trusted": r.trusted, "blocked": r.blocked, "extraArtists": r.extraArtists,
                "extraFemale": r.extraFemale, "adminPasswordHash": r.adminPasswordHash]
    }

    func whitelist(_ r: KosherRemoteRules.Rules, female: Bool) -> KosherWhitelist {
        let s = InMemoryKosherSettings()
        s.kosherFemaleMusic = female
        s.kosherRemoteRulesCache = KosherRemoteRules.toCache(r)
        let w = KosherWhitelist(settings: s, http: { _ in throw URLError(.notConnectedToInternet) })
        w.autoRefresh = false
        w.checkIdentity = false      // the Kotlin only knew names
        return w
    }

    func testNormalize() {
        let input = strings("normalize"), want = exp("normalize") as! [String]
        XCTAssertEqual(input.count, want.count)
        for (i, s) in input.enumerated() { XCTAssertEqual(KosherWhitelist.normalize(s), want[i], "normalize(\(s))") }
    }

    func testJunk() {
        let input = strings("junk"), want = exp("junk") as! [Bool]
        for (i, s) in input.enumerated() { XCTAssertEqual(KosherWhitelist.isCatalogJunk(s), want[i], "junk(\(s))") }
        XCTAssertEqual(KosherSeed.artists.filter(KosherWhitelist.isCatalogJunk), exp("seedJunk") as! [String])
    }

    func testSeedSets() {
        let w = whitelist(KosherRemoteRules.defaults, female: false)
        let sets = w.loadedSets()
        XCTAssertEqual(sets.allowed.sorted(by: kotlinLess), exp("allowedSet") as! [String])
        XCTAssertEqual(sets.female.sorted(by: kotlinLess), exp("femaleSet") as! [String])
    }

    func testLooksLikeArtist() {
        let input = strings("looksLikeArtist"), want = exp("looksLikeArtist") as! [Bool]
        for (i, s) in input.enumerated() { XCTAssertEqual(KosherWhitelist.looksLikeArtist(s), want[i], s) }
    }

    func testNamesAllowed() {
        let input = Self.cases["namesAllowed"] as! [[String: Any]], want = exp("namesAllowed") as! [Bool]
        XCTAssertEqual(input.count, want.count)
        for (i, c) in input.enumerated() {
            let w = whitelist(rules(c["rules"]!), female: c["female"] as! Bool)
            XCTAssertEqual(w.artistsAllowed(c["names"] as! [String]), want[i], "case \(i): \(c)")
        }
    }

    func testFirestore() {
        let input = strings("firestore"), want = exp("firestore")
        for (i, t) in input.enumerated() {
            let got: Any
            do { got = dict(try KosherRemoteRules.parseFirestore(t)) ?? NSNull() } catch { got = "THROWS" }
            XCTAssertEqual(got as? NSObject, (want[i] as? NSObject) ?? NSNull(), "firestore case \(i): \(t)")
        }
    }

    func testCache() {
        let input = strings("cacheIn"), want = exp("cacheIn")
        for (i, t) in input.enumerated() {
            let got: NSObject = dict(KosherRemoteRules.parseCache(t)) ?? NSNull()
            XCTAssertEqual(got, want[i] as! NSObject, "cacheIn \(i): \(t)")
        }
        let outs = Self.cases["cacheOut"] as! [Any], wantOut = exp("cacheOut") as! [String]
        for (i, r) in outs.enumerated() {
            XCTAssertEqual(KosherRemoteRules.toCache(rules(r)), wantOut[i])
            XCTAssertEqual(KosherRemoteRules.parseCache(wantOut[i]), rules(r), "round trip \(i)")
        }
    }

    func testHash() {
        let input = strings("hash"), want = exp("hash") as! [String]
        for (i, p) in input.enumerated() { XCTAssertEqual(KosherRemoteRules.hashPassword(p), want[i]) }
    }

    func testSuggestions() {
        let input = Self.cases["suggestions"] as! [[String: Any]], want = exp("suggestions") as! [[String]]
        for (i, c) in input.enumerated() {
            let w = whitelist(KosherRemoteRules.defaults, female: c["female"] as! Bool)
            XCTAssertEqual(KosherSearch.artistSuggestions(c["query"] as! String, limit: c["limit"] as! Int, whitelist: w), want[i], "\(c)")
        }
    }

    func testCleanTitleAndSplitAuthor() {
        XCTAssertEqual(strings("cleanTitle").map(KosherSearch.cleanTitle), exp("cleanTitle") as! [String])
        XCTAssertEqual(strings("splitAuthor").map(KosherWhitelist.splitAuthor), exp("splitAuthor") as! [[String]])
    }

    func testFemaleMusicDefaultOffAndPlaylists() {
        let s = InMemoryKosherSettings()
        XCTAssertFalse(s.kosherFemaleMusic)
        XCTAssertTrue(s.kosherFilterEnabled)
        let w = whitelist(KosherRemoteRules.defaults, female: false)
        XCTAssertTrue(w.allowsPlaylist(KosherPlaylist(id: "LM", author: nil)))
        XCTAssertTrue(w.allowsPlaylist(KosherPlaylist(id: "x", author: "Secular", isEditable: true)))
        XCTAssertFalse(w.allowsPlaylist(KosherPlaylist(id: "x", author: nil)))
        XCTAssertFalse(w.allows(.podcast))
        let pod = KosherSong(id: "p", title: "t", artists: ["Avraham Fried"], musicVideoType: "MUSIC_VIDEO_TYPE_PODCAST_EPISODE")
        XCTAssertFalse(w.allowsSong(pod))
        XCTAssertEqual(KosherSettingsKeys.homeFeedCache, "kosherHomeFeedCacheV3")
    }

    func testBlockedSongs() throws {
        var r = KosherRemoteRules.defaults
        r.blockedSongs = ["kJnOQQ815LQ"]
        let w = whitelist(r, female: false)
        XCTAssertFalse(w.allowsSong(KosherSong(id: "kJnOQQ815LQ", title: "x", artists: ["Avraham Fried"])))
        XCTAssertTrue(w.allowsSong(KosherSong(id: "other", title: "x", artists: ["Avraham Fried"])))
        XCTAssertEqual(KosherRemoteRules.parseCache(KosherRemoteRules.toCache(r)), r)
        let doc = #"{"fields":{"blockedSongs":{"arrayValue":{"values":[{"stringValue":" abc "}]}}}}"#
        XCTAssertEqual(try KosherRemoteRules.parseFirestore(doc)?.blockedSongs, ["abc"])
    }

    func testSameNameArtists() {
        var r = KosherRemoteRules.defaults
        r.extraArtists = ["Akiva", "Chaim", "Zusha", "UCaaaaaaaaaaaaaaaaaaaaaa"]
        let w = whitelist(r, female: false); w.checkIdentity = true
        let akiva = "UCjgCYlDrW4KfazEah3uT5cA"
        func artist(_ n: String, _ id: String) -> Bool { w.allows(.artist(name: n, id: id)) }
        XCTAssertTrue(artist("Akiva", akiva)); XCTAssertTrue(artist("עקיבא", akiva))
        XCTAssertFalse(artist("AKIVA", "UCsomebodyelse")); XCTAssertFalse(artist("akiva", ""))
        XCTAssertFalse(artist("Chaim", "UCanyone")); XCTAssertFalse(artist("Chaim", ""))
        XCTAssertTrue(artist("Zusha", "UC5rKMtdamiGoJUq4fsKn-pg")); XCTAssertTrue(artist("Zusha", ""))
        XCTAssertTrue(artist("Any Name", "UCaaaaaaaaaaaaaaaaaaaaaa"))
        XCTAssertTrue(w.allows(.album(KosherAlbum(id: "a", title: "אל תעזבי ידיים", artists: ["עקיבא"], artistIds: [akiva]))))
        XCTAssertFalse(w.allowsSong(KosherSong(id: "s", title: "t", artists: ["akiva"], artistIds: ["UCno"])))
        XCTAssertTrue(w.allowsArtistName("Akiva")); XCTAssertFalse(w.allowsArtistName("Chaim"))
        XCTAssertTrue(artist("Avraham Fried", "UCwhatever"))
        // One song and its single by RSF, nobody else called RSF.
        XCTAssertTrue(w.allowsSong(KosherSong(id: "rAqbkJHu1zQ", title: "Kaveh El Hashem", artists: ["RSF"], artistIds: [""])))
        XCTAssertTrue(w.allows(.album(KosherAlbum(id: "MPREb_HuzsdcZtnqo", title: "Kaveh El Hashem", artists: ["RSF"], artistIds: [""]))))
        XCTAssertFalse(w.allowsSong(KosherSong(id: "zS-ioYmsqRU", title: "The River", artists: ["RSF"], artistIds: ["UCjFMRLpJUbBoRD1K56ZlQvQ"])))
        XCTAssertFalse(artist("RSF", "")); XCTAssertFalse(artist("RSF", "UCjFMRLpJUbBoRD1K56ZlQvQ"))
        r.blocked.append(akiva)
        let b = whitelist(r, female: false); b.checkIdentity = true
        XCTAssertFalse(b.allows(.artist(name: "Akiva", id: akiva)))
    }

    func testJoinedSpellings() {
        var r = KosherRemoteRules.defaults
        r.extraArtists = ["איתי דוד", "ישי ריבו", "Akiva"]; r.blocked.append("זמר חסום"); r.extraFemale.append("זמרת אחת")
        let w = whitelist(r, female: false); w.checkIdentity = true
        func song(_ n: String, _ id: String = "") -> Bool { w.allowsSong(KosherSong(id: "s", title: "t", artists: [n], artistIds: [id])) }
        XCTAssertTrue(song("ישי ריבו - Ishay Ribo", "UCVYVQD6Qpuvo-Zg_jmjTrkw"))
        XCTAssertTrue(song("איתי דוד - Itay David")); XCTAssertTrue(song("Itay David-איתי דוד")); XCTAssertTrue(song("Itay David | איתי דוד"))
        XCTAssertTrue(w.allows(.album(KosherAlbum(id: "a", title: "לצלול", artists: ["איתי דוד - Itay David"], artistIds: [""]))))
        // Both halves have to be allowed.
        XCTAssertFalse(song("איתי דוד - Somebody Else")); XCTAssertFalse(song("מישהו אחר - Itay David"))
        XCTAssertFalse(song("זמר חסום - Itay David")); XCTAssertFalse(song("זמרת אחת - Itay David"))
        // A shared one-word name still needs its own ID.
        XCTAssertTrue(song("עקיבא - Akiva", "UCjgCYlDrW4KfazEah3uT5cA")); XCTAssertFalse(song("עקיבא - Akiva", "UCsomebodyelse"))
        // The same script on both sides, or a dash inside a name: left whole.
        XCTAssertEqual(KosherWhitelist.spellings("Itay David - Topic"), ["Itay David - Topic"])
        XCTAssertEqual(KosherWhitelist.spellings("בן-ארי"), ["בן-ארי"])
    }

    func testHomeFeedAssembly() throws {
        func song(_ id: String, _ a: String) -> KosherSong { KosherSong(id: id, title: id, artists: [a]) }
        let results: [(name: String, artist: KosherArtist?, songs: [KosherSong])] = (0 ..< 5).map { i in
            ("A\(i)", KosherArtist(id: "a\(i)", title: "Artist \(i)"), (0 ..< 5).map { song("s\(i)-\($0)", "A\(i)") })
        }
        let c = try XCTUnwrap(KosherHomeFeed.assemble(
            artistResults: results,
            themeResults: [("Kumzitz", (0 ..< 6).map { song("k\($0)", "x") }), ("Niggunim", [song("n", "x")])],
            albums: [KosherAlbum(id: "al1", title: "Old", artists: [], year: "2001"), KosherAlbum(id: "al2", title: "New", artists: [], year: "2024")],
            videos: [], shuffle: { $0 }))
        XCTAssertEqual(c.speedDial.prefix(2).map(\.id), ["a0", "s0-0"])
        XCTAssertEqual(c.sections.map(\.title), ["Featured artists", "Popular from Artist 0", "Popular from Artist 1",
                                                 "Popular from Artist 2", "Popular from Artist 3"])
        XCTAssertEqual(c.mixes.map(\.title), ["Kumzitz"])
        XCTAssertEqual(c.latestReleases.map(\.id), ["al2", "al1"])
        let back = try JSONDecoder().decode(KosherHomeFeed.Content.self, from: JSONEncoder().encode(c))
        XCTAssertEqual(back, c)
    }
}

/// Kotlin's String.compareTo / sorted(): UTF-16 code unit order.
func kotlinLess(_ a: String, _ b: String) -> Bool { Array(a.utf16).lexicographicallyPrecedes(Array(b.utf16)) }
