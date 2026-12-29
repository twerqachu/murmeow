import SwiftUI

/// The system's segmented control with icons. The names stay available to VoiceOver and as tooltips.
struct IconTabs<Item: Identifiable & Hashable>: View {
    var items: [Item]
    @Binding var selection: Item
    var symbol: (Item) -> String
    var title: (Item) -> String

    var body: some View {
        Picker("Раздел", selection: $selection.animation(Theme.motion)) {
            ForEach(items) { item in
                Image(systemName: symbol(item)).accessibilityLabel(title(item)).help(title(item)).tag(item)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.large)
        .sensoryFeedback(.selection, trigger: selection)
        .hotkeys(items) { i in withAnimation(Theme.motion) { selection = i } }
    }
}
