import ReframeCore
import SwiftUI

/// One open video: a coloured tile, its name, then its shape and length.
struct VideoRow: View {
    let item: MediaItem
    let isSelected: Bool
    @Environment(Workspace.self) private var workspace

    var body: some View {
        Button(action: select) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(TrackPalette.color(item.colorIndex), in: .rect(cornerRadius: 4))
                    .accessibilityHidden(true)
                Text(item.name)
                    .font(.body)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                VideoRowStatus(item: item)
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(isSelected ? Color.consoleRow : .clear)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(item.url.path)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .contextMenu {
            Button("Show in Finder", systemImage: "folder", action: reveal)
            Divider()
            Button("Close Video", systemImage: "xmark", role: .destructive, action: close)
        }
    }

    private var symbol: String {
        switch item.batchState {
        case .finished?: "checkmark"
        case .failed?: "exclamationmark"
        default: "film"
        }
    }

    private func select() { workspace.selectedID = item.id }
    private func reveal() { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
    private func close() { workspace.remove(item) }
}
