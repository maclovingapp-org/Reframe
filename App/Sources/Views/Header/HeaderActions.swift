import SwiftUI

/// Undo, redo and export.
struct HeaderActions: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.undoManager) private var undoManager
    @State private var canUndo = false
    @State private var canRedo = false

    var body: some View {
        HStack(spacing: 8) {
            if !workspace.items.isEmpty {
                HStack(spacing: 0) {
                    ConsoleButton(title: "Undo", symbol: "arrow.uturn.backward.circle", help: "Undo (⌘Z)", isGrouped: true) { undoManager?.undo() }
                        .disabled(!canUndo)
                    ConsoleButton(title: "Redo", symbol: "arrow.uturn.forward.circle", help: "Redo (⇧⌘Z)", isGrouped: true) { undoManager?.redo() }
                        .disabled(!canRedo)
                }
                Button("Export", action: workspace.presentExport)
                    .buttonStyle(ConsoleButtonStyle(isOn: true, onColor: .actionBlue, minWidth: 72))
                    .disabled(!workspace.hasReadySelection)
                    .help("Export the cropped video (⌘E)")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerCheckpoint), perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidUndoChange), perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidRedoChange), perform: refresh)
    }

    /// Reading canUndo/canRedo posts another checkpoint, so ignore re-entrant calls and other windows' managers.
    private func refresh(_ notification: Notification) {
        guard let undoManager, (notification.object as AnyObject?) === undoManager, !UndoRefresh.isRunning else { return }
        UndoRefresh.isRunning = true
        defer { UndoRefresh.isRunning = false }
        canUndo = undoManager.canUndo
        canRedo = undoManager.canRedo
    }
}

private enum UndoRefresh {
    static var isRunning = false
}
