import SwiftUI

@main
struct MurmurApp: App {
    @State private var app = AppModel()

    #if DEBUG
    init() { Benches.start() }
    #endif

    var body: some Scene {
        WindowGroup {
            AppContent(app: $app) { RootView().keepsScreenAwakeWhileWorking() }
        }
    }
}
