import AVFoundation
import SwiftUI

/// Only for the automatic tests on GitHub (debug builds started with -lab): skips the sign-in screen, plays a long song
/// and prints the log. In the app people install, `on` is always false and nothing here runs.
@MainActor enum Lab {
    #if DEBUG
    static let on = ProcessInfo.processInfo.arguments.contains("-lab")
    static var windows: [UIWindow] = []
    static func start() {
        guard on else { return }
        Prefs.shared.onboarded = true
        let args = ProcessInfo.processInfo.arguments
        Theme.shared.setStyle(args.contains("-am") ? .appleMusic : .spotify)
        if args.contains("-amLyrics") { AMPane.shared.pane = .lyrics }
        var seen = 0
        Task { while true { let l = Backend.shared.log; for x in l.dropFirst(min(seen, l.count)) { print("LOG", x) }; seen = l.count; try? await Task.sleep(nanoseconds: 300_000_000) } }
        Task {
            await Backend.shared.waitReady()
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            func song(_ id: String, _ t: String, _ a: String, _ d: Int) -> Track { Track(id: id, title: t, artists: [ArtistRef(name: a, id: "")], album: nil, thumb: "", duration: d, videoType: "song") }
            Player.shared.radio = false
            if args.contains("-amTour") {     // the player at both of the Duo's sizes, one above the other on an iPad
                func shot(_ n: String, wait: UInt64 = 3) async { try? await Task.sleep(nanoseconds: wait * 1_000_000_000); print("SHOT", n); fflush(stdout); try? await Task.sleep(nanoseconds: 9_000_000_000) }
                var a = song("B-t99D-2Lmo", "I Can Be", "Yaakov Shwekey", 272)
                a.thumb = "https://yt3.googleusercontent.com/Nhdo3FCj7JtMzaflxjpnp_RqPtOjL8eyS8nYwTPC4iLYY5_Wqu2SGX44vR1mlXAx1GcIjzP1YTfSnWrgsA=w60-h60-l90-rj"
                Player.shared.play([a]); try? await Task.sleep(nanoseconds: 12_000_000_000); Player.shared.seek(66)
                AMPane.shared.pane = .none; AMPane.shared.columnsClosed = true
                if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
                    for f in [CGRect(x: 20, y: 24, width: 949, height: 667), CGRect(x: 20, y: 696, width: 466, height: 678)] {
                        let h = UIHostingController(rootView: AMPlayer()); h.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 0, bottom: 20, right: 84)
                        let w = UIWindow(windowScene: scene); w.frame = f; w.clipsToBounds = true; w.windowLevel = .normal + 1; w.rootViewController = h; w.isHidden = false; windows.append(w)
                    }
                }
                await shot("1-cover")
                withAnimation(.linear(duration: 14)) { AMPane.shared.pane = .lyrics; AMPane.shared.columnsClosed = false }
                await shot("2-moving", wait: 4)
                await shot("3-lyrics", wait: 6)
                Sing.shared.toggle(); await shot("4-sing")
                AMPane.shared.toggle(.queue); await shot("5-queue")
                print("LAB DONE"); return
            }
            if args.contains("-newTour") {     // the first screen, and Sing beside the lyrics, at the Duo's sizes on an iPad
                Player.shared.play([song("B-t99D-2Lmo", "I Can Be", "Yaakov Shwekey", 272)]); try? await Task.sleep(nanoseconds: 12_000_000_000); Player.shared.seek(66)
                @MainActor func show(_ v: [(CGRect, AnyView)]) {
                    windows.forEach { $0.isHidden = true }; windows = []
                    guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
                    for (f, x) in v { let h = UIHostingController(rootView: x), w = UIWindow(windowScene: scene); w.frame = f; w.clipsToBounds = true; w.windowLevel = .normal + 1; w.rootViewController = h; w.isHidden = false; windows.append(w) }
                }
                func shot(_ n: String) async { try? await Task.sleep(nanoseconds: 3_000_000_000); print("SHOT", n); fflush(stdout); try? await Task.sleep(nanoseconds: 9_000_000_000) }
                let big = CGRect(x: 20, y: 24, width: 949, height: 640), small = CGRect(x: 20, y: 680, width: 400, height: 680), other = CGRect(x: 440, y: 680, width: 400, height: 680)
                show([(big, AnyView(ThemeGate())), (small, AnyView(ThemeGate())), (other, AnyView(AccountSheet(required: true, step: .password)))])
                await shot("1-first")
                let lyrics = AnyView(LyricsView { }.padding(16).foregroundStyle(.white).background(Theme.shared.artColor))
                show([(big, AnyView(LyricsFull())), (small, lyrics), (other, AnyView(PlayerView()))])
                await shot("2-off"); Sing.shared.toggle(); await shot("3-sing")
                print("LAB DONE"); return
            }
            if args.contains("-pages") {      // the playlist page with real songs; PagesTest.swift taps its buttons
                var l: [Track] = []
                for q in ["Zusha Evergreen", "Yaakov Shwekey I Can Be", "Benny Friedman", "Mordechai Shapiro", "Ishay Ribo"] { l += ((try? await Backend.shared.search(q, "song"))?.songs ?? []).filter(Kosher.shared.ok).prefix(2) }
                Library.shared.playlists = []; let p = Library.shared.newPlaylist("Lab mix"); PlaylistActions.add(l, to: p.id)
                Nav.shared.tab = AppTab.library.rawValue; NotificationCenter.default.post(name: .init("shirLabTab"), object: AppTab.library.rawValue)
                if args.contains("-more") {      // the library's Edit, a radio's page and the Home covers of lists played before
                    Library.shared.followed = l.compactMap { $0.artists.first }.filter { !$0.id.isEmpty }.map { ArtistItem(id: $0.id, name: $0.name, thumb: "") }
                    let who = l.first?.artists.first?.name ?? "Zusha", mine = l.filter { $0.artists.first?.name == who }
                    for (t, f) in zip(l, [PlayedList(kind: "station", ref: who, title: "\(who) & Similar Artists", songs: mine), PlayedList(kind: "mix", ref: "none", title: "Daily Mix 2", hue: 0.6, songs: l), PlayedList(kind: "liked", ref: "", title: "Favourite Songs", songs: l)]) { Library.shared.played(t, from: f); Library.shared.addRecent(t) }
                    print("LAB PAGES more"); try? await Task.sleep(nanoseconds: 70_000_000_000)
                    Nav.shared.open(.station(who, mine)); print("LAB STATION"); try? await Task.sleep(nanoseconds: 45_000_000_000); Jam.shared.open = true; return
                }
                try? await Task.sleep(nanoseconds: 1_500_000_000); Nav.shared.open(.playlist(p.id)); print("LAB PAGES", l.count)
                try? await Task.sleep(nanoseconds: 100_000_000_000)
                for (k, t) in l.enumerated() { let b = BeatStore.shared.info[t.id]; print("LAB BEAT", k, t.title, b?.bpm ?? 0, b?.camelot ?? "-") }
                return
            }
            if args.contains("-away") {       // a pretend Watch plays: this player has to be its player, and give it up again
                func at() -> Double { Date().timeIntervalSince1970 * 1000 }
                func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
                let q = #"[{"id":"awaysongone","title":"One","artists":[{"name":"A","id":""}],"thumb":"","duration":150},{"id":"awaysongtwo","title":"Two","artists":[{"name":"B","id":""}],"thumb":"","duration":160}]"#
                func state(_ i: Int, _ t: Double, _ on: Bool) -> String { "{\"queue\":\(q),\"index\":\(i),\"time\":\(t),\"at\":\(at()),\"isPlaying\":\(on),\"duration\":150,\"shuffle\":true,\"again\":1}" }
                let c = Connect.shared, p = Player.shared
                @MainActor func say(_ n: String, _ ok: Bool) { print("LAB AWAY", ok ? "ok " : "BAD", n, "|", p.current?.title ?? "-", String(format: "%.1f", p.time), p.isPlaying, p.away?.name ?? "here", c.lastSent); fflush(stdout) }
                await wait(3)          // its own start-up look at the account (nobody is signed in here) is over
                p.queue = [song("mineownsong", "Mine", "Me", 100)]; p.index = 0
                c.apply("put", "{\"path\":\"/\",\"data\":{\"devices\":{\"w\":{\"id\":\"w\",\"name\":\"My Watch\",\"model\":\"Apple Watch\",\"lastSeen\":\(at()),\"state\":\(state(0, 40, true))}}}}"); await wait(1)
                say("shows the Watch's song", p.away?.name == "My Watch" && p.current?.title == "One" && p.isPlaying && p.time > 40 && p.time < 43 && p.shuffle && p.repeatAll)
                p.toggle(); await wait(0.6); say("pause goes to it", c.lastSent == "pause" && !p.isPlaying && p.away != nil)
                p.toggle(); await wait(0.6); say("play goes to it", c.lastSent == "resume" && p.isPlaying)
                p.seek(90); await wait(0.6); say("seek goes to it", c.lastSent == "seek" && p.time > 89.5 && p.time < 92)
                p.next(); say("next goes to it", c.lastSent == "next")
                c.apply("put", "{\"path\":\"/devices/w/state\",\"data\":\(state(1, 3, true))}"); await wait(0.6); say("follows to the next song", p.current?.title == "Two" && p.time < 6)
                p.jump(to: 0); await wait(0.4); say("a song picked in the queue goes to it", c.lastSent == "take" && p.current?.title == "One" && p.away != nil)
                p.shuffle.toggle(); await wait(0.3); say("shuffle goes to it", c.lastSent == "shuffle" && !p.shuffle)
                p.addToQueue(song("addedsongxx", "Added", "C", 90)); await wait(0.3); say("the queue goes to it", c.lastSent == "queue" && p.queue.count == 3 && p.away != nil)
                c.apply("put", "{\"path\":\"/devices/w\",\"data\":null}"); await wait(0.6); say("it's gone: the song stays here, paused", p.away == nil && !p.isPlaying && p.current != nil && p.queue.count == 3)
                c.apply("put", "{\"path\":\"/devices/w\",\"data\":{\"id\":\"w\",\"name\":\"My Watch\",\"model\":\"Apple Watch\",\"lastSeen\":\(at()),\"state\":\(state(0, 10, true))}}"); await wait(0.5); say("back", p.away != nil)
                p.play([song("10gf9-kRSVQ", "Evergreen", "Zusha", 190)]); await wait(0.2); say("a song picked here plays here", p.away == nil && p.current?.title == "Evergreen")
                print("LAB DONE"); return
            }
            if args.contains("-mix") {        // one made-up song into another: the page, and the change really played
                @MainActor func make(_ id: String, _ bpm: Double, _ notes: [Double], _ secs: Double) {
                    let rate = 44100.0, n = AVAudioFrameCount(secs * rate), f = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!, b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: n)!; b.frameLength = n
                    let st = 60 / bpm
                    for i in 0..<Int(n) {
                        let t = Double(i) / rate, k = t.truncatingRemainder(dividingBy: st), bar = Int(t / st) % 4, sec = t.truncatingRemainder(dividingBy: st * 8) / (st * 8)
                        var v = (bar == 0 ? 0.42 : 0.28) * sin(2 * .pi * 55 * k) * exp(-k * 16) + 0.2 * exp(-(t.truncatingRemainder(dividingBy: st / 2)) * 300) * sin(2 * .pi * 5000 * t)
                        for h in notes { v += 0.09 * (0.4 + 0.6 * sec) * sin(2 * .pi * h * t) }
                        v *= min(1, t * 2, (secs - t) / 3)
                        b.floatChannelData![0][i] = Float(v); b.floatChannelData![1][i] = Float(v)
                    }
                    let u = Library.shared.fileURL(id); try? FileManager.default.removeItem(at: u)
                    do { let o = try AVAudioFile(forWriting: u, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128000]); try o.write(from: b) } catch { print("LAB can't write", error) }
                }
                // A plain tone recorded at 48 kHz has to come out of the reader without a single seam.
                for rate in [48000.0, 44100] {
                    let n = AVAudioFrameCount(20 * rate), f = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!, b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: n)!, u = FileManager.default.temporaryDirectory.appendingPathComponent("tone\(Int(rate)).m4a"); b.frameLength = n
                    for i in 0..<Int(n) { let v = Float(0.5 * sin(2 * .pi * 220 * Double(i) / rate)); b.floatChannelData![0][i] = v; b.floatChannelData![1][i] = v }
                    do { let o = try AVAudioFile(forWriting: u, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128000]); try o.write(from: b) } catch { print("LAB can't write", error) }
                    if let p = await MixRender.sound(u, from: 5.00001, to: 15) { var worst: Float = 0; for i in 1..<(p.l.count - 1) { worst = max(worst, abs(p.l[i + 1] - 2 * p.l[i] + p.l[i - 1])) }; print(String(format: "LAB SEAMS %.0f Hz: sharpest bend %.5f (a clean tone has 0.00049)", rate, worst)) }
                }
                make("labsongoneA", 140, [261.6, 329.6, 392], 60); make("labsongtwoB", 68, [261.6, 329.6, 392], 70)
                let x = song("labsongoneA", "First Song", "Singer One", 60), y = song("labsongtwoB", "Second Song", "Singer Two", 70)
                Library.shared.playlists = []; var p = Library.shared.newPlaylist("Lab mix"); PlaylistActions.add([x, y], to: p.id); PlaylistActions.change(p.id) { $0.mix = true }; p = Library.shared.playlists[0]
                @MainActor func show(_ v: AnyView) { windows.forEach { $0.isHidden = true }; windows = []; guard let sc = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }; let h = UIHostingController(rootView: v), w = UIWindow(windowScene: sc); w.windowLevel = .normal + 1; w.rootViewController = h; w.isHidden = false; windows.append(w) }
                show(AnyView(MixEditPage(list: p.id, a: x, b: y)))
                try? await Task.sleep(nanoseconds: 25_000_000_000); print("SHOT mix-page"); fflush(stdout); try? await Task.sleep(nanoseconds: 9_000_000_000)
                for (n, k) in [("rise", MixLook(.rise)), ("surge", MixLook(.surge)), ("afterglow", MixLook(.afterglow, bars: 2))] {
                    PlaylistActions.change(p.id) { $0.joins = [Playlist.joinKey(x.id, y.id): k.text] }; show(AnyView(MixEditPage(list: p.id, a: x, b: y).id(n)))
                    try? await Task.sleep(nanoseconds: 4_000_000_000); print("SHOT mix-\(n)"); fflush(stdout); try? await Task.sleep(nanoseconds: 9_000_000_000)
                }
                windows.forEach { $0.isHidden = true }; windows = []
                for k in [MixLook(.blend, bars: 4), MixLook(.afterglow, bars: 2)] {
                    PlaylistActions.change(p.id) { $0.joins = [Playlist.joinKey(x.id, y.id): k.text] }
                    Player.shared.play([x, y], from: PlayedList(kind: "playlist", ref: p.id, title: p.name, songs: [])); try? await Task.sleep(nanoseconds: 3_000_000_000); print("LAB MIXING", Player.shared.mixing?.name ?? "none"); Player.shared.seek(12)
                    var was = ""
                    for _ in 0..<340 { try? await Task.sleep(nanoseconds: 200_000_000); let s = String(format: "%@ %.1f %@", Player.shared.current?.id ?? "-", Player.shared.time, Player.shared.isPlaying ? "playing" : "stopped"); if s != was, Player.shared.time > 38 || Player.shared.current?.id == y.id { print("AT", s) }; was = s; if Player.shared.current?.id == y.id, Player.shared.time > 22 { break } }
                }
                print("LAB DONE"); return
            }
            if args.contains("-move") {       // Apple Music: the player growing out of the small one, a card into its page, swiping a song (MoveTest.swift taps)
                if args.contains("-slow") { AMRise.shared.omega = 0.9 }
                var l: [Track] = []
                for q in ["Zusha Evergreen", "Yaakov Shwekey I Can Be", "Benny Friedman", "Mordechai Shapiro", "Ishay Ribo"] { l += ((try? await Backend.shared.search(q, "song"))?.songs ?? []).filter(Kosher.shared.ok).prefix(3) }
                Library.shared.liked = []
                Mixes.shared.all = [("On Repeat", 0.99), ("Morning Mix", 0.12), ("Evening Mix", 0.6)].map { PersonalMix(id: "lab" + $0.0, title: $0.0, subtitle: "The songs you can't stop playing, with a few you haven't heard for a while and some new ones that go with them, so there's always something to start with.", songs: l, hue: $0.1) }
                if let long = l.max(by: { $0.title.count < $1.title.count }) { Player.shared.play([long] + l) }
                print("LAB MOVE", l.count, Mixes.shared.shown.count); return
            }
            if args.contains("-type") {       // results while typing, without the Search key
                let m = SearchModel()
                for w in ["ekev", "love won't", "mordechai sha", "zusha ever"] {
                    let t0 = Date(); m.update(""); var typed = ""
                    for c in w { typed.append(c); m.update(typed); try? await Task.sleep(nanoseconds: 90_000_000) }
                    let end = Date(); var first: Double?
                    while m.waiting, Date().timeIntervalSince(end) < 12 { if first == nil, !m.hits.isEmpty { first = Date().timeIntervalSince(end) }; try? await Task.sleep(nanoseconds: 20_000_000) }
                    let done = Date().timeIntervalSince(end), before = Set(m.hits.map(\.id)), top = m.hits.prefix(4).map(\.text).joined(separator: " / ")
                    m.submit(); while m.waiting { try? await Task.sleep(nanoseconds: 20_000_000) }
                    print("LAB TYPE", w, String(format: "typing %.1fs, first result %.2fs, full %.2fs after the last letter", end.timeIntervalSince(t0), first ?? done, done), "|", before.count, "results, Enter adds", Set(m.hits.map(\.id)).subtracting(before).count, "|", top); fflush(stdout)
                }
                print("LAB DONE"); return
            }
            if args.contains("-artists") {    // the list of singers, over a page and over the full-screen player
                var t = song("UtS8ftJtupg", "Master of the World", "", 200)
                t.artists = [ArtistRef(name: "EKEV", id: "UCVlfqjN9vvYNKUFGF8AnaTw"), ArtistRef(name: "Yaakov Galen", id: "UCPl3UVLfAGeISMD1jkyIMfw")]
                func shot(_ n: String) async { try? await Task.sleep(nanoseconds: 5_000_000_000); print("SHOT", n); fflush(stdout); try? await Task.sleep(nanoseconds: 9_000_000_000) }
                Nav.shared.openArtist(of: t); await shot("artists-page"); Nav.shared.choosing = nil
                Player.shared.play([t]); try? await Task.sleep(nanoseconds: 3_000_000_000)
                NotificationCenter.default.post(name: .init("shirOpenPlayer"), object: nil); try? await Task.sleep(nanoseconds: 3_000_000_000)
                Nav.shared.openArtist(of: t); await shot("artists-player"); Nav.shared.choosing = nil; try? await Task.sleep(nanoseconds: 1_000_000_000)
                Nav.shared.openArtist(t.artists[1]); await shot("artists-opened")
                let p = try? await Backend.shared.artist("UCVlfqjN9vvYNKUFGF8AnaTw")
                if let p { let m = await Backend.shared.artistMore("UCVlfqjN9vvYNKUFGF8AnaTw", p); print("LAB ARTISTS his song on his page:", m.songs.first { $0.id == "YPYjUs99I-U" }.map { "\($0.artistLine) | \(Kosher.shared.ok($0)) | \($0.art)" } ?? "missing"); print("LAB ARTISTS the video:", (m.videos ?? []).filter { $0.id == "CbsQkiJO0sY" }.map { Kosher.shared.ok($0) }) }
                print("LAB DONE"); return
            }
            if args.contains("-rail") {       // the bar at the side, on every tab, with the small player beside it
                Player.shared.play([song("10gf9-kRSVQ", "Evergreen", "Zusha", 190)])
                for (i, t) in [AppTab.home, .search, .library, .settings].enumerated() {
                    Nav.shared.tab = t.rawValue; NotificationCenter.default.post(name: .init("shirLabTab"), object: t.rawValue)
                    try? await Task.sleep(nanoseconds: 5_000_000_000); print("SHOT", i + 1); fflush(stdout); try? await Task.sleep(nanoseconds: 20_000_000_000)
                }
                print("LAB DONE"); return
            }
            Player.shared.play([song("ZiOdNZtu6gE", "Second Dance I", "Meilech Halpern", 632), song("10gf9-kRSVQ", "Evergreen", "Zusha", 190)])
            for _ in 0..<12 { try? await Task.sleep(nanoseconds: 1_000_000_000); print("AT", Player.shared.time, Player.shared.isPlaying, Player.shared.duration) }
            Player.shared.seek(400); try? await Task.sleep(nanoseconds: 4_000_000_000); print("SEEK", Player.shared.time)
            Player.shared.next(); try? await Task.sleep(nanoseconds: 6_000_000_000); print("NEXT", Player.shared.current?.title ?? "-", Player.shared.time, Player.shared.error ?? "")
            if args.contains("-amTheme") { Nav.shared.open(.theme("Shabbos Table", "shabbos zemiros")) }
            else { NotificationCenter.default.post(name: .init("shirOpenPlayer"), object: nil) }
            print("LAB DONE")
        }
    }
    #else
    static let on = false
    static func start() {}
    #endif
}
