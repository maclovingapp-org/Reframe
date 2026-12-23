import SwiftUI

/// Shows and hides the panes.
struct BottomBar: View {
    @Environment(Workspace.self) private var workspace
    @AppStorage(Preferences.sidebarVisible) private var isSidebarVisible = true
    @AppStorage(Preferences.timelineVisible) private var isTimelineVisible = true
    @AppStorage(Preferences.inspectorVisible) private var isInspectorVisible = true

    /// The timeline and inspector only appear once a video is open.
    private var isEmpty: Bool { workspace.items.isEmpty }

    var body: some View {
        HStack {
            PaneToggle(title: "Videos", symbol: "film.stack", help: "Show or hide the videos (⌥⌘S)", isOn: $isSidebarVisible)
                .frame(maxWidth: .infinity, alignment: .leading)
            PaneToggle(title: "Timeline", symbol: "timeline.selection", help: "Show or hide the timeline", isOn: $isTimelineVisible)
                .disabled(isEmpty)
            PaneToggle(title: "Inspector", symbol: "slider.horizontal.3", help: "Show or hide the inspector (⌥⌘I)", isOn: $isInspectorVisible)
                .disabled(isEmpty)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .frame(height: Metrics.bottomBarHeight)
        .background(Color.consoleBar)
    }
}
