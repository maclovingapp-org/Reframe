import SwiftUI

/// One Settings category row: symbol, title and an optional trailing note.
struct SidebarRowLabel<Accessory: View>: View {
    let title: String
    let symbol: String
    var isSelected = false
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .frame(width: Metrics.sidebarIconColumn)
                .foregroundStyle(isSelected ? Color.white : .secondary)
            Text(title)
                .font(.body.weight(isSelected ? .semibold : .regular))
                .lineLimit(1)
            Spacer(minLength: 4)
            accessory
        }
        .padding(.horizontal, 8)
        .frame(minHeight: Metrics.sidebarRowHeight)
    }
}
