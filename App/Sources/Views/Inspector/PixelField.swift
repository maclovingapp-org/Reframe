import SwiftUI

/// A labelled number field for pixel values, styled like the header display.
struct PixelField: View {
    let label: String
    let name: String
    @Binding var value: Int

    var body: some View {
        HStack(spacing: 6) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 14)
                .accessibilityHidden(true)
            TextField(name, value: $value, format: .number.grouping(.never))
                .textFieldStyle(.plain)
                .font(.numeric)
                .foregroundStyle(Color.displayText)
                .multilineTextAlignment(.trailing)
                .labelsHidden()
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(Color.displayFill, in: .rect(cornerRadius: Metrics.controlRadius))
                .accessibilityLabel(name)
                .help("\(name) in pixels")
        }
    }
}
