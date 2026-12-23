import SwiftUI

/// Copies the selected video's crop to every other open video.
struct ApplyToAllMenu: View {
    let editor: EditorModel
    @Environment(Workspace.self) private var workspace

    var body: some View {
        Menu("Apply Crop to All Videos", systemImage: "document.on.document") {
            ForEach(Workspace.CropTransfer.allCases) { mode in
                Button(mode.title) { editor.applyToOthers(mode, in: workspace) }
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .help("Apply this crop to all open videos")
    }
}
