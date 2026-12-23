import SwiftUI

/// Shown until a video is opened: what to do, and one button to do it.
struct EmptyStateView: View {
    let isTargeted: Bool
    @Environment(Workspace.self) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: Space.xl) {
            CropFrameIllustration(isActive: isTargeted)
                .frame(width: 176, height: 112)
            VStack(spacing: Space.s) {
                Text("Drop a video to crop it")
                    .font(.title.weight(.semibold))
                Text("Pick any shape or ratio, then export a new file. Your original is never changed.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            Text(isTargeted ? "Release to open." : "MP4, MOV, MKV, WebM, AVI, MXF and most other video formats.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button("Open Video", action: workspace.presentOpenPanel)
                .buttonStyle(ConsoleButtonStyle(isOn: true, onColor: .actionBlue, minWidth: 120, height: 34))
                .keyboardShortcut(.defaultAction)
        }
        .padding(Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(isTargeted ? Color.consoleRow : .consolePane)
        .overlay {
            if isTargeted { Rectangle().strokeBorder(Color.accentColor, lineWidth: 3) }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: isTargeted)
    }
}
