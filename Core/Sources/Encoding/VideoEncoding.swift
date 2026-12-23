import CoreMedia
import CoreVideo
import Foundation

/// One compressed video access unit.
struct EncodedVideoSample: @unchecked Sendable {
    /// VideoToolbox output (length-prefixed for H.264/HEVC, with its format description).
    var sampleBuffer: CMSampleBuffer?
    /// libavcodec output.
    var data: Data?
    var pts: CMTime
    var dts: CMTime
    var duration: CMTime
    var isKeyframe: Bool

    /// The raw access unit bytes, whatever the source.
    func payload() throws -> Data {
        if let data { return data }
        guard let sampleBuffer, let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return Data() }
        let length = CMBlockBufferGetDataLength(block)
        var out = Data(count: length)
        let status = out.withUnsafeMutableBytes { raw in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
        }
        guard status == noErr else { throw MediaEngineError.encoderFailed("Reading encoded data (\(status))") }
        return out
    }
}

/// Settings shared by all video encoders.
struct VideoEncoderSettings {
    var codec: VideoCodec
    var size: PixelSize
    var inputFormat: FrameFormat
    var quality: ExportQuality
    var performance: PerformanceMode
    var hardwarePolicy: HardwareEncodingPolicy
    var bitrateMbps: Double?
    var frameRate: Double
    var color: ColorDescription
    var hdr: HDRMetadata?
    var pixelAspect: Double
    var keyframeInterval: Double = 2

    /// Output pixel format each codec is fed, given the source characteristics.
    static func inputFormat(for codec: VideoCodec, source: VideoStreamInfo, preserveHDR: Bool) -> FrameFormat {
        let highDepth = source.bitDepth > 8 || (preserveHDR && source.isHDR)
        switch codec {
        case .h264, .theora:
            return FrameFormat(bitDepth: 8, chroma: .yuv420, fullRange: source.color.fullRange)
        case .hevc, .av1, .vp9:
            return FrameFormat(bitDepth: highDepth ? 10 : 8, chroma: .yuv420, fullRange: source.color.fullRange)
        case .proRes:
            return FrameFormat(bitDepth: 10, chroma: .yuv422, fullRange: false)
        }
    }
}

/// Common interface over VideoToolbox and libavcodec encoders.
protocol VideoEncoding: AnyObject {
    var encoderDescription: String { get }
    var usesHardware: Bool { get }
    /// A pool producing buffers the encoder consumes without copying, if available.
    var pixelBufferPool: CVPixelBufferPool? { get }
    func encode(_ buffer: CVPixelBuffer, pts: CMTime, duration: CMTime) throws
    func finish() throws
    func takeOutput() throws -> [EncodedVideoSample]
}
