import SwiftUI

/// A track region with a crop picked out of it, for the empty window.
struct CropFrameIllustration: View {
    let isActive: Bool

    var body: some View {
        Canvas { context, size in
            let frame = CGRect(origin: .zero, size: size)
            let region = Path(roundedRect: frame, cornerRadius: 8)
            context.fill(region, with: .color(TrackPalette.color(0)))
            let inset = isActive ? 0.12 : 0.2
            let crop = CGRect(x: frame.width * inset, y: frame.height * inset,
                              width: frame.width * (1 - 2 * inset), height: frame.height * (1 - 2 * inset))
            context.fill(Path(crop), with: .color(.black.opacity(0.55)))
            var thirds = Path()
            for fraction in [1.0 / 3, 2.0 / 3] {
                thirds.move(to: CGPoint(x: crop.minX + crop.width * fraction, y: crop.minY))
                thirds.addLine(to: CGPoint(x: crop.minX + crop.width * fraction, y: crop.maxY))
                thirds.move(to: CGPoint(x: crop.minX, y: crop.minY + crop.height * fraction))
                thirds.addLine(to: CGPoint(x: crop.maxX, y: crop.minY + crop.height * fraction))
            }
            context.stroke(thirds, with: .color(.white.opacity(0.3)), lineWidth: 1)
            context.stroke(Path(crop), with: .color(.white), lineWidth: 1.5)
            let outline = crop.insetBy(dx: -3, dy: -3)
            for handle in [.topLeft, .topRight, .bottomLeft, .bottomRight] as [CropCorner] {
                context.fill(handle.bracket(in: outline), with: .color(.white))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Corner brackets for the illustration.
private enum CropCorner {
    case topLeft, topRight, bottomLeft, bottomRight

    func bracket(in rect: CGRect) -> Path {
        let length = 14.0, weight = 3.0
        let isLeft = self == .topLeft || self == .bottomLeft, isTop = self == .topLeft || self == .topRight
        var path = Path()
        path.addRect(CGRect(x: isLeft ? rect.minX : rect.maxX - length, y: isTop ? rect.minY : rect.maxY - weight, width: length, height: weight))
        path.addRect(CGRect(x: isLeft ? rect.minX : rect.maxX - weight, y: isTop ? rect.minY : rect.maxY - length, width: weight, height: length))
        return path
    }
}
