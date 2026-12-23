import CoreImage
import CoreVideo
import Metal
import VideoToolbox

/// Describes one crop operation in terms shared by preview and export.
public struct CropOperation: Sendable, Hashable {
    /// Crop rectangle in display (upright) storage-pixel coordinates.
    public var crop: PixelRect
    public var orientation: VideoOrientation
    /// Size of the frames as stored (before orientation is applied).
    public var storedSize: PixelSize

    public init(crop: PixelRect, orientation: VideoOrientation, storedSize: PixelSize) {
        self.crop = crop
        self.orientation = orientation
        self.storedSize = storedSize
    }

    /// Output dimensions before any scaling.
    public var outputSize: PixelSize { crop.size }

    /// The region of the stored frame that is read.
    public var storedRect: PixelRect { orientation.storedRect(forDisplay: crop, storedSize: storedSize) }

    public func validate() throws {
        let display = orientation.displaySize(forStored: storedSize)
        guard !crop.isEmpty, crop.x >= 0, crop.y >= 0, crop.maxX <= display.width, crop.maxY <= display.height else {
            throw MediaEngineError.invalidCrop("\(crop) is outside the \(display) frame.")
        }
    }
}

/// Crops (and orients) frames into destination pixel buffers.
protocol CropProcessor: AnyObject {
    var name: String { get }
    /// Encodes the crop of `source` into `destination`. `completion` runs once the GPU
    /// has finished writing `destination`.
    func process(_ source: CVPixelBuffer, into destination: CVPixelBuffer, operation: CropOperation,
                 completion: @escaping @Sendable (Bool) -> Void) throws
}

/// GPU crop using Metal compute on IOSurface-backed textures (no CPU copies).
final class MetalCropProcessor: CropProcessor {
    let name = "Metal"
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let lumaPipeline: MTLComputePipelineState
    private let chromaPipeline: MTLComputePipelineState
    private let textureCache: CVMetalTextureCache

    private struct Uniforms {
        var abcd: SIMD4<Float>
        var t: SIMD2<Float>
        var sourceChromaFactor: SIMD2<Float>
        var destinationChromaFactor: SIMD2<Float>
    }

    init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) throws {
        guard let device, let queue = device.makeCommandQueue() else {
            throw MediaEngineError.processingFailed("Metal is unavailable")
        }
        self.device = device
        self.queue = queue
        queue.label = "Reframe crop"
        let library = try device.makeDefaultLibrary(bundle: Bundle(for: MetalCropProcessor.self))
        guard let luma = library.makeFunction(name: "cropLuma"), let chroma = library.makeFunction(name: "cropChroma") else {
            throw MediaEngineError.processingFailed("Crop kernels missing")
        }
        lumaPipeline = try device.makeComputePipelineState(function: luma)
        chromaPipeline = try device.makeComputePipelineState(function: chroma)
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache) == kCVReturnSuccess, let cache else {
            throw MediaEngineError.processingFailed("Texture cache")
        }
        textureCache = cache
    }

    private func texture(_ buffer: CVPixelBuffer, plane: Int, format: MTLPixelFormat) throws -> CVMetalTexture {
        let width = CVPixelBufferGetWidthOfPlane(buffer, plane)
        let height = CVPixelBufferGetHeightOfPlane(buffer, plane)
        let attributes = [kCVMetalTextureUsage as String: MTLTextureUsage([.shaderRead, .shaderWrite]).rawValue] as CFDictionary
        var texture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, textureCache, buffer, attributes,
                                                               format, width, height, plane, &texture)
        guard status == kCVReturnSuccess, let texture else {
            throw MediaEngineError.processingFailed("Texture for plane \(plane) (\(status))")
        }
        return texture
    }

    func process(_ source: CVPixelBuffer, into destination: CVPixelBuffer, operation: CropOperation,
                 completion: @escaping @Sendable (Bool) -> Void) throws {
        guard let srcFormat = FrameFormat(pixelFormat: CVPixelBufferGetPixelFormatType(source)),
              let dstFormat = FrameFormat(pixelFormat: CVPixelBufferGetPixelFormatType(destination)) else {
            throw MediaEngineError.processingFailed("Unsupported pixel format for Metal crop")
        }
        let srcY = try texture(source, plane: 0, format: srcFormat.lumaMetalFormat)
        let srcC = try texture(source, plane: 1, format: srcFormat.chromaMetalFormat)
        let dstY = try texture(destination, plane: 0, format: dstFormat.lumaMetalFormat)
        let dstC = try texture(destination, plane: 1, format: dstFormat.chromaMetalFormat)
        guard let sy = CVMetalTextureGetTexture(srcY), let sc = CVMetalTextureGetTexture(srcC),
              let dy = CVMetalTextureGetTexture(dstY), let dc = CVMetalTextureGetTexture(dstC),
              let commandBuffer = queue.makeCommandBuffer(),
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw MediaEngineError.processingFailed("Metal command encoding")
        }

        // The real stored size comes from the buffer (decoders may pad).
        let stored = PixelSize(width: CVPixelBufferGetWidth(source), height: CVPixelBufferGetHeight(source))
        let map = operation.orientation.outputToStoredTransform(crop: operation.crop, storedSize: stored)
        let sf = srcFormat.chromaFactors, df = dstFormat.chromaFactors
        var uniforms = Uniforms(abcd: SIMD4(Float(map.a), Float(map.b), Float(map.c), Float(map.d)),
                                t: SIMD2(Float(map.tx), Float(map.ty)),
                                sourceChromaFactor: SIMD2(Float(sf.0), Float(sf.1)),
                                destinationChromaFactor: SIMD2(Float(df.0), Float(df.1)))

        func dispatch(_ pipeline: MTLComputePipelineState, _ src: MTLTexture, _ dst: MTLTexture) {
            encoder.setComputePipelineState(pipeline)
            encoder.setTexture(src, index: 0)
            encoder.setTexture(dst, index: 1)
            encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            let w = pipeline.threadExecutionWidth
            let h = max(1, pipeline.maxTotalThreadsPerThreadgroup / w)
            encoder.dispatchThreads(MTLSize(width: dst.width, height: dst.height, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        }
        dispatch(lumaPipeline, sy, dy)
        dispatch(chromaPipeline, sc, dc)
        encoder.endEncoding()
        // Keep the CVMetalTextures (and thus the IOSurfaces) alive until the GPU is done.
        let retained = [srcY, srcC, dstY, dstC]
        nonisolated(unsafe) let keepAlive = retained
        commandBuffer.addCompletedHandler { buffer in
            _ = keepAlive
            completion(buffer.status == .completed)
        }
        commandBuffer.commit()
    }

    func flushCache() { CVMetalTextureCacheFlush(textureCache, 0) }
}

/// Core Image crop path: used when Metal kernels are unavailable, and as a benchmark
/// reference. Colour management is disabled so values pass through untouched.
final class CoreImageCropProcessor: CropProcessor {
    let name = "Core Image"
    private let context: CIContext

    init() {
        context = CIContext(options: [
            .workingColorSpace: NSNull(),
            .outputColorSpace: NSNull(),
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: false,
        ])
    }

    func process(_ source: CVPixelBuffer, into destination: CVPixelBuffer, operation: CropOperation,
                 completion: @escaping @Sendable (Bool) -> Void) throws {
        let image = CIImage(cvPixelBuffer: source, options: [.colorSpace: NSNull()])
        let stored = PixelSize(width: CVPixelBufferGetWidth(source), height: CVPixelBufferGetHeight(source))
        // Core Image uses a bottom-left origin; convert the stored rect accordingly.
        let r = operation.orientation.storedRect(forDisplay: operation.crop, storedSize: stored)
        let ciRect = CGRect(x: r.x, y: stored.height - r.maxY, width: r.width, height: r.height)
        var result = image.cropped(to: ciRect).transformed(by: CGAffineTransform(translationX: -ciRect.minX, y: -ciRect.minY))
        result = result.oriented(Self.exifOrientation(operation.orientation))
        result = result.transformed(by: CGAffineTransform(translationX: -result.extent.minX, y: -result.extent.minY))
        context.render(result, to: destination, bounds: CGRect(origin: .zero, size: operation.crop.size.cgSize), colorSpace: nil)
        completion(true)
    }

    static func exifOrientation(_ o: VideoOrientation) -> CGImagePropertyOrientation {
        switch (o.rotation, o.mirrored) {
        case (.none, false): .up
        case (.none, true): .upMirrored
        case (.clockwise90, false): .right
        case (.clockwise90, true): .rightMirrored
        case (.clockwise180, false): .down
        case (.clockwise180, true): .downMirrored
        case (.clockwise270, false): .left
        case (.clockwise270, true): .leftMirrored
        }
    }
}

/// High-quality hardware scaling between pixel buffers (VTPixelTransferSession).
final class PixelScaler {
    private let session: VTPixelTransferSession

    init() throws {
        var created: VTPixelTransferSession?
        guard VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &created) == noErr,
              let created else { throw MediaEngineError.processingFailed("Pixel transfer session") }
        session = created
        VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_ScalingMode, value: kVTScalingMode_Normal)
        VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_DownsamplingMode, value: kVTDownsamplingMode_Average)
    }

    deinit { VTPixelTransferSessionInvalidate(session) }

    func scale(_ source: CVPixelBuffer, into destination: CVPixelBuffer) throws {
        let status = VTPixelTransferSessionTransferImage(session, from: source, to: destination)
        guard status == noErr else { throw MediaEngineError.processingFailed("Scaling (\(status))") }
    }
}
