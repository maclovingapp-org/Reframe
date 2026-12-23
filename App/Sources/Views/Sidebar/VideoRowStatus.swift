import ReframeCore
import SwiftUI

/// The end of a video row: shape and length, or progress while it opens or exports.
struct VideoRowStatus: View {
    let item: MediaItem

    var body: some View {
        if item.state == .loading {
            ProgressView().controlSize(.mini).accessibilityLabel("Opening")
        } else {
            switch item.batchState {
            case let .running(progress)?:
                ProgressView(value: max(0, progress.fraction))
                    .progressViewStyle(.circular)
                    .controlSize(.mini)
                    .accessibilityLabel("Exporting")
            case .queued?: detail("Queued", nil)
            case .finished?: detail("Exported", nil)
            case let .failed(message)?: detail("Failed", nil).help(message)
            case .cancelled?, nil: detail(item.aspect.isFreeform ? "Free" : item.aspect.title, Format.duration(item.info?.duration ?? 0))
            }
        }
    }

    private func detail(_ first: String, _ second: String?) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(first)
            if let second { Text(second) }
        }
        .font(.rowDetail)
        .foregroundStyle(.secondary)
        .fixedSize()
    }
}
