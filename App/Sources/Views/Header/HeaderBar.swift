import SwiftUI

/// The top bar: the open video, the transport with its display, then undo and export.
struct HeaderBar: View {
    @Bindable var editor: EditorModel
    let isCompact: Bool
    @Environment(Workspace.self) private var workspace

    var body: some View {
        HStack(spacing: 8) {
            VideoTitleMenu()
                .padding(.leading, Metrics.trafficLightsWidth)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                TransportControls(playback: editor.playback)
                HeaderDisplay(editor: editor, isCompact: isCompact)
                ConsoleGroup {
                    ConsoleButton(title: "Overlay Grid", symbol: "grid", help: "Show or hide the grid", isOn: editor.grid != .none && workspace.hasReadySelection,
                                  onColor: .gridPurple, isGrouped: true, action: editor.toggleGrid)
                    ConsoleButton(title: "Reset Crop", symbol: "arrow.counterclockwise", help: "Use the whole frame (⌘R)",
                                  isGrouped: true, action: editor.resetCrop)
                }
            }
            .disabled(!workspace.hasReadySelection)
            .fixedSize()
            HeaderActions()
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.trailing, 12)
        .frame(height: Metrics.headerHeight)
        .background {
            Color.consoleBar
                .gesture(WindowDragGesture())
                .allowsWindowActivationEvents(true)
        }
        .background { TrafficLightAligner() }
    }
}
