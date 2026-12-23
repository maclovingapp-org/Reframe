import SwiftUI

/// The row above the canvas: edit or result view, the crop tools, and the grid style.
struct ToolRow: View {
    @Bindable var editor: EditorModel
    @Environment(Workspace.self) private var workspace

    var body: some View {
        HStack(spacing: 8) {
            ConsoleGroup {
                ForEach(ViewMode.allCases) { mode in
                    Button(mode.title, systemImage: mode.symbol) { editor.viewMode = mode }
                        .buttonStyle(ConsoleButtonStyle(isOn: editor.viewMode == mode, minWidth: 84, isGrouped: true))
                        .font(.subheadline)
                        .help(mode == .edit ? "Crop on the full frame (⌘1)" : "Only the part you keep (⌘2)")
                        .accessibilityAddTraits(editor.viewMode == mode ? .isSelected : [])
                }
            }
            ConsoleButton(title: "Swap Portrait and Landscape", symbol: "arrow.trianglehead.2.clockwise.rotate.90", minWidth: 40, action: editor.flipAspect)
                .disabled(editor.item?.aspect.isFreeform != false)
            if workspace.isBatch {
                ApplyToAllMenu(editor: editor)
                    .labelStyle(.iconOnly)
                    .buttonStyle(ConsoleButtonStyle(minWidth: 40))
            }
            Spacer(minLength: 8)
            GridMenu(editor: editor)
        }
        .disabled(!workspace.hasReadySelection)
        .padding(.horizontal, 10)
        .frame(height: Metrics.toolRowHeight)
        .background(Color.toolRow)
    }
}
