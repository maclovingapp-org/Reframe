import ReframeCore
import SwiftUI

/// The main window: a header with the transport, the panes, and a bar of pane switches.
struct MainWindowView: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.undoManager) private var undoManager
    @State private var isDropTargeted = false
    @State private var isCompact = false

    private var editor: EditorModel { workspace.editor }

    var body: some View {
        @Bindable var workspace = workspace
        VStack(spacing: Metrics.paneGap) {
            HeaderBar(editor: editor, isCompact: isCompact)
            EditorPanes(editor: editor, isDropTargeted: isDropTargeted)
            BottomBar()
        }
        .background(Color.consoleGap)
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .onGeometryChange(for: Bool.self) { $0.size.width < 1180 } action: { isCompact = $0 }
        .dropDestination(for: URL.self) { urls, _ in
            workspace.importFiles(urls)
            return !urls.isEmpty
        } isTargeted: { isDropTargeted = $0 }
        .sheet(isPresented: $workspace.isExportPresented) {
            if let item = workspace.selected, item.state == .ready {
                ExportSheetView(item: item)
            }
        }
        .sheet(isPresented: $workspace.isBatchExportPresented) {
            BatchExportSheet(workspace: workspace)
        }
        .alert(workspace.alert?.title ?? "", isPresented: $workspace.isAlertPresented, presenting: workspace.alert) { _ in
        } message: { Text($0.message) }
        .onChange(of: undoManager, initial: true) { _, manager in editor.undoManager = manager }
    }
}
