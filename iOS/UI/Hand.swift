import CoreHaptics
import SwiftUI

extension Feel {
    func pattern() throws -> CHHapticPattern {
        try CHHapticPattern(events: beats.map { b in
            CHHapticEvent(eventType: b.length > 0 ? .hapticContinuous : .hapticTransient,
                          parameters: [CHHapticEventParameter(parameterID: .hapticIntensity, value: b.strength),
                                       CHHapticEventParameter(parameterID: .hapticSharpness, value: b.sharpness)],
                          relativeTime: b.at, duration: b.length)
        }, parameters: [])
    }
}

/// Plays what is felt. The Mac has nothing to play it with, see its own `Hand`.
@MainActor
final class Hand {
    static let shared = Hand()
    private var engine: CHHapticEngine?
    /// Until when the last stage is being played.
    private var busy = 0.0
    /// The grain comes many times a second, so it is made once.
    private var grain: CHHapticPatternPlayer?
    private var lastGrain = 0.0

    static let step: CGFloat = 5

    /// A row under the finger has moved: a light tap for every step of the way, there and back.
    func drag(from old: CGFloat, to new: CGFloat) {
        guard Int(abs(old) / Self.step) != Int(abs(new) / Self.step) else { return }
        // Closer together they would run into one buzz.
        let now = CACurrentMediaTime()
        guard now - lastGrain > 0.02 else { return }
        lastGrain = now
        #if DEBUG
        print("[Murmur] feel: grain", Int(new))
        #endif
        guard let engine = ready() else { return }
        do {
            try engine.start()
            if grain == nil { grain = try engine.makePlayer(with: Feel.grain.pattern()) }
            try grain?.start(atTime: CHHapticTimeImmediate)
        } catch {
            self.engine = nil
            grain = nil
        }
    }

    /// Wakes the engine, so that the first tap of a swipe is not late.
    func prepare() {
        ready()?.start(completionHandler: nil)
    }

    /// `waits`: after what is still being played instead of over it, or two rhythms make a third.
    func play(_ feel: Feel, waits: Bool = false) {
        #if DEBUG
        print("[Murmur] feel:", feel.name)
        #endif
        guard let engine = ready() else { return }
        do {
            try engine.start()
            let now = engine.currentTime, start = waits ? max(now, busy + 0.25) : now
            // Stages that fly by are not worth a queue.
            guard start - now < 1 else { return }
            if waits { busy = start + feel.duration }
            try engine.makePlayer(with: feel.pattern()).start(atTime: start > now ? start : CHHapticTimeImmediate)
        } catch {
            self.engine = nil
            print("[Murmur] no haptics:", error)
        }
    }

    private func ready() -> CHHapticEngine? {
        if let engine { return engine }
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics, let new = try? CHHapticEngine() else { return nil }
        // Leaves the sound of the player and the recorder alone.
        new.playsHapticsOnly = true
        new.isAutoShutdownEnabled = true
        new.resetHandler = { Task { @MainActor in Hand.shared.engine = nil } }
        // Its clock begins anew.
        busy = 0
        grain = nil
        engine = new
        return new
    }
}

/// Every stage of the work the user waits for is felt as it begins, and so is its end.
private struct FeelsWork: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(Prefs.feelsStages) private var isOn = true

    private struct Step: Equatable { var kind: WorkKind; var recording: UUID? }

    private var step: Step? {
        // Pictures for old recordings and second thoughts come unasked, one after another.
        guard !app.processing.isUnasked, let a = app.activity(title: { _ in nil }) else { return nil }
        // Waiting in line is not work yet.
        return a.kind == .load && a.recordingID == nil ? nil : Step(kind: a.kind, recording: a.recordingID)
    }

    func body(content: Content) -> some View {
        content.onChange(of: step) { old, new in
            // The microphone would hear it.
            guard isOn, scenePhase == .active, app.recorder.state != .recording else { return }
            if let id = old?.recording, new?.recording != id {
                let failed = app.processing.errors[id] != nil || app.processing.pictureErrors[id] != nil
                if let feel = failed ? .failed : Feel.work(.done) { Hand.shared.play(feel, waits: true) }
            }
            if let new, let feel = Feel.work(new.kind) { Hand.shared.play(feel, waits: true) }
        }
    }
}

extension View {
    func feelsWork() -> some View { modifier(FeelsWork()) }
}
