import SwiftUI

/// The coloured block for a video: its name on a pale strip, then its frames with the kept part picked out.
struct VideoRegion: View {
    let item: MediaItem

    var body: some View {
        let color = TrackPalette.color(item.colorIndex)
        VStack(spacing: 0) {
            Text(item.baseName)
                .font(.regionName)
                .foregroundStyle(color.mix(with: .black, by: 0.6))
                .lineLimit(1)
                .padding(.horizontal, 5)
                .frame(maxWidth: .infinity, minHeight: 16, maxHeight: 16, alignment: .leading)
                .background(color.mix(with: .white, by: 0.75))
            FilmstripView(item: item, color: color)
        }
        .background(color)
        .clipShape(.rect(cornerRadius: Metrics.regionRadius))
    }
}
