import SwiftUI

/// A titled block in the inspector, with an optional value beside the title.
struct InspectorSection<Content: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).foregroundStyle(.white).accessibilityAddTraits(.isHeader)
                Spacer()
                if let detail { Text(detail).font(.numericSecondary).foregroundStyle(Color.levelGreen) }
            }
            .font(.body.weight(.semibold))
            content
        }
        .padding(.top, 12)
        .overlay(alignment: .top) { Rectangle().fill(Color.hairline).frame(height: 1) }
    }
}
