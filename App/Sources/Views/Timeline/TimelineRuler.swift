import ReframeCore
import SwiftUI

/// Time ruler over the region: a numbered band, yellow while looping, above a row of ticks.
struct TimelineRuler: View {
    let scale: TimelineScale
    let playback: PlaybackController
    let duration: Double

    private static let bandHeight = 24.0

    var body: some View {
        Canvas { context, size in
            let band = CGRect(x: 0, y: 0, width: scale.x(for: duration), height: Self.bandHeight)
            context.fill(Path(band), with: .color(playback.isLooping ? .rulerYellow : .toolRow))
            let step = scale.majorStep()
            for time in scale.majorTicks() {
                let x = scale.x(for: time)
                context.fill(Path(CGRect(x: x, y: 0, width: 1, height: Self.bandHeight)), with: .color(playback.isLooping ? .black.opacity(0.8) : .white.opacity(0.3)))
                let onBand = playback.isLooping && x < band.maxX
                // Leave out a label that would be cut off at the edge.
                if x + 32 < size.width {
                    context.draw(Text(label(time, step: step)).font(.rulerNumber)
                        .foregroundStyle(onBand ? .black : .white.opacity(0.75)), at: CGPoint(x: x + 5, y: Self.bandHeight / 2), anchor: .leading)
                }
                for minor in 1..<4 {
                    let minorX = scale.x(for: time + step * Double(minor) / 4)
                    context.fill(Path(CGRect(x: minorX, y: size.height - 7, width: 1, height: 7)), with: .color(.white.opacity(0.22)))
                }
            }
        }
        .background(Color.consolePane)
        .accessibilityHidden(true)
    }

    private func label(_ time: Double, step: Double) -> String {
        if step < 1 { return time.formatted(.number.precision(.fractionLength(1))) }
        let total = Int(time.rounded())
        return Duration.seconds(total).formatted(.time(pattern: total >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}
