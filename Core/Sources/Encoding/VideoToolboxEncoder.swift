import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Hardware-first video encoding with `VTCompressionSession`.
final class VideoToolboxEncoder: VideoEncoding {
    private let session: VTCompressionSession
    private let output = Locked<(samples: [EncodedVideoSample], error: OSStatus)>(([], noErr))
    let usesHardware: Bool
    let encoderDescription: String

    init(settings: VideoEncoderSettings) throws {
        let codecType = Self.codecType(settings)
        let available = HardwareCapabilities.current.encoders[settings.codec]
        let wantHardware = settings.hardwarePolicy == .automatic && (available?.hardware ?? false)

        // Fastest requires the hardware encoder when present; other modes merely prefer it.
        var attempts: [[CFString: Any]] = []
        if wantHardware {
            if settings.performance == .fastest {
                attempts.append([kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true])
            }
            attempts.append([kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true])
        } else {
            attempts.append([kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: false])
        }
        if settings.hardwarePolicy == .automatic && !wantHardware {
            attempts.append([:])
        }

        let sourceAttributes = settings.inputFormat.pixelBufferAttributes.merging([
            kCVPixelBufferWidthKey as String: settings.size.width,
            kCVPixelBufferHeightKey as String: settings.size.height,
        ]) { $1 }

        var created: VTCompressionSession?
        var lastStatus: OSStatus = noErr
        for spec in attempts {
            lastStatus = VTCompressionSessionCreate(
                allocator: kCFAllocatorDefault, width: Int32(settings.size.width), height: Int32(settings.size.height),
                codecType: codecType, encoderSpecification: spec as CFDictionary,
                imageBufferAttributes: sourceAttributes as CFDictionary, compressedDataAllocator: nil,
                outputCallback: nil, refcon: nil, compressionSessionOut: &created)
            if lastStatus == noErr, created != nil { break }
        }
        guard let created else {
            throw MediaEngineError.encoderUnavailable("\(settings.codec.displayName) at \(settings.size) (error \(lastStatus))")
        }
        session = created

        let flag = UnsafeMutablePointer<CFTypeRef?>.allocate(capacity: 1)
        flag.initialize(to: nil)
        defer { flag.deinitialize(count: 1); flag.deallocate() }
        VTSessionCopyProperty(created, key: kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder,
                              allocator: kCFAllocatorDefault, valueOut: flag)
        usesHardware = (flag.pointee as? Bool) ?? false
        let profileName: String
        switch settings.codec {
        case .proRes: profileName = Self.proResName(codecType)
        case .hevc: profileName = settings.inputFormat.isHighBitDepth ? "HEVC Main 10" : "HEVC Main"
        case .h264: profileName = "H.264 High"
        case .av1: profileName = "AV1"
        case .vp9: profileName = "VP9"
        case .theora: profileName = "Theora"
        }
        encoderDescription = "\(profileName) · VideoToolbox \(usesHardware ? "hardware" : "software")"
        try configure(settings)
        VTCompressionSessionPrepareToEncodeFrames(created)
    }

    deinit {
        VTCompressionSessionInvalidate(session)
    }

    static func codecType(_ s: VideoEncoderSettings) -> CMVideoCodecType {
        switch s.codec {
        case .h264: return kCMVideoCodecType_H264
        case .hevc: return kCMVideoCodecType_HEVC
        case .av1: return kCMVideoCodecType_AV1
        case .vp9: return kCMVideoCodecType_VP9
        case .theora: return 0 // never VideoToolbox; encoded by libtheora
        case .proRes:
            switch s.quality {
            case .high: return kCMVideoCodecType_AppleProRes422HQ
            case .balanced: return kCMVideoCodecType_AppleProRes422
            case .smaller: return kCMVideoCodecType_AppleProRes422LT
            }
        }
    }

    static func proResName(_ type: CMVideoCodecType) -> String {
        switch type {
        case kCMVideoCodecType_AppleProRes422HQ: "ProRes 422 HQ"
        case kCMVideoCodecType_AppleProRes422LT: "ProRes 422 LT"
        default: "ProRes 422"
        }
    }

    private func set(_ key: CFString, _ value: Any) {
        VTSessionSetProperty(session, key: key, value: value as CFTypeRef)
    }

    private func configure(_ s: VideoEncoderSettings) throws {
        set(kVTCompressionPropertyKey_RealTime, kCFBooleanFalse!)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, s.frameRate as NSNumber)

        switch s.codec {
        case .h264, .hevc, .av1:
            if s.codec == .h264 {
                set(kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_High_AutoLevel)
                set(kVTCompressionPropertyKey_H264EntropyMode, kVTH264EntropyMode_CABAC)
            } else if s.codec == .hevc {
                set(kVTCompressionPropertyKey_ProfileLevel,
                    s.inputFormat.isHighBitDepth ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel)
            }
            set(kVTCompressionPropertyKey_AllowFrameReordering, (s.performance != .fastest) as NSNumber)
            set(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, s.keyframeInterval as NSNumber)
            if let mbps = s.bitrateMbps, mbps > 0 {
                set(kVTCompressionPropertyKey_AverageBitRate, Int(mbps * 1_000_000) as NSNumber)
            } else {
                set(kVTCompressionPropertyKey_Quality, Self.qualityValue(s.codec, s.quality) as NSNumber)
            }
            if s.performance == .fastest {
                set(kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, kCFBooleanTrue!)
                set(kVTCompressionPropertyKey_MaximizePowerEfficiency, kCFBooleanFalse!)
            } else if s.performance == .highestQuality {
                set(kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, kCFBooleanFalse!)
            }
        case .proRes, .vp9, .theora:
            break
        }

        // Colour description: carry the source values so players interpret pixels identically.
        if let p = CVColorPrimariesGetStringForIntegerCodePoint(Int32(s.color.primaries)) {
            set(kVTCompressionPropertyKey_ColorPrimaries, p.takeUnretainedValue())
        }
        if let t = CVTransferFunctionGetStringForIntegerCodePoint(Int32(s.color.transfer)) {
            set(kVTCompressionPropertyKey_TransferFunction, t.takeUnretainedValue())
        }
        if let m = CVYCbCrMatrixGetStringForIntegerCodePoint(Int32(s.color.matrix)) {
            set(kVTCompressionPropertyKey_YCbCrMatrix, m.takeUnretainedValue())
        }
        if let hdr = s.hdr, s.inputFormat.isHighBitDepth {
            if let mdcv = hdr.masteringDisplayData { set(kVTCompressionPropertyKey_MasteringDisplayColorVolume, mdcv as NSData) }
            if let clli = hdr.contentLightLevelData { set(kVTCompressionPropertyKey_ContentLightLevelInfo, clli as NSData) }
        }
        if abs(s.pixelAspect - 1) > 0.001 {
            let precision = 10_000.0
            set(kVTCompressionPropertyKey_PixelAspectRatio, [
                kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing: Int((s.pixelAspect * precision).rounded()),
                kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing: Int(precision),
            ] as NSDictionary)
        }
    }

    /// VideoToolbox constant-quality values (Apple silicon), tuned per codec efficiency.
    static func qualityValue(_ codec: VideoCodec, _ quality: ExportQuality) -> Double {
        switch (codec, quality) {
        case (.h264, .high): 0.80
        case (.h264, .balanced): 0.65
        case (.h264, .smaller): 0.50
        case (_, .high): 0.75
        case (_, .balanced): 0.60
        case (_, .smaller): 0.45
        }
    }

    var pixelBufferPool: CVPixelBufferPool? { VTCompressionSessionGetPixelBufferPool(session) }

    func encode(_ buffer: CVPixelBuffer, pts: CMTime, duration: CMTime) throws {
        try throwIfFailed()
        let output = self.output
        let status = VTCompressionSessionEncodeFrame(session, imageBuffer: buffer, presentationTimeStamp: pts,
                                                     duration: duration, frameProperties: nil, infoFlagsOut: nil) {
            status, _, sample in
            guard status == noErr else {
                output.withLock { $0.error = status }
                return
            }
            guard let sample, CMSampleBufferDataIsReady(sample) else { return }
            var keyframe = true
            if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]],
               let first = attachments.first {
                keyframe = !((first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false)
            }
            let encoded = EncodedVideoSample(sampleBuffer: sample, data: nil,
                                             pts: CMSampleBufferGetPresentationTimeStamp(sample),
                                             dts: CMSampleBufferGetDecodeTimeStamp(sample),
                                             duration: CMSampleBufferGetDuration(sample), isKeyframe: keyframe)
            output.withLock { $0.samples.append(encoded) }
        }
        guard status == noErr else { throw MediaEngineError.encoderFailed("VideoToolbox error \(status)") }
    }

    func finish() throws {
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        try throwIfFailed()
    }

    func takeOutput() throws -> [EncodedVideoSample] {
        try throwIfFailed()
        return output.withLock { state in
            defer { state.samples.removeAll() }
            return state.samples
        }
    }

    private func throwIfFailed() throws {
        let error = output.withLock { $0.error }
        if error != noErr { throw MediaEngineError.encoderFailed("VideoToolbox error \(error)") }
    }
}
