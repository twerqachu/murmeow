import SwiftUI

/// The keys that work together with Control on the Mac. While it is held, each is written on what it does.
/// Known by their place on the keyboard: under the Russian layout they are the same keys.
enum Hotkey: UInt16 {
    case one = 18, two = 19, three = 20, four = 21
    case q = 12, w = 13, e = 14
    case r = 15, i = 34, n = 45, f = 3, s = 1, p = 35, m = 46
    case plus = 24, back = 33

    var label: String {
        switch self {
        case .one: "⌃1"
        case .two: "⌃2"
        case .three: "⌃3"
        case .four: "⌃4"
        case .q: "⌃Q"
        case .w: "⌃W"
        case .e: "⌃E"
        case .r: "⌃R"
        case .i: "⌃I"
        case .n: "⌃N"
        case .f: "⌃F"
        case .s: "⌃S"
        case .p: "⌃P"
        case .m: "⌃M"
        case .plus: "⌃+"
        case .back: "⌃["
        }
    }

    /// In a text these move the cursor on every Mac, and there they keep doing so.
    var isForText: Bool { [.e, .n, .f, .p].contains(self) }

    /// For the parts of a switch, from the left.
    static let row: [Hotkey] = [.q, .w, .e]
}

extension View {
    /// Presses this with Control and the key. `at`: where the key is written. A button that is switched off does not answer.
    func hotkey(_ key: Hotkey?, at place: Alignment = .bottomTrailing, _ run: @escaping () -> Void) -> some View {
        #if os(macOS)
        modifier(HotkeySpot(key: key, place: place, run: run))
        #else
        self
        #endif
    }

    /// Writes down a key that the button has already.
    func keyHint(_ label: String) -> some View {
        #if os(macOS)
        overlay(alignment: .bottomTrailing) { KeyHint(label: label).offset(x: 6, y: 6) }
        #else
        self
        #endif
    }

    /// Control with Q, W and E for the parts of a segmented control.
    func hotkeys<Item: Hashable>(_ items: [Item], _ pick: @escaping (Item) -> Void) -> some View {
        #if os(macOS)
        overlay {
            HStack(spacing: 0) {
                ForEach(Array(zip(items, Hotkey.row)), id: \.0) { item, key in
                    Color.clear.hotkey(key, at: .bottom) { pick(item) }
                }
            }
            .allowsHitTesting(false)
        }
        #else
        self
        #endif
    }
}

#if os(macOS)
@MainActor @Observable
final class Hotkeys {
    static let shared = Hotkeys()

    /// Control alone is down, and has been for a moment: a quick press shows nothing.
    private(set) var isHeld = false
    /// The cursor stands in a text.
    private(set) var isTyping = false
    /// What works everywhere in the main window; says whether it knew the key.
    @ObservationIgnored var everywhere: (Hotkey) -> Bool = { _ in false }
    @ObservationIgnored private let spots = NSHashTable<Anchor>.weakObjects()
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var showing: Task<Void, Never>?

    /// Lies behind what the key presses, and knows whether that is in the window in front.
    final class Anchor: NSView {
        var key: Hotkey?
        var run: () -> Void = {}
        var isOn = true
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() { if window != nil { Hotkeys.shared.spots.add(self) } else { Hotkeys.shared.spots.remove(self) } }
    }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { e in
            MainActor.assumeIsolated { Hotkeys.shared.take(e) } ? nil : e
        }
        // The release goes to another app if it is there by then.
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Hotkeys.shared.hold(false) }
        }
    }

    private func take(_ e: NSEvent) -> Bool {
        let alone = e.modifierFlags.intersection([.control, .command, .option, .shift]) == .control
        if e.type == .flagsChanged { hold(alone); return false }
        guard alone, let key = Hotkey(rawValue: e.keyCode), let window = front else { return false }
        if key.isForText, Self.isTyping(in: window) { return false }
        if let spot = spots.allObjects.first(where: { $0.key == key && $0.isOn && $0.window === window && !$0.isHiddenOrHasHiddenAncestor }) {
            if !e.isARepeat { spot.run() }
            return true
        }
        guard window.sheetParent == nil, window.attachedSheet == nil, !(window is NSPanel) else { return false }
        return e.isARepeat || everywhere(key)
    }

    private var front: NSWindow? { NSApp.keyWindow }

    private static func isTyping(in window: NSWindow) -> Bool { (window.firstResponder as? NSTextView)?.isEditable ?? false }

    private func hold(_ on: Bool) {
        showing?.cancel()
        guard on else { if isHeld { isHeld = false }; return }
        showing = Task {
            try? await Task.sleep(for: .seconds(0.15))
            guard !Task.isCancelled else { return }
            isTyping = front.map(Self.isTyping) ?? false
            isHeld = true
        }
    }
}

/// The name of a key, seen only while Control is held.
struct KeyHint: View {
    var label: String

    var body: some View {
        if Hotkeys.shared.isHeld {
            Text(verbatim: label)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.paper)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Theme.ink, in: .rect(cornerRadius: 5, style: .continuous))
                .fixedSize()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct HotkeySpot: ViewModifier {
    var key: Hotkey?
    var place: Alignment
    var run: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .background { Spot(key: key, isOn: isEnabled, run: run) }
            .overlay(alignment: place) {
                if let key, isEnabled, !(key.isForText && Hotkeys.shared.isTyping) {
                    KeyHint(label: key.label)
                        // On the corner of a button, but inside the edges of a page.
                        .offset(x: place == .bottomTrailing ? 6 : 0, y: place.vertical == .bottom ? 6 : 0)
                        .padding(.horizontal, place.vertical == .top ? 12 : 0)
                }
            }
    }

    private struct Spot: NSViewRepresentable {
        var key: Hotkey?
        var isOn: Bool
        var run: () -> Void

        func makeNSView(context: Context) -> Hotkeys.Anchor { Hotkeys.Anchor() }
        func updateNSView(_ v: Hotkeys.Anchor, context: Context) { v.key = key; v.isOn = isOn; v.run = run }
    }
}
#endif
