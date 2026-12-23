import SwiftUI

/// Rounded selection and a quiet hover for Settings and panel rows.
struct SidebarRowBackground: ViewModifier {
    let isSelected: Bool
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .background(isSelected ? Color.controlOn : (isHovered ? Color.hoverFill : .clear),
                        in: .rect(cornerRadius: Metrics.sidebarRowRadius))
            .contentShape(.rect)
            .onHover { isHovered = $0 }
    }
}
