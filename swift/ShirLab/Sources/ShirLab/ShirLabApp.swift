import Intents
import SwiftUI

@main
struct ShirApp: App {
    @UIApplicationDelegateAdaptor(ShirAppDelegate.self) private var delegate
    init() {
        Gate.app = .init(token: { try await Account.shared.token() }, device: ShirActivity.shared.installId, signOut: { Account.shared.signOut() }, tint: spGreen, name: "Shir")
        _ = Backend.shared
        _ = Player.shared
        _ = Kosher.shared; _ = AlbumIndex.shared; _ = Uploads.shared; SpotifyImport.shared.resume()
        Task { @MainActor in try? await Task.sleep(nanoseconds: 12_000_000_000); await PlaylistActions.weekly() }
        Task { @MainActor in await Jam.shared.check() }
        ShirActivity.shared.start()
        WatchLink.shared.start()
        Lab.start()
        ShirWidgetStore.start()
        Suggestions.shared.start()
        Notices.shared.start()
        Task { @MainActor in try? await Task.sleep(nanoseconds: 5_000_000_000); Made.shared.refreshIfNeeded() }
        Task { @MainActor in          // Musixmatch ready before the first song asks for its words
            await Backend.shared.waitReady()
            if MusixmatchAuth.shared.login != nil { await MusixmatchAPI.shared.warmUp() }
        }
        _ = CarPlaySceneDelegate.self   // only named in Info.plist; this keeps it in the app
    }
    var body: some Scene { WindowGroup {
        // A tap on a suggested cover can also open Shir with it, instead of playing it from outside.
        RootView().modifier(ArtistPicking()).onContinueUserActivity("INPlayMediaIntent") { a in if let i = a.interaction?.intent as? INPlayMediaIntent { Task { _ = await Suggestions.shared.play(i) } } }
    } }
}
