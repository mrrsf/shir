import SwiftUI

@main
struct ShirApp: App {
    init() {
        _ = Backend.shared
        _ = Player.shared
        _ = Kosher.shared
        ShirActivity.shared.start()
        WatchLink.shared.start()
        Lab.start()
        WidgetSync.shared.start()   // Home Screen widgets, Control Center and Siri phrases
        _ = CarPlaySceneDelegate.self   // only named in Info.plist; this keeps it in the app
    }
    var body: some Scene {
        WindowGroup {
            RootView().onOpenURL { url in
                // The widgets open shir://player
                if url.scheme == "shir", url.host == "player" { NotificationCenter.default.post(name: .init("shirOpenPlayer"), object: nil) }
            }
        }
    }
}
