import SwiftUI

/// A bottom-bar switch for one pane: light with a dark icon while the pane is showing.
struct PaneToggle: View {
    let title: String
    let symbol: String
    let help: String
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var isEnabled

    private var isShowing: Bool { isOn && isEnabled }

    var body: some View {
        Button(title, systemImage: symbol) { isOn.toggle() }
            .labelStyle(.iconOnly)
            .buttonStyle(ConsoleButtonStyle(isOn: isShowing, onColor: .paneOn, minWidth: 42, isGrouped: true, onLabelColor: .black))
            .help(help)
            .accessibilityAddTraits(isShowing ? .isSelected : [])
    }
}
