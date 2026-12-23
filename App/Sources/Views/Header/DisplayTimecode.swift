import SwiftUI

/// The running time, with leading zeros dimmed. Separate so only this redraws during playback.
struct DisplayTimecode: View {
    let playback: PlaybackController

    var body: some View {
        let code = Format.timecode(playback.currentTime, fps: playback.frameRate)
        let lead = code.prefix { $0 == "0" || $0 == ":" }
        let dim = Text(String(lead)).foregroundStyle(Color.displayText.opacity(0.28))
        let lit = Text(String(code.dropFirst(lead.count)))
        Text("\(dim)\(lit)")
            .font(.displayTime)
            .fixedSize()
            .accessibilityLabel("Current time")
            .accessibilityValue(code)
    }
}
