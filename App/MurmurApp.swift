import SwiftUI

@main
struct MurmurApp: App {
    @StateObject private var engine = DictationEngine()
    #if DEBUG
    @UIApplicationDelegateAdaptor(LabAppDelegate.self) private var labDelegate
    #endif
    @Environment(\.scenePhase) private var scenePhase

    init() {
        AppReturn.watchCornerDeliveries()
        #if DEBUG
        if let id = UserDefaults.standard.string(forKey: "returnTest") { AppReturn.selfTest(id) }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if let demo = UserDefaults.standard.string(forKey: "demo"), demo.hasPrefix("kb") {
                KeyboardLab(variant: demo)
            } else if UserDefaults.standard.string(forKey: "demo") == "practice" {
                PracticeView()
            } else {
                main
            }
            #else
            main
            #endif
        }
    }

    private var main: some View {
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
