import SwiftUI
#if os(iOS)
import CoreHaptics
#endif

/// Something said to the hand: taps and hums, each with its own strength and sharpness.
struct Feel: Equatable {
    struct Beat: Equatable {
        var at: Double
        /// 0…1.
        var strength: Float
        /// 0 is dull, 1 is crisp.
        var sharpness: Float
        /// 0 is a tap, more is a hum of so many seconds.
        var length = 0.0
    }

    var name: String
    var beats: [Beat]
    var duration: Double { beats.map { $0.at + $0.length }.max() ?? 0 }

    init(_ name: String, _ beats: [Beat]) { (self.name, self.beats) = (name, beats) }

    // MARK: Under the finger

    /// The grain of a row that slides: one for every few points of the way.
    static let grain = Feel("grain", [Beat(at: 0, strength: 0.28, sharpness: 0.55)])
    /// A button has come out whole.
    static let shown = Feel("shown", [Beat(at: 0, strength: 0.95, sharpness: 0.45)])
    /// Let go here and the page turns.
    static let notch = Feel("notch", [Beat(at: 0, strength: 0.4, sharpness: 0.6)])
    /// Let go here and it is done.
    static let armed = Feel("armed", [Beat(at: 0, strength: 1, sharpness: 0.9)])
    /// The same, for what cannot be taken back.
    static let grave = Feel("grave", [Beat(at: 0, strength: 1, sharpness: 0.1), Beat(at: 0.02, strength: 0.7, sharpness: 0, length: 0.12)])
    /// The finger went back.
    static let released = Feel("released", [Beat(at: 0, strength: 0.3, sharpness: 0.1)])
    /// Up for yes, down for no.
    static let yes = Feel("yes", [Beat(at: 0, strength: 0.45, sharpness: 0.5), Beat(at: 0.07, strength: 0.9, sharpness: 0.9)])
    static let no = Feel("no", [Beat(at: 0, strength: 0.9, sharpness: 0.4), Beat(at: 0.07, strength: 0.5, sharpness: 0)])
    /// There is no page on this side.
    static let wall = Feel("wall", [Beat(at: 0, strength: 0.55, sharpness: 0)])

    // MARK: Work

    static let failed = Feel("failed", [Beat(at: 0, strength: 1, sharpness: 0.1, length: 0.12), Beat(at: 0.2, strength: 0.8, sharpness: 0.1, length: 0.12),
                                        Beat(at: 0.4, strength: 0.6, sharpness: 0, length: 0.3)])

    /// Every stage has a rhythm of its own, after what the strip draws for it.
    static func work(_ kind: WorkKind) -> Feel? {
        let beats: [Beat]
        switch kind {
        // Runs every time the app is opened: nobody waits for it.
        case .sync: return nil
        // Dropped into the box.
        case .importing: beats = [Beat(at: 0, strength: 0.45, sharpness: 0.7), Beat(at: 0.12, strength: 1, sharpness: 0.1)]
        // Drops, each heavier than the last.
        case .download: beats = [Beat(at: 0, strength: 0.35, sharpness: 0.9), Beat(at: 0.14, strength: 0.6, sharpness: 0.6), Beat(at: 0.28, strength: 0.9, sharpness: 0.3)]
        // Busy tone.
        case .offline: beats = [Beat(at: 0, strength: 0.6, sharpness: 0.1, length: 0.18), Beat(at: 0.34, strength: 0.6, sharpness: 0.1, length: 0.18)]
        // One long hum of a machine starting.
        case .load: beats = [Beat(at: 0, strength: 0.4, sharpness: 0.1, length: 0.5)]
        // Speech: syllables of uneven length.
        case .listen: beats = [Beat(at: 0, strength: 0.45, sharpness: 0.35, length: 0.07), Beat(at: 0.12, strength: 0.9, sharpness: 0.35, length: 0.15),
                               Beat(at: 0.33, strength: 0.5, sharpness: 0.35, length: 0.06), Beat(at: 0.44, strength: 0.75, sharpness: 0.35, length: 0.1)]
        // A finger along the lines of a page.
        case .read: beats = (0..<7).map { Beat(at: Double($0) * 0.065, strength: 0.35, sharpness: 0.8) }
        // Typewriter: three keys and the bell.
        case .summary: beats = [Beat(at: 0, strength: 0.6, sharpness: 0.7), Beat(at: 0.09, strength: 0.6, sharpness: 0.7), Beat(at: 0.18, strength: 0.6, sharpness: 0.7),
                                Beat(at: 0.42, strength: 1, sharpness: 1)]
        // Heartbeat: people.
        case .entities: beats = [Beat(at: 0, strength: 0.95, sharpness: 0.2), Beat(at: 0.15, strength: 0.55, sharpness: 0.1),
                                 Beat(at: 0.6, strength: 0.95, sharpness: 0.2), Beat(at: 0.75, strength: 0.55, sharpness: 0.1)]
        // A flag goes up and snaps.
        case .moments: beats = [Beat(at: 0, strength: 0.35, sharpness: 0.4, length: 0.28), Beat(at: 0.32, strength: 1, sharpness: 0.9)]
        // Two ticks on a list, short and long stroke.
        case .tasks: beats = [Beat(at: 0, strength: 0.4, sharpness: 0.9), Beat(at: 0.08, strength: 0.9, sharpness: 0.9),
                              Beat(at: 0.36, strength: 0.4, sharpness: 0.9), Beat(at: 0.44, strength: 0.9, sharpness: 0.9)]
        // Three different voices.
        case .views: beats = [Beat(at: 0, strength: 0.8, sharpness: 0), Beat(at: 0.24, strength: 0.8, sharpness: 0.5), Beat(at: 0.48, strength: 0.8, sharpness: 1)]
        // Two strokes of a brush.
        case .draw: beats = [Beat(at: 0, strength: 0.45, sharpness: 0.7, length: 0.22), Beat(at: 0.32, strength: 0.7, sharpness: 0.3, length: 0.34)]
        // Ta-da-dam, and it rings.
        case .done: beats = [Beat(at: 0, strength: 0.5, sharpness: 0.3), Beat(at: 0.1, strength: 0.7, sharpness: 0.5), Beat(at: 0.2, strength: 1, sharpness: 0.7),
                             Beat(at: 0.22, strength: 0.45, sharpness: 0.5, length: 0.3)]
        }
        return Feel(kind.rawValue, beats)
    }

    #if os(iOS)
    func pattern() throws -> CHHapticPattern {
        try CHHapticPattern(events: beats.map { b in
            CHHapticEvent(eventType: b.length > 0 ? .hapticContinuous : .hapticTransient,
                          parameters: [CHHapticEventParameter(parameterID: .hapticIntensity, value: b.strength),
                                       CHHapticEventParameter(parameterID: .hapticSharpness, value: b.sharpness)],
                          relativeTime: b.at, duration: b.length)
        }, parameters: [])
    }
    #endif
}

/// Plays what is felt. Only an iPhone has something to play it with; elsewhere nothing happens.
@MainActor
final class Hand {
    static let shared = Hand()
    #if os(iOS)
    private var engine: CHHapticEngine?
    /// Until when the last stage is being played.
    private var busy = 0.0
    /// The grain comes many times a second, so it is made once.
    private var grain: CHHapticPatternPlayer?
    private var lastGrain = 0.0
    #endif

    static let step: CGFloat = 5

    /// A row under the finger has moved: a light tap for every step of the way, there and back.
    func drag(from old: CGFloat, to new: CGFloat) {
        guard Int(abs(old) / Self.step) != Int(abs(new) / Self.step) else { return }
        #if os(iOS)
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
        #endif
    }

    /// Wakes the engine, so that the first tap of a swipe is not late.
    func prepare() {
        #if os(iOS)
        ready()?.start(completionHandler: nil)
        #endif
    }

    /// `waits`: after what is still being played instead of over it, or two rhythms make a third.
    func play(_ feel: Feel, waits: Bool = false) {
        #if os(iOS)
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
        #endif
    }

    #if os(iOS)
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
    #endif
}

#if os(iOS)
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
#endif
