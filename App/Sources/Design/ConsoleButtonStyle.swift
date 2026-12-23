import SwiftUI

/// A flat console button: dark fill, lighter on hover, and a colour of its own when it is on.
struct ConsoleButtonStyle: ButtonStyle {
    var isOn = false
    var onColor = Color.controlOn
    var minWidth: CGFloat = 34
    var height: CGFloat = Metrics.controlHeight
    /// Buttons inside a ``ConsoleGroup`` leave their resting fill to the group.
    var isGrouped = false
    var onLabelColor = Color.white
    var fillsWidth = false

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .lineLimit(1)
            .foregroundStyle(isOn ? onLabelColor : .white)
            .padding(.horizontal, 6)
            .frame(minWidth: minWidth, maxWidth: fillsWidth ? .infinity : nil, minHeight: height, maxHeight: height)
            .background(fill(isPressed: configuration.isPressed), in: .rect(cornerRadius: Metrics.controlRadius))
            .contentShape(.rect)
            .opacity(isEnabled ? 1 : 0.35)
            .onHover { isHovered = $0 }
    }

    private func fill(isPressed: Bool) -> Color {
        if isOn { return isPressed ? onColor.opacity(0.75) : onColor }
        guard isEnabled else { return isGrouped ? .clear : .controlFill }
        if isPressed { return .controlOn }
        if isHovered { return .controlHover }
        return isGrouped ? .clear : .controlFill
    }
}
