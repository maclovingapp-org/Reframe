import ReframeCore
import SwiftUI

/// The dark readout in the middle of the header: time, frame rate, crop size and how the source is decoded.
struct HeaderDisplay: View {
    let editor: EditorModel
    let isCompact: Bool

    private var stream: VideoStreamInfo? { editor.item?.stream }

    var body: some View {
        HStack(spacing: 10) {
            DisplayTimecode(playback: editor.playback)
            if !isCompact {
                divider
                Text(stream?.frameRate.formatted(.number.precision(.fractionLength(0...2))) ?? "–")
                    .font(.body.monospacedDigit())
                    .help("Frames per second")
                    .accessibilityLabel("Frame rate")
            }
            divider
            VStack(spacing: 0) {
                Text(editor.item.map { $0.aspect.isFreeform ? "Free" : $0.aspect.title } ?? "–")
                Text(editor.item?.geometry == nil ? "– × –" : "\(editor.crop.width) × \(editor.crop.height)")
            }
            .font(.numericSecondary)
            .frame(minWidth: 72)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Crop")
            if !isCompact {
                divider
                VStack(spacing: 0) {
                    Text("HDR").opacity(stream?.isHDR == true ? 1 : 0.28)
                    Text("HW").opacity(editor.playback.engine?.backend.isHardwareAccelerated == true ? 1 : 0.28)
                }
                .font(.subheadline)
                .help("Lit for an HDR source, and when this Mac decodes it in hardware")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(stream?.isHDR == true ? "HDR" : "SDR") source, \(editor.playback.engine?.backend.isHardwareAccelerated == true ? "hardware" : "software") decoding")
            }
        }
        .foregroundStyle(Color.displayText)
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(Color.displayFill, in: .rect(cornerRadius: Metrics.controlRadius))
    }

    private var divider: some View {
        Rectangle().fill(Color.displayText.opacity(0.14)).frame(width: 1, height: 24)
    }
}
