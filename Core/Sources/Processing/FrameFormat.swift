import CoreVideo
import CoreMedia
import Metal

/// The internal frame representation shared by every decoder: bi-planar Y′CbCr in an
/// IOSurface-backed `CVPixelBuffer`. 8-bit formats use one byte per sample; 10-bit
/// formats use 16-bit MSB-aligned samples (P010-style).
public struct FrameFormat: Hashable, Sendable, CustomStringConvertible {
    public var bitDepth: Int          // 8 or 10
    public var chroma: ChromaSubsampling // .yuv420, .yuv422, .yuv444
    public var fullRange: Bool

    public init(bitDepth: Int, chroma: ChromaSubsampling, fullRange: Bool) {
        self.bitDepth = bitDepth > 8 ? 10 : 8
        self.chroma = chroma == .other ? .yuv420 : chroma
        self.fullRange = fullRange
    }

    public static let nv12 = FrameFormat(bitDepth: 8, chroma: .yuv420, fullRange: false)

    public var isHighBitDepth: Bool { bitDepth > 8 }

    public var pixelFormat: OSType {
        switch (chroma, isHighBitDepth, fullRange) {
        case (.yuv420, false, false): kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        case (.yuv420, false, true): kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        case (.yuv420, true, false): kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        case (.yuv420, true, true): kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        case (.yuv422, false, false): kCVPixelFormatType_422YpCbCr8BiPlanarVideoRange
        case (.yuv422, false, true): kCVPixelFormatType_422YpCbCr8BiPlanarFullRange
        case (.yuv422, true, false): kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
        case (.yuv422, true, true): kCVPixelFormatType_422YpCbCr10BiPlanarFullRange
        case (_, false, false): kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange
        case (_, false, true): kCVPixelFormatType_444YpCbCr8BiPlanarFullRange
        case (_, true, false): kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange
        case (_, true, true): kCVPixelFormatType_444YpCbCr10BiPlanarFullRange
        }
    }

    /// Chroma subsampling factors (horizontal, vertical).
    public var chromaFactors: (Int, Int) {
        switch chroma {
        case .yuv420: (2, 2)
        case .yuv422: (2, 1)
        default: (1, 1)
        }
    }

    public var lumaMetalFormat: MTLPixelFormat { isHighBitDepth ? .r16Unorm : .r8Unorm }
    public var chromaMetalFormat: MTLPixelFormat { isHighBitDepth ? .rg16Unorm : .rg8Unorm }

    public var description: String {
        "\(chroma.rawValue) \(bitDepth)-bit \(fullRange ? "full" : "video") range"
    }

    /// Recognises the bi-planar formats this pipeline handles.
    public init?(pixelFormat: OSType) {
        switch pixelFormat {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange: self.init(bitDepth: 8, chroma: .yuv420, fullRange: false)
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: self.init(bitDepth: 8, chroma: .yuv420, fullRange: true)
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange: self.init(bitDepth: 10, chroma: .yuv420, fullRange: false)
        case kCVPixelFormatType_420YpCbCr10BiPlanarFullRange: self.init(bitDepth: 10, chroma: .yuv420, fullRange: true)
        case kCVPixelFormatType_422YpCbCr8BiPlanarVideoRange: self.init(bitDepth: 8, chroma: .yuv422, fullRange: false)
        case kCVPixelFormatType_422YpCbCr8BiPlanarFullRange: self.init(bitDepth: 8, chroma: .yuv422, fullRange: true)
        case kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange: self.init(bitDepth: 10, chroma: .yuv422, fullRange: false)
        case kCVPixelFormatType_422YpCbCr10BiPlanarFullRange: self.init(bitDepth: 10, chroma: .yuv422, fullRange: true)
        case kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange: self.init(bitDepth: 8, chroma: .yuv444, fullRange: false)
        case kCVPixelFormatType_444YpCbCr8BiPlanarFullRange: self.init(bitDepth: 8, chroma: .yuv444, fullRange: true)
        case kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange: self.init(bitDepth: 10, chroma: .yuv444, fullRange: false)
        case kCVPixelFormatType_444YpCbCr10BiPlanarFullRange: self.init(bitDepth: 10, chroma: .yuv444, fullRange: true)
        default: return nil
        }
    }

    /// Pixel buffer attributes requesting this format, IOSurface-backed and Metal-compatible.
    public var pixelBufferAttributes: [String: Any] {
        [
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
    }
}

/// A decoded frame in presentation order.
public struct DecodedFrame: @unchecked Sendable {
    public let pixelBuffer: CVPixelBuffer
    public let pts: CMTime

    public init(pixelBuffer: CVPixelBuffer, pts: CMTime) {
        self.pixelBuffer = pixelBuffer
        self.pts = pts
    }
}

/// A reusable pool of IOSurface-backed pixel buffers of one size and format.
final class PixelBufferPool {
    let size: PixelSize
    let format: FrameFormat
    private let pool: CVPixelBufferPool

    init(size: PixelSize, format: FrameFormat, minimumBufferCount: Int = 3) throws {
        self.size = size
        self.format = format
        var attributes = format.pixelBufferAttributes
        attributes[kCVPixelBufferWidthKey as String] = size.width
        attributes[kCVPixelBufferHeightKey as String] = size.height
        let poolAttributes: [String: Any] = [kCVPixelBufferPoolMinimumBufferCountKey as String: minimumBufferCount]
        var created: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttributes as CFDictionary, attributes as CFDictionary, &created)
        guard status == kCVReturnSuccess, let created else { throw MediaEngineError.resourceAllocation("pixel buffer pool (\(status))") }
        pool = created
    }

    func makeBuffer() throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        guard status == kCVReturnSuccess, let buffer else { throw MediaEngineError.resourceAllocation("pixel buffer (\(status))") }
        return buffer
    }
}

enum ColorAttachments {
    /// Tags a pixel buffer with colour information so displays and encoders interpret it correctly.
    static func apply(_ color: ColorDescription, to buffer: CVPixelBuffer) {
        // Drop any derived colour space so it can't contradict the explicit tags.
        CVBufferRemoveAttachment(buffer, kCVImageBufferCGColorSpaceKey)
        if let p = CVColorPrimariesGetStringForIntegerCodePoint(Int32(color.primaries)) {
            CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, p.takeUnretainedValue(), .shouldPropagate)
        }
        if let t = CVTransferFunctionGetStringForIntegerCodePoint(Int32(color.transfer)) {
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, t.takeUnretainedValue(), .shouldPropagate)
        }
        if let m = CVYCbCrMatrixGetStringForIntegerCodePoint(Int32(color.matrix)) {
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, m.takeUnretainedValue(), .shouldPropagate)
        }
    }
}
