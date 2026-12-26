#if os(iOS)
import SwiftUI
import UIKit

/// Stops the screen from auto-locking while a model is downloading or a recording is being
/// processed: iOS suspends the app soon after the lock, which would stall both.
/// The flag is lost when set while the app is not in front, so it is set anew for as long as there is work.
private struct KeepAwake: ViewModifier {
    @Environment(ModelManager.self) private var models
    @Environment(ProcessingCenter.self) private var processing
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        let busy = app.importing > 0 || !models.downloads.isEmpty || !processing.stages.isEmpty
        content
            .task(id: Key(busy: busy, active: scenePhase == .active)) {
                guard scenePhase == .active else { return }
                guard busy else {
                    // One recording ends a moment before the next begins.
                    try? await Task.sleep(for: .seconds(5))
                    if !Task.isCancelled { UIApplication.shared.isIdleTimerDisabled = false }
                    return
                }
                while !Task.isCancelled {
                    UIApplication.shared.isIdleTimerDisabled = false
                    UIApplication.shared.isIdleTimerDisabled = true
                    try? await Task.sleep(for: .seconds(15))
                }
            }
    }

    private struct Key: Equatable { var busy, active: Bool }
}

extension View {
    func keepsScreenAwakeWhileWorking() -> some View { modifier(KeepAwake()) }
}
#endif
