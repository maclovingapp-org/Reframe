import SwiftUI

/// Crop controls: mode, ratio, exact position and size, batch actions, and source details.
struct InspectorView: View {
    let editor: EditorModel
    @Environment(Workspace.self) private var workspace

    var body: some View {
        VStack(spacing: 0) {
            PanelTitle(title: "Inspector")
            if let item = editor.item, item.state == .ready {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        CropSection(editor: editor, item: item)
                        PositionSection(editor: editor)
                        if workspace.isBatch { BatchSection(editor: editor) }
                        SourceSection(editor: editor, item: item)
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 16)
                }
                .scrollBounceBehavior(.basedOnSize)
            } else {
                ContentUnavailableView(editor.item == nil ? "No Video" : "Opening Video", systemImage: "crop")
                    .frame(maxHeight: .infinity)
            }
        }
        .frame(width: Metrics.inspectorWidth)
        .frame(maxHeight: .infinity)
        .background(Color.consolePane)
    }
}
