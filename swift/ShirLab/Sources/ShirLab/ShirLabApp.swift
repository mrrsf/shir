import SwiftUI

@main
struct ShirApp: App {
    init() {
        _ = Backend.shared
        _ = Player.shared
        _ = Kosher.shared; _ = AlbumIndex.shared; SpotifyImport.shared.resume()
        ShirActivity.shared.start()
        WatchLink.shared.start()
        Lab.start()
        ShirWidgetStore.start()
        Task { @MainActor in try? await Task.sleep(nanoseconds: 5_000_000_000); Made.shared.refreshIfNeeded() }
        Task { @MainActor in          // Musixmatch ready before the first song asks for its words
            await Backend.shared.waitReady()
            if MusixmatchAuth.shared.login != nil { await MusixmatchAPI.shared.warmUp() }
        }
        _ = CarPlaySceneDelegate.self   // only named in Info.plist; this keeps it in the app
    }
    var body: some Scene { WindowGroup { RootView() } }
}
