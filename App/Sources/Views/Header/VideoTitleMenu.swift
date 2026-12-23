import SwiftUI

/// The selected video's name. Opens a menu to switch, add or close videos.
struct VideoTitleMenu: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        @Bindable var workspace = workspace
        if workspace.items.isEmpty {
            Text("Reframe").font(.headline)
        } else {
            Menu {
                Picker("Videos", selection: $workspace.selectedID) {
                    ForEach(workspace.items) { Text($0.name).tag(Optional($0.id)) }
                }
                .pickerStyle(.inline)
                Divider()
                Button("Open Video…", systemImage: "plus", action: workspace.presentOpenPanel)
                Button("Show in Finder", systemImage: "folder", action: workspace.revealSelected)
                Button("Close Video", systemImage: "xmark", action: workspace.closeSelected)
            } label: {
                HStack(spacing: 6) {
                    Text(workspace.selected?.name ?? "Reframe")
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: "chevron.down.circle.fill")
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .contentShape(.rect)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .help(workspace.selected?.url.path ?? "")
        }
    }
}
