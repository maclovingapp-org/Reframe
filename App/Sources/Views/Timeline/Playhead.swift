import ReframeCore
import SwiftUI

/// The playhead line and its handle. Separate so only this moves during playback.
struct Playhead: View {
    let scale: TimelineScale
    let playback: PlaybackController

    var body: some View {
        VStack(spacing: 0) {
            UnevenRoundedRectangle(topLeadingRadius: 3, bottomLeadingRadius: 7, bottomTrailingRadius: 7, topTrailingRadius: 3)
                .fill(Color(white: 0.45))
                .stroke(Color.playheadGray, lineWidth: 1)
                .frame(width: 13, height: 20)
                .padding(.top, 25)
            Rectangle().fill(Color.playheadGray).frame(width: 1)
        }
        .frame(width: 13)
        .offset(x: scale.x(for: playback.currentSeconds) - 6.5)
        .opacity(playback.engine == nil ? 0 : 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
