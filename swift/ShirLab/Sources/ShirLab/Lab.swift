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
            if args.contains("-rail") {       // the bar at the side, on every tab, with the small player beside it
                Player.shared.play([song("10gf9-kRSVQ", "Evergreen", "Zusha", 190)])
                for (i, t) in [AppTab.home, .search, .library, .settings].enumerated() {
                    Nav.shared.tab = t.rawValue; NotificationCenter.default.post(name: .init("shirLabTab"), object: t.rawValue)
                    try? await Task.sleep(nanoseconds: 5_000_000_000); print("SHOT", i + 1); fflush(stdout); try? await Task.sleep(nanoseconds: 20_000_000_000)
                }
                print("LAB DONE"); return
            }
            if args.contains("-railStay") { Player.shared.play([song("10gf9-kRSVQ", "Evergreen", "Zusha", 190)]); return }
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
