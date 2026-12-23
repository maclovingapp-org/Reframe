internal import CFFmpeg
import Foundation
import Metal
import VideoToolbox

/// Encoder availability for one output codec.
public struct EncoderAvailability: Sendable, Hashable {
    public var hardware: Bool
    public var software: Bool
    /// The software path is a libavcodec encoder rather than VideoToolbox.
    public var softwareIsLibavcodec: Bool
    public var encoderName: String

    public var isAvailable: Bool { hardware || software }
}

/// Runtime-detected media capabilities of this Mac (never inferred from model names).
public struct HardwareCapabilities: Sendable {
    public var metalDeviceName: String?
    public var hardwareDecode: [String: Bool]
    public var encoders: [VideoCodec: EncoderAvailability]

    public func canEncode(_ codec: VideoCodec) -> Bool { encoders[codec]?.isAvailable ?? false }
    public func hasHardwareEncoder(_ codec: VideoCodec) -> Bool { encoders[codec]?.hardware ?? false }

    /// Detected once per process.
    public static let current: HardwareCapabilities = detect()

    static func detect() -> HardwareCapabilities {
        _ = FFmpegRuntime.configure
        VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_VP9)
        VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_AV1)
        let decodeChecks: [(String, CMVideoCodecType)] = [
            ("H.264", kCMVideoCodecType_H264),
            ("HEVC", kCMVideoCodecType_HEVC),
            ("Apple ProRes", kCMVideoCodecType_AppleProRes422),
            ("AV1", kCMVideoCodecType_AV1),
            ("VP9", kCMVideoCodecType_VP9),
            ("MPEG-2", kCMVideoCodecType_MPEG2Video),
        ]
        var decode: [String: Bool] = [:]
        for (name, type) in decodeChecks { decode[name] = VTIsHardwareDecodeSupported(type) }

        // Enumerate VideoToolbox encoders.
        var vtEncoders: [(CMVideoCodecType, Bool, String)] = []
        var list: CFArray?
        if VTCopyVideoEncoderList(nil, &list) == noErr, let entries = list as? [[String: Any]] {
            for entry in entries {
                guard let type = (entry[kVTVideoEncoderList_CodecType as String] as? NSNumber)?.uint32Value else { continue }
                let hardware = (entry[kVTVideoEncoderList_IsHardwareAccelerated as String] as? Bool) ?? false
                let name = entry[kVTVideoEncoderList_DisplayName as String] as? String ?? ""
                vtEncoders.append((type, hardware, name))
            }
        }
        func vt(_ type: CMVideoCodecType) -> (hardware: Bool, software: Bool, name: String) {
            let matches = vtEncoders.filter { $0.0 == type }
            return (matches.contains { $0.1 }, matches.contains { !$0.1 }, matches.first?.2 ?? "")
        }
        var encoders: [VideoCodec: EncoderAvailability] = [:]
        let h264 = vt(kCMVideoCodecType_H264)
        encoders[.h264] = EncoderAvailability(hardware: h264.hardware, software: h264.software, softwareIsLibavcodec: false, encoderName: h264.name)
        let hevc = vt(kCMVideoCodecType_HEVC)
        encoders[.hevc] = EncoderAvailability(hardware: hevc.hardware, software: hevc.software, softwareIsLibavcodec: false, encoderName: hevc.name)
        let prores = vt(kCMVideoCodecType_AppleProRes422)
        encoders[.proRes] = EncoderAvailability(hardware: prores.hardware, software: prores.software, softwareIsLibavcodec: false, encoderName: prores.name)
        let av1 = vt(kCMVideoCodecType_AV1)
        let svt = avcodec_find_encoder_by_name("libsvtav1") != nil
        encoders[.av1] = EncoderAvailability(hardware: av1.hardware, software: svt, softwareIsLibavcodec: true,
                                             encoderName: av1.hardware ? av1.name : "SVT-AV1")
        let vpx = avcodec_find_encoder_by_name("libvpx-vp9") != nil
        encoders[.vp9] = EncoderAvailability(hardware: false, software: vpx, softwareIsLibavcodec: true, encoderName: "libvpx VP9")
        let theora = avcodec_find_encoder_by_name("libtheora") != nil
        encoders[.theora] = EncoderAvailability(hardware: false, software: theora, softwareIsLibavcodec: true, encoderName: "libtheora")

        return HardwareCapabilities(metalDeviceName: MTLCreateSystemDefaultDevice()?.name, hardwareDecode: decode, encoders: encoders)
    }
}
