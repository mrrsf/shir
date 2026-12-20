import Foundation

/// Only for the automatic tests on GitHub (debug builds started with -lab): skips the sign-in screen, plays a long song
/// and prints the log. In the app people install, `on` is always false and nothing here runs.
@MainActor enum Lab {
    #if DEBUG
    static let on = ProcessInfo.processInfo.arguments.contains("-lab")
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
