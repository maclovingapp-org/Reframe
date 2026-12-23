import ReframeCore
import SwiftUI

/// One video in the batch export list.
struct BatchRow: View {
    let item: MediaItem
    var outputFormat: String?

    var body: some View {
        HStack(spacing: Space.s) {
            thumbnail
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(item.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                status
            }
        }
        .padding(.vertical, Space.xxs)
        .accessibilityElement(children: .combine)
    }

    private var thumbnail: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Radius.small).fill(Color.displayFill)
            if let image = item.thumbnail {
                Image(decorative: image, scale: 2).resizable().scaledToFit()
            } else if item.state == .loading {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "film").foregroundStyle(.secondary)
            }
        }
        .frame(width: 56, height: 36)
        .clipShape(.rect(cornerRadius: Radius.small))
    }

    private var detail: String {
        guard let info = item.info, let stream = item.stream else { return item.state == .loading ? "Opening…" : "" }
        let parts = [info.formatDisplayName, stream.displaySize.description]
        let source = parts.joined(separator: " · ")
        return outputFormat.map { "\(source) → \($0)" } ?? source
    }

    @ViewBuilder
    private var status: some View {
        switch item.batchState {
        case .none, .queued?:
            if item.batchState != nil { Text("Queued").font(.subheadline).foregroundStyle(.secondary) }
        case let .running(progress)?:
            ProgressView(value: max(0, progress.fraction)).controlSize(.mini)
        case .finished?:
            Label("Exported", systemImage: "checkmark.circle.fill").font(.subheadline).foregroundStyle(.green)
        case let .failed(message)?:
            Label("Failed", systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(.red).help(message)
        case .cancelled?:
            Text("Cancelled").font(.subheadline).foregroundStyle(.secondary)
        }
    }
}
