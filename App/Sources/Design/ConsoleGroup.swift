import SwiftUI

/// Related console buttons on one shared dark plate.
struct ConsoleGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 0) { content }
            .background(Color.controlFill, in: .rect(cornerRadius: Metrics.controlRadius))
            .fixedSize()
    }
}
