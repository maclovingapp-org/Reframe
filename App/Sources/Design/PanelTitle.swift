import SwiftUI

/// The centred title at the top of a side panel.
struct PanelTitle: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: Metrics.toolRowHeight)
            .accessibilityAddTraits(.isHeader)
    }
}
