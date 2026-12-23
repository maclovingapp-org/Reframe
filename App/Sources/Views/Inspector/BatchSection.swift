import SwiftUI

/// Actions for working on every open video at once.
struct BatchSection: View {
    let editor: EditorModel
    @Environment(Workspace.self) private var workspace

    var body: some View {
        InspectorSection(title: "Batch", detail: "\(workspace.items.count) videos") {
            ApplyToAllMenu(editor: editor)
                .buttonStyle(ConsoleButtonStyle(fillsWidth: true))
            Button("Export All…", systemImage: "square.and.arrow.up.on.square", action: workspace.presentBatchExport)
                .buttonStyle(ConsoleButtonStyle(fillsWidth: true))
                .disabled(workspace.readyItems.count < 2)
        }
    }
}
