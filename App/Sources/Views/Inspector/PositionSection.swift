import SwiftUI

/// Exact crop position and size in pixels.
struct PositionSection: View {
    @Bindable var editor: EditorModel

    var body: some View {
        InspectorSection(title: "Position & Size", detail: "px") {
            Grid(horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    PixelField(label: "X", name: "X position", value: $editor.cropX)
                    PixelField(label: "Y", name: "Y position", value: $editor.cropY)
                }
                GridRow {
                    PixelField(label: "W", name: "Width", value: $editor.cropWidth)
                    PixelField(label: "H", name: "Height", value: $editor.cropHeight)
                }
            }
            Text("Arrow keys move the crop by 1 px, or 10 px with Shift. Sizes stay even, as video encoders require.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Reset Crop", systemImage: "arrow.counterclockwise", action: editor.resetCrop)
                .buttonStyle(ConsoleButtonStyle(fillsWidth: true))
                .help("Use the whole frame (⌘R)")
        }
    }
}
