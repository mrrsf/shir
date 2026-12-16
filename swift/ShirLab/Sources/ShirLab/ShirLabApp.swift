import SwiftUI

@main
struct ShirApp: App {
    init() {
        _ = Backend.shared
        _ = Player.shared
        _ = Kosher.shared
    }
    var body: some Scene { WindowGroup { RootView() } }
}
