import SwiftUI
import OpenWinderUI

@main
struct OpenWinderApp: App {
    @NSApplicationDelegateAdaptor private var delegate: OpenWinderAppDelegate

    var body: some Scene {
        WindowGroup("Open Winder") { ContentView() }
    }
}
