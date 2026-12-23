import ReframeCore
import SwiftUI

/// Frames along a region. The part outside the crop is washed with the track colour.
struct FilmstripView: View {
    let item: MediaItem
    let color: Color

    var body: some View {
        Canvas { context, size in
            guard let geometry = item.geometry, !item.filmstrip.isEmpty, size.height > 4, geometry.displayAspect > 0 else { return }
            let aspect = geometry.displayAspect
            let tile = CGSize(width: size.height * aspect, height: size.height)
            let crop = CGRect(x: Double(item.crop.x) / Double(geometry.bounds.width) * tile.width,
                              y: Double(item.crop.y) / Double(geometry.bounds.height) * tile.height,
                              width: Double(item.crop.width) / Double(geometry.bounds.width) * tile.width,
                              height: Double(item.crop.height) / Double(geometry.bounds.height) * tile.height)
            var x = 0.0
            while x < size.width {
                let frame = CGRect(x: x, y: 0, width: tile.width, height: tile.height)
                let position = min((x + tile.width / 2) / size.width, 0.999)
                let index = Int(position * Double(Thumbnailer.filmstripCount))
                // Frames arrive one at a time; until then, leave the plain region colour.
                if index < item.filmstrip.count {
                    context.draw(Image(decorative: item.filmstrip[index], scale: 1), in: frame)
                    var outside = Path(frame)
                    outside.addRect(crop.offsetBy(dx: x, dy: 0))
                    context.fill(outside, with: .color(color.opacity(0.82)), style: FillStyle(eoFill: true))
                }
                x += tile.width
            }
        }
    }
}
