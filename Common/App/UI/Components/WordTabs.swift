import SwiftUI

/// The system's segmented control with words, and with a key for every part on the Mac.
struct WordTabs<Item: Identifiable & Hashable>: View {
    var items: [Item]
    @Binding var selection: Item
    var title: (Item) -> String

    var body: some View {
        Picker("Раздел", selection: $selection.animation(Theme.motion)) {
            ForEach(items) { item in
                Text(title(item)).tag(item)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.large)
        .sensoryFeedback(.selection, trigger: selection)
        .hotkeys(items) { i in withAnimation(Theme.motion) { selection = i } }
    }
}
