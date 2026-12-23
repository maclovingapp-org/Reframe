import SwiftUI

/// Go to start, step, play and loop.
struct TransportControls: View {
    @Bindable var playback: PlaybackController

    var body: some View {
        ConsoleGroup {
            ConsoleButton(title: "Go to Beginning", symbol: "backward.end.fill", isGrouped: true, action: playback.goToStart)
            ConsoleButton(title: "Previous Frame", symbol: "backward.frame.fill", help: "Previous Frame (⌥⌘←)", isGrouped: true) {
                playback.step(by: -1)
            }
            ConsoleButton(title: playback.isPlaying ? "Pause" : "Play", symbol: playback.isPlaying ? "pause.fill" : "play.fill",
                          help: playback.isPlaying ? "Pause (Space)" : "Play (Space)", isOn: playback.isPlaying,
                          onColor: .playGreen, minWidth: 42, isGrouped: true, action: playback.togglePlayPause)
            ConsoleButton(title: "Next Frame", symbol: "forward.frame.fill", help: "Next Frame (⌥⌘→)", isGrouped: true) {
                playback.step(by: 1)
            }
            ConsoleButton(title: "Loop", symbol: "repeat", help: "Loop playback (⌘L)", isOn: playback.isLooping,
                          onColor: .loopYellow, minWidth: 42, isGrouped: true) { playback.isLooping.toggle() }
        }
    }
}
