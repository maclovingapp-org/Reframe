import SwiftUI

/// The overlay grid, shown as a small two-line setting.
struct GridMenu: View {
    @Bindable var editor: EditorModel

    var body: some View {
        Menu {
            Picker("Grid", selection: $editor.grid) {
                ForEach(GridStyle.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            VStack(alignment: .trailing, spacing: 0) {
                Text("Grid").foregroundStyle(.secondary)
                HStack(spacing: 3) {
                    Text(editor.grid.title)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 8)).foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Overlay grid")
        .accessibilityLabel("Grid")
        .accessibilityValue(editor.grid.title)
    }
}
