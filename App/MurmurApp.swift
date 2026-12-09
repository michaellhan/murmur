import SwiftUI

@main
struct MurmurApp: App {
    @StateObject private var engine = DictationEngine()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(engine)
                .onOpenURL { engine.handleURL($0) }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { engine.refreshKeyboardPing() }
                    // Once you've gone back to the other app, drop the "go back" banner.
                    if phase == .background { engine.launchedFromKeyboard = false }
                }
        }
    }
}
