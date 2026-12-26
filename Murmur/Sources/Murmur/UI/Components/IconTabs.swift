import SwiftUI

/// Row of icon tabs with a sliding underline. The names stay available to VoiceOver and as tooltips.
struct IconTabs<Item: Identifiable & Equatable>: View {
    var items: [Item]
    @Binding var selection: Item
    var symbol: (Item) -> String
    var title: (Item) -> String
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items) { item in
                let on = selection == item
                Button {
                    withAnimation(Theme.motion) { selection = item }
                } label: {
                    Image(systemName: symbol(item))
                        .symbolVariant(on ? .fill : .none)
                        .font(.system(size: 18, weight: .regular))
                        .foregroundStyle(on ? AnyShapeStyle(Theme.ink) : AnyShapeStyle(.secondary))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .overlay(alignment: .bottom) {
                            if on {
                                Rectangle().fill(Theme.ink).frame(height: 2)
                                    .matchedGeometryEffect(id: "underline", in: ns)
                            }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(title(item))
                .accessibilityLabel(title(item))
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
        .sensoryFeedback(.selection, trigger: selection)
    }
}
