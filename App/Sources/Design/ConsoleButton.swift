import SwiftUI

/// An icon button for the console, with a tooltip and a spoken name.
struct ConsoleButton: View {
    let title: String
    let symbol: String
    var help: String?
    var isOn = false
    var onColor = Color.controlOn
    var minWidth: CGFloat = 34
    var height: CGFloat = Metrics.controlHeight
    var isGrouped = false
    let action: () -> Void

    var body: some View {
        Button(title, systemImage: symbol, action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(ConsoleButtonStyle(isOn: isOn, onColor: onColor, minWidth: minWidth, height: height, isGrouped: isGrouped))
            .help(help ?? title)
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
