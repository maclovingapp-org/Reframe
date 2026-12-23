import ReframeCore
import SwiftUI

struct AppCommands: Commands {
    @Bindable var workspace: Workspace
    @AppStorage(Preferences.sidebarVisible) private var isSidebarVisible = true
    @AppStorage(Preferences.timelineVisible) private var isTimelineVisible = true
    @AppStorage(Preferences.inspectorVisible) private var isInspectorVisible = true

    private var hasVideo: Bool { workspace.hasReadySelection }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open Video…") { workspace.presentOpenPanel() }
                .keyboardShortcut("o")
            Divider()
            Button("Export…") { workspace.presentExport() }
                .keyboardShortcut("e")
                .disabled(!hasVideo)
            Button("Export All…") { workspace.presentBatchExport() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(workspace.readyItems.count < 2)
            Divider()
            Button("Close Video") { workspace.closeSelected() }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(workspace.selected == nil)
        }

        CommandGroup(after: .undoRedo) {
            Divider()
            Button("Reset Crop") { workspace.editor.resetCrop() }
                .keyboardShortcut("r")
                .disabled(!hasVideo)
            Menu("Aspect Ratio") {
                Button("Freeform") { workspace.editor.setAspect(.freeform) }
                Button("Original") { workspace.editor.setAspect(.original) }
                Divider()
                ForEach(AspectRatioPreset.fixedPresets) { preset in
                    Button(preset.title) { workspace.editor.setAspect(preset) }
                }
            }
            .disabled(!hasVideo)
            Menu("Apply Crop to All Videos") {
                ForEach(Workspace.CropTransfer.allCases) { mode in
                    Button(mode.title) { workspace.editor.applyToOthers(mode, in: workspace) }
                }
            }
            .disabled(workspace.readyItems.count < 2)
        }

        CommandGroup(before: .toolbar) {
            Button("Edit View") { workspace.editor.viewMode = .edit }
                .keyboardShortcut("1")
                .disabled(!hasVideo)
            Button("Result View") { workspace.editor.viewMode = .result }
                .keyboardShortcut("2")
                .disabled(!hasVideo)
            Picker("Grid", selection: $workspace.editor.grid) {
                ForEach(GridStyle.allCases) { Text($0.title).tag($0) }
            }
            Divider()
            Toggle("Videos", isOn: $isSidebarVisible)
                .keyboardShortcut("s", modifiers: [.command, .option])
            Toggle("Timeline", isOn: $isTimelineVisible)
            Toggle("Inspector", isOn: $isInspectorVisible)
                .keyboardShortcut("i", modifiers: [.command, .option])
            Divider()
        }

        CommandMenu("Playback") {
            // Space toggles playback from the canvas; it isn't a menu key equivalent so
            // typing spaces in text fields is never intercepted.
            Button("Play / Pause") { workspace.editor.playback.togglePlayPause() }
                .disabled(!hasVideo)
            Button("Next Frame") { workspace.editor.playback.step(by: 1) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(!hasVideo)
            Button("Previous Frame") { workspace.editor.playback.step(by: -1) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(!hasVideo)
            Divider()
            Button("Go to Beginning", action: workspace.editor.playback.goToStart)
                .disabled(!hasVideo)
            Toggle("Loop", isOn: $workspace.editor.playback.isLooping)
                .keyboardShortcut("l")
        }
    }
}
