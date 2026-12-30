import SwiftUI

/// The keys that work together with Control on the Mac. While it is held, each is written on what it does.
/// Known by their place on the keyboard: under the Russian layout they are the same keys.
enum Hotkey: UInt16 {
    case one = 18, two = 19, three = 20, four = 21
    case q = 12, w = 13, e = 14, t = 17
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
        case .t: "⌃T"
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
    var isForText: Bool { [.e, .t, .n, .f, .p].contains(self) }

    /// For the parts of a switch, from the left. R records.
    static let row: [Hotkey] = [.q, .w, .e, .t]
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

    /// Control with Q, W, E and T for the parts of a segmented control.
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
