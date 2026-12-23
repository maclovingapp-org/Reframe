import ReframeCore
import SwiftUI

/// The selected video along a time ruler. Click or drag anywhere on it to move the playhead.
struct TimelinePane: View {
    let editor: EditorModel

    private var duration: Double {
        let length = editor.playback.durationSeconds
        return length > 0 ? length : (editor.item?.info?.duration ?? 0)
    }

    var body: some View {
        GeometryReader { proxy in
            // A little room after the end, so the last frame is easy to reach.
            let scale = TimelineScale(duration: duration * 1.01, width: proxy.size.width)
            VStack(spacing: 0) {
                TimelineRuler(scale: scale, playback: editor.playback, duration: duration)
                    .frame(height: Metrics.rulerHeight)
                if let item = editor.item, item.state == .ready {
                    VideoRegion(item: item)
                        .frame(width: scale.x(for: duration))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 1)
                }
            }
            .overlay(alignment: .topLeading) { Playhead(scale: scale, playback: editor.playback) }
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { editor.playback.scrub(to: scale.seconds(at: $0.location.x)) }
                    .onEnded { _ in editor.playback.endScrubbing() })
            .accessibilityRepresentation { TimelineAccessibility(playback: editor.playback, duration: duration) }
        }
        .clipped()
        .frame(height: Metrics.rulerHeight + Metrics.regionHeight)
        .background(Color.canvasBackground)
        .disabled(editor.playback.engine == nil)
    }
}
