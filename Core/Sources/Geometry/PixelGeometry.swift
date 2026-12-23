import CoreGraphics

/// An integer pixel size.
public struct PixelSize: Hashable, Sendable, Codable, CustomStringConvertible {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public static let zero = PixelSize(width: 0, height: 0)

    public var isEmpty: Bool { width <= 0 || height <= 0 }
    public var cgSize: CGSize { CGSize(width: width, height: height) }
    public var transposed: PixelSize { PixelSize(width: height, height: width) }
    public var description: String { "\(width)×\(height)" }
}

/// An integer pixel rectangle. The origin is the top-left corner; y grows downwards,
/// matching how video frames are stored in memory.
public struct PixelRect: Hashable, Sendable, Codable, CustomStringConvertible {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public init(origin: (Int, Int) = (0, 0), size: PixelSize) {
        self.init(x: origin.0, y: origin.1, width: size.width, height: size.height)
    }

    public var maxX: Int { x + width }
    public var maxY: Int { y + height }
    public var size: PixelSize { PixelSize(width: width, height: height) }
    public var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    public var isEmpty: Bool { width <= 0 || height <= 0 }
    public var description: String { "(\(x), \(y)) \(width)×\(height)" }

    public func contains(_ other: PixelRect) -> Bool {
        other.x >= x && other.y >= y && other.maxX <= maxX && other.maxY <= maxY
    }
}

/// Clockwise rotation that must be applied to stored frames to display them upright.
public enum VideoRotation: Int, Sendable, Codable, CaseIterable {
    case none = 0
    case clockwise90 = 90
    case clockwise180 = 180
    case clockwise270 = 270

    /// Creates a rotation from an arbitrary angle in degrees (clockwise), snapping to
    /// the nearest quarter turn.
    public init(degreesClockwise: Double) {
        var normalized = degreesClockwise.truncatingRemainder(dividingBy: 360)
        if normalized < 0 { normalized += 360 }
        switch Int((normalized / 90).rounded()) % 4 {
        case 1: self = .clockwise90
        case 2: self = .clockwise180
        case 3: self = .clockwise270
        default: self = .none
        }
    }

    public var swapsDimensions: Bool { self == .clockwise90 || self == .clockwise270 }
}

/// Orientation metadata for a video track: display = rotate(mirror(stored)).
public struct VideoOrientation: Hashable, Sendable, Codable {
    public var rotation: VideoRotation
    /// Horizontal mirroring applied to stored frames before rotation.
    public var mirrored: Bool

    public init(rotation: VideoRotation = .none, mirrored: Bool = false) {
        self.rotation = rotation
        self.mirrored = mirrored
    }

    public static let identity = VideoOrientation()
    public var isIdentity: Bool { rotation == .none && !mirrored }

    public func displaySize(forStored stored: PixelSize) -> PixelSize {
        rotation.swapsDimensions ? stored.transposed : stored
    }

    /// Maps a rectangle in display (upright) coordinates to stored-frame coordinates.
    public func storedRect(forDisplay rect: PixelRect, storedSize: PixelSize) -> PixelRect {
        let w = storedSize.width, h = storedSize.height
        var r: PixelRect
        switch rotation {
        case .none:
            r = rect
        case .clockwise90:
            r = PixelRect(x: rect.y, y: h - rect.x - rect.width, width: rect.height, height: rect.width)
        case .clockwise180:
            r = PixelRect(x: w - rect.x - rect.width, y: h - rect.y - rect.height, width: rect.width, height: rect.height)
        case .clockwise270:
            r = PixelRect(x: w - rect.y - rect.height, y: rect.x, width: rect.height, height: rect.width)
        }
        if mirrored {
            r.x = w - r.x - r.width
        }
        return r
    }

    /// The affine map from output (display-oriented crop) coordinates to stored-frame
    /// coordinates, in continuous pixel space (pixel `i` spans `[i, i + 1)`).
    ///
    /// `source = A · output + t`. Used by the GPU crop kernels so preview and export share
    /// exactly the same geometry.
    public func outputToStoredTransform(crop: PixelRect, storedSize: PixelSize) -> AffineMap2D {
        let w = Double(storedSize.width), h = Double(storedSize.height)
        let cx = Double(crop.x), cy = Double(crop.y)
        // display point (u, v) = crop origin + output point.
        // stored-after-unmirror point from display point:
        var map: AffineMap2D
        switch rotation {
        case .none:
            map = AffineMap2D(a: 1, b: 0, c: 0, d: 1, tx: cx, ty: cy)
        case .clockwise90:
            // (u, v) -> (v, H - u)
            map = AffineMap2D(a: 0, b: 1, c: -1, d: 0, tx: cy, ty: h - cx)
        case .clockwise180:
            // (u, v) -> (W - u, H - v)
            map = AffineMap2D(a: -1, b: 0, c: 0, d: -1, tx: w - cx, ty: h - cy)
        case .clockwise270:
            // (u, v) -> (W - v, u)
            map = AffineMap2D(a: 0, b: -1, c: 1, d: 0, tx: w - cy, ty: cx)
        }
        if mirrored {
            // x -> W - x
            map = AffineMap2D(a: -map.a, b: -map.b, c: map.c, d: map.d, tx: w - map.tx, ty: map.ty)
        }
        return map
    }
}

/// A 2D affine map `p' = [a b; c d] · p + t`.
public struct AffineMap2D: Hashable, Sendable {
    public var a, b, c, d, tx, ty: Double

    public init(a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double) {
        self.a = a; self.b = b; self.c = c; self.d = d; self.tx = tx; self.ty = ty
    }

    public func apply(_ x: Double, _ y: Double) -> (Double, Double) {
        (a * x + b * y + tx, c * x + d * y + ty)
    }
}
