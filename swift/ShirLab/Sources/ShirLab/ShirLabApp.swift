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
        ShirWidgetStore.start()
        _ = CarPlaySceneDelegate.self   // only named in Info.plist; this keeps it in the app
    }
    var body: some Scene { WindowGroup { RootView() } }
}
