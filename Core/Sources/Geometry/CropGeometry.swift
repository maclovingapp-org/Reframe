import Foundation

/// A crop aspect-ratio constraint.
public enum AspectRatioPreset: Hashable, Sendable, Codable, Identifiable {
    case freeform
    case original
    case ratio(Double, Double)
    case custom(Double, Double)

    public var id: String {
        switch self {
        case .freeform: "freeform"
        case .original: "original"
        case let .ratio(w, h): "ratio-\(w)-\(h)"
        case let .custom(w, h): "custom-\(w)-\(h)"
        }
    }

    /// The fixed ratios offered in the picker, in display order.
    public static let fixedPresets: [AspectRatioPreset] = [
        .ratio(1, 1),
        .ratio(4, 3), .ratio(3, 4),
        .ratio(16, 9), .ratio(9, 16),
        .ratio(3, 2), .ratio(2, 3),
        .ratio(5, 4), .ratio(4, 5),
        .ratio(21, 9), .ratio(9, 21),
        .ratio(2.39, 1), .ratio(1.85, 1),
    ]

    public var title: String {
        switch self {
        case .freeform: "Freeform"
        case .original: "Original"
        case let .ratio(w, h), let .custom(w, h): "\(Self.format(w)):\(Self.format(h))"
        }
    }

    public var isFreeform: Bool { if case .freeform = self { true } else { false } }

    /// Displayed width ÷ height, or `nil` for freeform.
    public func value(originalDisplayAspect: Double) -> Double? {
        switch self {
        case .freeform: nil
        case .original: originalDisplayAspect
        case let .ratio(w, h), let .custom(w, h): h > 0 && w > 0 ? w / h : nil
        }
    }

    static func format(_ v: Double) -> String {
        v.rounded() == v ? String(Int(v)) : String(format: "%g", v)
    }

    /// Maps a custom ratio equal to a built-in preset onto that preset.
    public var canonical: AspectRatioPreset {
        if case let .custom(w, h) = self,
           let match = Self.fixedPresets.first(where: { if case let .ratio(pw, ph) = $0 { abs(pw / ph - w / h) < 0.0005 && (pw == w || pw / ph == w / h) } else { false } }) {
            return match
        }
        return self
    }

    /// Parses user input such as "7:5", "2.35:1", "10x16" or "1.85".
    public static func parse(_ text: String) -> AspectRatioPreset? {
        let separators = CharacterSet(charactersIn: ":x×/ ")
        let parts = text.components(separatedBy: separators).filter { !$0.isEmpty }
        let numbers = parts.compactMap { Double($0.replacingOccurrences(of: ",", with: ".")) }
        guard numbers.count == parts.count else { return nil }
        switch numbers.count {
        case 1 where numbers[0] > 0 && numbers[0].isFinite:
            return .custom(numbers[0], 1)
        case 2 where numbers.allSatisfy({ $0 > 0 && $0.isFinite }):
            let ratio = numbers[0] / numbers[1]
            guard ratio > 0.05 && ratio < 20 else { return nil }
            return .custom(numbers[0], numbers[1])
        default:
            return nil
        }
    }
}

/// The eight resize handles plus the interior.
public enum CropHandle: CaseIterable, Sendable, Hashable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    case interior

    public var movesLeft: Bool { self == .topLeft || self == .left || self == .bottomLeft }
    public var movesRight: Bool { self == .topRight || self == .right || self == .bottomRight }
    public var movesTop: Bool { self == .topLeft || self == .top || self == .topRight }
    public var movesBottom: Bool { self == .bottomLeft || self == .bottom || self == .bottomRight }
    public var isCorner: Bool { (movesLeft || movesRight) && (movesTop || movesBottom) }
    public var isHorizontalEdge: Bool { self == .top || self == .bottom }
    public var isVerticalEdge: Bool { self == .left || self == .right }
}

/// Pure crop-editing math in display (upright) storage-pixel coordinates.
///
/// All operations are deterministic functions of their inputs so that continuous
/// gestures can be recomputed from the gesture's start state (no accumulated drift).
public struct CropGeometry: Sendable, Hashable {
    /// Upright frame size in storage pixels.
    public var bounds: PixelSize
    /// Displayed width of one storage pixel relative to its height (pixel aspect ratio).
    public var pixelAspect: Double
    /// Size granularity. 2 keeps dimensions valid for 4:2:0 video encoders.
    public var sizeAlignment: Int
    public var minimumSize: Int

    public init(bounds: PixelSize, pixelAspect: Double = 1, sizeAlignment: Int = 2, minimumSize: Int = 16) {
        self.bounds = bounds
        self.pixelAspect = pixelAspect > 0 && pixelAspect.isFinite ? pixelAspect : 1
        self.sizeAlignment = max(1, sizeAlignment)
        self.minimumSize = max(sizeAlignment, minimumSize)
    }

    public var fullRect: PixelRect { PixelRect(x: 0, y: 0, width: alignedDown(bounds.width), height: alignedDown(bounds.height)) }

    /// Displayed aspect of the full frame.
    public var displayAspect: Double {
        guard bounds.height > 0 else { return 1 }
        return Double(bounds.width) * pixelAspect / Double(bounds.height)
    }

    /// Displayed aspect of a rect.
    public func displayAspect(of rect: PixelRect) -> Double {
        guard rect.height > 0 else { return 1 }
        return Double(rect.width) * pixelAspect / Double(rect.height)
    }

    func alignedDown(_ v: Int) -> Int { max(sizeAlignment, (v / sizeAlignment) * sizeAlignment) }
    func alignedNearest(_ v: Double) -> Int {
        let a = Double(sizeAlignment)
        return max(sizeAlignment, Int((v / a).rounded()) * sizeAlignment)
    }

    /// Converts a displayed aspect to a storage-pixel width/height ratio.
    func storageRatio(_ displayAspect: Double) -> Double { displayAspect / pixelAspect }

    // MARK: - Normalisation

    /// Clamps and aligns a rectangle so it is valid for this frame.
    public func normalized(_ rect: PixelRect) -> PixelRect {
        let maxW = alignedDown(bounds.width), maxH = alignedDown(bounds.height)
        let minSize = min(minimumSize, maxW, maxH)
        var w = min(max(rect.width, minSize), maxW)
        var h = min(max(rect.height, minSize), maxH)
        w = (w / sizeAlignment) * sizeAlignment
        h = (h / sizeAlignment) * sizeAlignment
        let x = min(max(rect.x, 0), bounds.width - w)
        let y = min(max(rect.y, 0), bounds.height - h)
        return PixelRect(x: x, y: y, width: w, height: h)
    }

    // MARK: - Aspect ratio

    /// The largest rect with the given displayed aspect that fits the frame, centred on
    /// `center` (defaults to the frame centre) and shifted inside the bounds as needed.
    public func fitted(aspect: Double, around center: (Double, Double)? = nil, maxSize: (Double, Double)? = nil) -> PixelRect {
        let ratio = storageRatio(aspect)
        let limitW = Double(maxSize?.0 ?? Double(bounds.width))
        let limitH = Double(maxSize?.1 ?? Double(bounds.height))
        var w = limitW
        var h = w / ratio
        if h > limitH {
            h = limitH
            w = h * ratio
        }
        return place(width: w, height: h, center: center ?? (Double(bounds.width) / 2, Double(bounds.height) / 2), ratio: ratio)
    }

    /// Applies an aspect ratio to an existing crop, keeping its centre and roughly its area.
    public func applying(aspect: Double, to rect: PixelRect) -> PixelRect {
        let ratio = storageRatio(aspect)
        let area = Double(rect.width * rect.height)
        var w = (area * ratio).squareRoot()
        var h = w / ratio
        let scale = min(1, Double(bounds.width) / w, Double(bounds.height) / h)
        w *= scale
        h *= scale
        let center = (Double(rect.x) + Double(rect.width) / 2, Double(rect.y) + Double(rect.height) / 2)
        return place(width: w, height: h, center: center, ratio: ratio)
    }

    /// Rounds a continuous rect of a given ratio to aligned integers inside the bounds.
    func place(width: Double, height: Double, center: (Double, Double), ratio: Double?) -> PixelRect {
        let maxW = alignedDown(bounds.width), maxH = alignedDown(bounds.height)
        var w = min(alignedNearest(width), maxW)
        var h = min(alignedNearest(height), maxH)
        if let ratio {
            // Re-derive the dependent dimension after rounding to minimise aspect error.
            if ratio >= 1 {
                h = min(alignedNearest(Double(w) / ratio), maxH)
            } else {
                w = min(alignedNearest(Double(h) * ratio), maxW)
            }
        }
        let minSize = min(minimumSize, maxW, maxH)
        w = max(w, minSize)
        h = max(h, minSize)
        let x = Int((center.0 - Double(w) / 2).rounded())
        let y = Int((center.1 - Double(h) / 2).rounded())
        return normalized(PixelRect(x: x, y: y, width: w, height: h))
    }

    // MARK: - Interaction

    /// Moves a rect by a delta, keeping it inside the frame.
    public func moved(_ rect: PixelRect, dx: Int, dy: Int) -> PixelRect {
        var r = rect
        r.x = min(max(rect.x + dx, 0), bounds.width - rect.width)
        r.y = min(max(rect.y + dy, 0), bounds.height - rect.height)
        return r
    }

    /// Resizes `start` by dragging `handle` by (dx, dy) storage pixels.
    ///
    /// - Parameters:
    ///   - aspect: Displayed aspect to maintain, or `nil` for freeform.
    ///   - fromCenter: Resize symmetrically around the centre (Option key).
    public func resized(_ start: PixelRect, handle: CropHandle, dx: Double, dy: Double,
                        aspect: Double?, fromCenter: Bool) -> PixelRect {
        if handle == .interior {
            return moved(start, dx: Int(dx.rounded()), dy: Int(dy.rounded()))
        }
        let bw = Double(bounds.width), bh = Double(bounds.height)
        let minSize = Double(min(minimumSize, alignedDown(bounds.width), alignedDown(bounds.height)))
        var left = Double(start.x), right = Double(start.maxX)
        var top = Double(start.y), bottom = Double(start.maxY)
        let cx = (left + right) / 2, cy = (top + bottom) / 2
        let k: Double = fromCenter ? 2 : 1

        // Proposed size from the drag.
        var width = right - left
        var height = bottom - top
        if handle.movesLeft { width -= dx * k }
        if handle.movesRight { width += dx * k }
        if handle.movesTop { height -= dy * k }
        if handle.movesBottom { height += dy * k }

        // Anchor: the fixed point that the rect grows away from.
        let anchorX: Double = fromCenter ? cx : (handle.movesLeft ? right : (handle.movesRight ? left : cx))
        let anchorY: Double = fromCenter ? cy : (handle.movesTop ? bottom : (handle.movesBottom ? top : cy))

        // Maximum extents available from the anchor in each direction.
        func maxWidth() -> Double {
            if fromCenter || (!handle.movesLeft && !handle.movesRight) { return 2 * min(anchorX, bw - anchorX) }
            return handle.movesLeft ? anchorX : bw - anchorX
        }
        func maxHeight() -> Double {
            if fromCenter || (!handle.movesTop && !handle.movesBottom) { return 2 * min(anchorY, bh - anchorY) }
            return handle.movesTop ? anchorY : bh - anchorY
        }

        if let aspect {
            let ratio = storageRatio(aspect)
            if handle.isCorner {
                // Follow whichever dimension the pointer moved further (relative to aspect).
                if width / ratio >= height { height = width / ratio } else { width = height * ratio }
            } else if handle.isVerticalEdge {
                height = width / ratio
            } else {
                width = height * ratio
            }
            // Fit inside available space, preserving the ratio.
            let mw = maxWidth(), mh = maxHeight()
            let scale = min(1, mw / max(width, 1), mh / max(height, 1))
            width *= scale
            height *= scale
            let minScale = max(1, minSize / max(width, 1), minSize / max(height, 1))
            width *= minScale
            height *= minScale
        } else {
            width = min(max(width, minSize), maxWidth())
            height = min(max(height, minSize), maxHeight())
        }

        // Snap to the size alignment, then re-derive edges from the anchor.
        var w = Double(min(alignedNearest(width), alignedDown(Int(maxWidth().rounded(.down)))))
        var h = Double(min(alignedNearest(height), alignedDown(Int(maxHeight().rounded(.down)))))
        if aspect != nil {
            // Keep the rounded result as close to the ratio as alignment allows.
            let ratio = storageRatio(aspect!)
            if handle.isHorizontalEdge {
                w = Double(min(alignedNearest(h * ratio), alignedDown(Int(maxWidth().rounded(.down)))))
            } else {
                h = Double(min(alignedNearest(w / ratio), alignedDown(Int(maxHeight().rounded(.down)))))
            }
        }
        w = max(w, minSize)
        h = max(h, minSize)

        if fromCenter || (!handle.movesLeft && !handle.movesRight) {
            left = anchorX - w / 2
        } else if handle.movesLeft {
            left = anchorX - w
        } else {
            left = anchorX
        }
        if fromCenter || (!handle.movesTop && !handle.movesBottom) {
            top = anchorY - h / 2
        } else if handle.movesTop {
            top = anchorY - h
        } else {
            top = anchorY
        }
        return normalized(PixelRect(x: Int(left.rounded()), y: Int(top.rounded()), width: Int(w), height: Int(h)))
    }
}
