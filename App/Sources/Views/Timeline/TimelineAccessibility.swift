import SwiftUI

/// How VoiceOver sees the ruler: a slider over the video's length. Separate so the ruler isn't redrawn during playback.
struct TimelineAccessibility: View {
    @Bindable var playback: PlaybackController
    let duration: Double

    var body: some View {
        Slider(value: $playback.position, in: 0...max(duration, 0.001)) { Text("Timeline") }
            .accessibilityValue(Format.timecode(playback.currentTime, fps: playback.frameRate))
    }
}
