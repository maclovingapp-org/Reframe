import SwiftUI

/// The open videos, with Add and Export All pinned below.
struct SidebarView: View {
    @Environment(Workspace.self) private var workspace
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            PanelTitle(title: "Videos")
            ScrollView {
                LazyVStack(spacing: 0) {
                    if workspace.items.isEmpty {
                        Text("Videos you open appear here.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.top, 8)
                    }
                    ForEach(workspace.items) { VideoRow(item: $0, isSelected: $0.id == workspace.selectedID) }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .focusable()
            .focusEffectDisabled()
            .focused($isFocused)
            // Clicking a video gives the list the arrow keys.
            .simultaneousGesture(TapGesture().onEnded { isFocused = true })
            .onKeyPress(.upArrow) { workspace.moveSelection(by: -1) ? .handled : .ignored }
            .onKeyPress(.downArrow) { workspace.moveSelection(by: 1) ? .handled : .ignored }
            .onDeleteCommand(perform: workspace.closeSelected)
            HStack(spacing: 8) {
                Button("Add Video", systemImage: "plus", action: workspace.presentOpenPanel)
                    .buttonStyle(ConsoleButtonStyle(fillsWidth: true))
                    .help("Open a video (⌘O)")
                Button("Export All", systemImage: "square.and.arrow.up.on.square", action: workspace.presentBatchExport)
                    .buttonStyle(ConsoleButtonStyle(fillsWidth: true))
                    .disabled(workspace.readyItems.count < 2)
                    .help(workspace.readyItems.count < 2 ? "Open two or more videos to export them together" : "Export every open video (⇧⌘E)")
            }
            .font(.subheadline)
            .padding(8)
            .background(Color.panelFooter)
        }
        .frame(width: Metrics.sidebarWidth)
        .frame(maxHeight: .infinity)
        .background(Color.consolePane)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Videos")
    }
}
