import SwiftUI

/// Everything between the header and the bottom bar: videos, the canvas with its timeline, and the inspector.
struct EditorPanes: View {
    let editor: EditorModel
    let isDropTargeted: Bool
    @Environment(Workspace.self) private var workspace
    @AppStorage(Preferences.sidebarVisible) private var isSidebarVisible = true
    @AppStorage(Preferences.timelineVisible) private var isTimelineVisible = true
    @AppStorage(Preferences.inspectorVisible) private var isInspectorVisible = true

    var body: some View {
        HStack(spacing: Metrics.paneGap) {
            if isSidebarVisible { SidebarView() }
            if workspace.items.isEmpty {
                EmptyStateView(isTargeted: isDropTargeted)
            } else {
                VStack(spacing: Metrics.paneGap) {
                    ToolRow(editor: editor)
                    VideoCanvasView(editor: editor)
                        .overlay {
                            if isDropTargeted {
                                Rectangle().strokeBorder(Color.actionBlue, lineWidth: 3).allowsHitTesting(false)
                            }
                        }
                    if isTimelineVisible { TimelinePane(editor: editor) }
                }
                if isInspectorVisible { InspectorView(editor: editor) }
            }
        }
    }
}
