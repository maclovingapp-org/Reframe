import CoreGraphics

/// Whether the canvas shows the full frame with the crop overlaid, or only the crop.
public enum CanvasMode: Sendable {
    case edit, result
}

/// Maps between storage pixels (display-oriented) and view points. The video layer and
/// the crop overlay are both positioned from this one value, so they always agree, and
/// the crop itself never depends on the layout.
public struct CanvasLayout: Equatable, Sendable {
    /// Where the full (display-oriented) video frame is drawn, in view points.
    public var videoRect: CGRect
    /// The visible region: the whole canvas in Edit mode, the crop in Result mode.
    public var clipRect: CGRect
    public var scaleX: CGFloat
    public var scaleY: CGFloat

    public static let zero = CanvasLayout(videoRect: .zero, clipRect: .zero, scaleX: 1, scaleY: 1)

    public init(videoRect: CGRect, clipRect: CGRect, scaleX: CGFloat, scaleY: CGFloat) {
        self.videoRect = videoRect
        self.clipRect = clipRect
        self.scaleX = scaleX
        self.scaleY = scaleY
    }

    public init(viewSize: CGSize, insets: EdgeInsetsValue, frame: PixelSize, pixelAspect: Double, crop: PixelRect, mode: CanvasMode) {
        let available = CGRect(x: insets.leading, y: insets.top,
                               width: max(1, viewSize.width - insets.leading - insets.trailing),
                               height: max(1, viewSize.height - insets.top - insets.bottom))
        guard !frame.isEmpty else {
            self = .zero
            return
        }
        let par = CGFloat(pixelAspect)
        switch mode {
        case .edit:
            let fitted = Self.aspectFit(CGSize(width: CGFloat(frame.width) * par, height: CGFloat(frame.height)), in: available)
            videoRect = fitted
            clipRect = CGRect(origin: .zero, size: viewSize)
            scaleX = fitted.width / CGFloat(frame.width)
            scaleY = fitted.height / CGFloat(frame.height)
        case .result:
            let cropSize = CGSize(width: CGFloat(max(crop.width, 1)) * par, height: CGFloat(max(crop.height, 1)))
            let fitted = Self.aspectFit(cropSize, in: available)
            scaleX = fitted.width / CGFloat(max(crop.width, 1))
            scaleY = fitted.height / CGFloat(max(crop.height, 1))
            videoRect = CGRect(x: fitted.minX - CGFloat(crop.x) * scaleX, y: fitted.minY - CGFloat(crop.y) * scaleY,
                               width: CGFloat(frame.width) * scaleX, height: CGFloat(frame.height) * scaleY)
            clipRect = fitted
        }
    }

    public static func aspectFit(_ size: CGSize, in rect: CGRect) -> CGRect {
        let scale = min(rect.width / size.width, rect.height / size.height)
        let w = size.width * scale, h = size.height * scale
        // Pixel-align for crisp edges.
        return CGRect(x: (rect.midX - w / 2).rounded(), y: (rect.midY - h / 2).rounded(), width: w.rounded(), height: h.rounded())
    }

    public func viewRect(for r: PixelRect) -> CGRect {
        CGRect(x: videoRect.minX + CGFloat(r.x) * scaleX, y: videoRect.minY + CGFloat(r.y) * scaleY,
               width: CGFloat(r.width) * scaleX, height: CGFloat(r.height) * scaleY)
    }

    /// Converts a drag translation in points to storage pixels.
    public func pixels(_ translation: CGSize) -> (Double, Double) {
        (Double(translation.width / max(scaleX, 0.0001)), Double(translation.height / max(scaleY, 0.0001)))
    }
}

public struct EdgeInsetsValue: Equatable, Sendable {
    public var top: CGFloat
    public var leading: CGFloat
    public var bottom: CGFloat
    public var trailing: CGFloat

    public init(top: CGFloat, leading: CGFloat, bottom: CGFloat, trailing: CGFloat) {
        self.top = top
        self.leading = leading
        self.bottom = bottom
        self.trailing = trailing
    }
}
