import DiskmapUI
import SwiftUI

@main
struct DiskmapApp: App {
    init() {
        // Also run from `swift run`, without an app bundle: show in the Dock and come to the front.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate()
    }

    var body: some Scene {
        Settings { DiskmapSettings() }
        WindowGroup("diskmap") {
            ContentView()
                .frame(minWidth: 900, minHeight: 560)
        }
    }
}
