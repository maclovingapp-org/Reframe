import ReframeCore
import SwiftUI

/// The dark viewing environment: video with the crop overlay (Edit) or only the kept part (Result).
struct VideoCanvasView: View {
    @Bindable var editor: EditorModel
    @FocusState private var focused: Bool

    var body: some View {
        GeometryReader { proxy in
            let layout = layout(for: proxy.size)
            ZStack {
                Color.canvasBackground
                if let item = editor.item, let stream = item.stream {
                    VideoSurface(videoLayer: editor.playback.engine?.videoLayer, layout: layout,
                                 orientation: stream.orientation,
                                 appliesOrientation: editor.playback.engine?.appliesOrientation ?? true)
                        .accessibilityLabel("Video preview")
                    if editor.viewMode == .edit {
                        CropOverlayView(editor: editor, layout: layout, canvasSize: proxy.size)
                    } else {
                        resultOutline(layout)
                    }
                    if editor.playback.isLoading {
                        ProgressView().controlSize(.large).tint(.white)
                    } else if let message = editor.playback.errorMessage {
                        playbackError(message)
                    }
                }
            }
            .clipped()
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            guard editor.viewMode == .edit else { return .ignored }
            let step = press.modifiers.contains(.shift) ? 10 : 1
            switch press.key {
            case .leftArrow: editor.nudge(dx: -step, dy: 0)
            case .rightArrow: editor.nudge(dx: step, dy: 0)
            case .upArrow: editor.nudge(dx: 0, dy: -step)
            default: editor.nudge(dx: 0, dy: step)
            }
            return .handled
        }
        .onKeyPress(.space) {
            editor.playback.togglePlayPause()
            return .handled
        }
        .onTapGesture { focused = true }
    }

    private func layout(for size: CGSize) -> CanvasLayout {
        guard let item = editor.item, let stream = item.stream else { return .zero }
        let insets = EdgeInsetsValue(top: Space.l, leading: Space.l, bottom: Space.l, trailing: Space.l)
        return CanvasLayout(viewSize: size, insets: insets, frame: stream.displaySize, pixelAspect: stream.pixelAspect,
                            crop: item.crop, mode: editor.viewMode == .edit ? .edit : .result)
    }

    private func resultOutline(_ layout: CanvasLayout) -> some View {
        Rectangle()
            .strokeBorder(.white.opacity(0.12), lineWidth: 1)
            .frame(width: layout.clipRect.width, height: layout.clipRect.height)
            .position(x: layout.clipRect.midX, y: layout.clipRect.midY)
            .allowsHitTesting(false)
    }

    private func playbackError(_ message: String) -> some View {
        VStack(spacing: Space.s) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 22))
            Text("Preview unavailable")
                .font(.headline)
            Text(message)
                .font(.body)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .foregroundStyle(.white)
        .padding(Space.xl)
        .frame(maxWidth: 360)
    }
}
