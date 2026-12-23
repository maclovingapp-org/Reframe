internal import CFFmpeg
import Foundation
import CoreMedia
import VideoToolbox

/// Decodes compressed video packets into frames in presentation order.
protocol VideoDecoding: AnyObject {
    var backend: DecodeBackend { get }
    /// Submits one packet; returns any frames that are now ready, in presentation order.
    func decode(_ packet: FFPacket) throws -> [DecodedFrame]
    /// Flushes delayed frames at end of stream.
    func drain() throws -> [DecodedFrame]
    /// Discards all state (after a seek).
    func reset()
}

/// Hardware decoding of FFmpeg-demuxed packets through `VTDecompressionSession`.
///
/// Handles avcC/hvcC configuration records, Annex B → length-prefixed conversion,
/// AV1 (av1C) and VP9 (vpcC) configuration, and reorders decode-order output into
/// presentation order.
final class VideoToolboxDecoder: VideoDecoding {
    let backend = DecodeBackend.ffmpegVideoToolbox

    private let codecID: AVCodecID
    private let timeBase: AVRational
    private let outputFormat: FrameFormat
    private let color: ColorDescription
    private let reorderDepth: Int
    private let needsReordering: Bool
    private var annexB = false
    private var nalLengthSize = 4
    private var superframeSplitter: UnsafeMutablePointer<AVBSFContext>?
    private var formatDescription: CMVideoFormatDescription?
    private var session: VTDecompressionSession?
    private let pending = Locked<[DecodedFrame]>([])
    private var reorderBuffer: [DecodedFrame] = []
    private var lastDTS: CMTime = .invalid
    private var consecutiveFailures = 0
    private var sawKeyframe = false
    private(set) var framesDecoded = 0
    private let width: Int32
    private let height: Int32

    /// Codecs this decoder attempts; anything else goes straight to software.
    static func supports(codecID: Int32) -> Bool {
        let id = AVCodecID(rawValue: UInt32(bitPattern: codecID))
        switch id {
        case AV_CODEC_ID_H264, AV_CODEC_ID_HEVC, AV_CODEC_ID_PRORES:
            return true
        case AV_CODEC_ID_AV1:
            return VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
        case AV_CODEC_ID_VP9:
            VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_VP9)
            return VTIsHardwareDecodeSupported(kCMVideoCodecType_VP9)
        default:
            return false
        }
    }

    init(parameters par: UnsafePointer<AVCodecParameters>, timeBase: AVRational, outputFormat: FrameFormat, color: ColorDescription) throws {
        codecID = par.pointee.codec_id
        self.timeBase = timeBase
        self.outputFormat = outputFormat
        self.color = color
        width = par.pointee.width
        height = par.pointee.height
        let delay = Int(par.pointee.video_delay)
        switch codecID {
        case AV_CODEC_ID_H264, AV_CODEC_ID_HEVC:
            needsReordering = true
            reorderDepth = max(delay, 1) + 1
        default:
            needsReordering = false
            reorderDepth = 0
        }
        let extradata = par.pointee.extradata.map { Data(bytes: $0, count: Int(par.pointee.extradata_size)) } ?? Data()
        try makeFormatDescription(par: par, extradata: extradata)
        if formatDescription != nil {
            try createSession()
        }
    }

    deinit {
        av_bsf_free(&superframeSplitter)
        if let session {
            VTDecompressionSessionWaitForAsynchronousFrames(session)
            VTDecompressionSessionInvalidate(session)
        }
    }

    // MARK: Configuration

    private func makeFormatDescription(par: UnsafePointer<AVCodecParameters>, extradata: Data) throws {
        var atoms: [String: Data] = [:]
        let codecType: CMVideoCodecType
        switch codecID {
        case AV_CODEC_ID_H264:
            codecType = kCMVideoCodecType_H264
            if extradata.first == 1 {
                atoms["avcC"] = extradata
                if extradata.count > 4 { nalLengthSize = Int(extradata[4] & 0x3) + 1 }
            } else {
                annexB = true
                if !extradata.isEmpty { try makeParameterSetDescription(from: extradata) }
                return
            }
        case AV_CODEC_ID_HEVC:
            codecType = kCMVideoCodecType_HEVC
            if extradata.count >= 23, extradata.first == 1 {
                atoms["hvcC"] = extradata
                nalLengthSize = Int(extradata[21] & 0x3) + 1
            } else {
                annexB = true
                if !extradata.isEmpty { try makeParameterSetDescription(from: extradata) }
                return
            }
        case AV_CODEC_ID_PRORES:
            codecType = Self.proResType(tag: par.pointee.codec_tag, profile: par.pointee.profile)
        case AV_CODEC_ID_AV1:
            codecType = kCMVideoCodecType_AV1
            // av1C begins with marker(1) | version(1) = 0x81.
            guard extradata.count >= 4, extradata.first == 0x81 else {
                throw MediaEngineError.unsupportedCodec("AV1 without an av1C configuration record")
            }
            atoms["av1C"] = extradata
        case AV_CODEC_ID_VP9:
            codecType = kCMVideoCodecType_VP9
            let desc = av_pix_fmt_desc_get(AVPixelFormat(rawValue: par.pointee.format))
            let depth = desc.map { Int($0.pointee.comp.0.depth) } ?? 8
            let chromaCode: Int
            switch (desc?.pointee.log2_chroma_w, desc?.pointee.log2_chroma_h) {
            case (1, 1): chromaCode = 1
            case (1, 0): chromaCode = 2
            case (0, 0): chromaCode = 3
            default: chromaCode = 1
            }
            // VideoToolbox decodes single VP9 frames; split superframes like FFmpeg's decoder does.
            if let filter = av_bsf_get_by_name("vp9_superframe_split") {
                var bsf: UnsafeMutablePointer<AVBSFContext>?
                if av_bsf_alloc(filter, &bsf) >= 0, let bsf {
                    _ = avcodec_parameters_copy(bsf.pointee.par_in, par)
                    bsf.pointee.time_base_in = timeBase
                    if av_bsf_init(bsf) >= 0 { superframeSplitter = bsf } else { var b: UnsafeMutablePointer<AVBSFContext>? = bsf; av_bsf_free(&b) }
                }
            }
            atoms["vpcC"] = NALUnits.vpcC(profile: Int(par.pointee.profile), level: Int(par.pointee.level), bitDepth: depth,
                                         chromaSubsampling: chromaCode, fullRange: color.fullRange,
                                         primaries: color.primaries, transfer: color.transfer, matrix: color.matrix)
        default:
            throw MediaEngineError.unsupportedCodec(String(cString: avcodec_get_name(codecID)))
        }
        var extensions: [CFString: Any] = [:]
        if !atoms.isEmpty {
            extensions[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms] = atoms
        }
        var desc: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: codecType,
                                                    width: width, height: height,
                                                    extensions: extensions as CFDictionary, formatDescriptionOut: &desc)
        guard status == noErr, let desc else { throw MediaEngineError.decoderFailed("Format description (\(status))") }
        formatDescription = desc
    }

    /// Builds a format description from Annex B parameter sets.
    private func makeParameterSetDescription(from annexBData: Data) throws {
        let hevc = codecID == AV_CODEC_ID_HEVC
        let sets = annexBData.withUnsafeBytes { raw in
            NALUnits.parameterSets(annexB: raw.bindMemory(to: UInt8.self), hevc: hevc)
        }
        guard !sets.isEmpty else { return }
        let pointers = sets.map { set -> UnsafeMutablePointer<UInt8> in
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: set.count)
            set.copyBytes(to: p, count: set.count)
            return p
        }
        defer { pointers.forEach { $0.deallocate() } }
        let constPointers = pointers.map { UnsafePointer($0) }
        let sizes = sets.map(\.count)
        var desc: CMFormatDescription?
        let status: OSStatus = constPointers.withUnsafeBufferPointer { ptrs in
            sizes.withUnsafeBufferPointer { sz in
                if hevc {
                    CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: kCFAllocatorDefault, parameterSetCount: sets.count, parameterSetPointers: ptrs.baseAddress!,
                        parameterSetSizes: sz.baseAddress!, nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &desc)
                } else {
                    CMVideoFormatDescriptionCreateFromH264ParameterSets(
                        allocator: kCFAllocatorDefault, parameterSetCount: sets.count, parameterSetPointers: ptrs.baseAddress!,
                        parameterSetSizes: sz.baseAddress!, nalUnitHeaderLength: 4, formatDescriptionOut: &desc)
                }
            }
        }
        guard status == noErr, let desc else { throw MediaEngineError.decoderFailed("Parameter sets (\(status))") }
        formatDescription = desc
    }

    static func proResType(tag: UInt32, profile: Int32) -> CMVideoCodecType {
        let known: [CMVideoCodecType] = [kCMVideoCodecType_AppleProRes422Proxy, kCMVideoCodecType_AppleProRes422LT,
                                         kCMVideoCodecType_AppleProRes422, kCMVideoCodecType_AppleProRes422HQ,
                                         kCMVideoCodecType_AppleProRes4444, kCMVideoCodecType_AppleProRes4444XQ]
        // codec_tag is little-endian; CMVideoCodecType is the big-endian FourCC.
        let fourCC = CMVideoCodecType(tag.byteSwapped)
        if known.contains(fourCC) { return fourCC }
        switch profile {
        case 0: return kCMVideoCodecType_AppleProRes422Proxy
        case 1: return kCMVideoCodecType_AppleProRes422LT
        case 3: return kCMVideoCodecType_AppleProRes422HQ
        case 4: return kCMVideoCodecType_AppleProRes4444
        case 5: return kCMVideoCodecType_AppleProRes4444XQ
        default: return kCMVideoCodecType_AppleProRes422
        }
    }

    private func createSession() throws {
        guard let formatDescription else { return }
        let spec: [CFString: Any] = [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: true]
        var created: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: formatDescription,
                                                  decoderSpecification: spec as CFDictionary,
                                                  imageBufferAttributes: outputFormat.pixelBufferAttributes as CFDictionary,
                                                  outputCallback: nil, decompressionSessionOut: &created)
        guard status == noErr, let created else {
            throw MediaEngineError.decoderFailed("VideoToolbox session (\(status))")
        }
        session = created
    }

    // MARK: Decoding

    func decode(_ packet: FFPacket) throws -> [DecodedFrame] {
        guard let splitter = superframeSplitter else { return try decodeSingle(packet) }
        guard let copy = packet.clone() else { return [] }
        guard av_bsf_send_packet(splitter, copy.pointer) >= 0 else { return try decodeSingle(packet) }
        var frames: [DecodedFrame] = []
        while true {
            let part = FFPacket()
            guard av_bsf_receive_packet(splitter, part.pointer) >= 0 else { break }
            frames += try decodeSingle(part)
        }
        return frames
    }

    private func decodeSingle(_ packet: FFPacket) throws -> [DecodedFrame] {
        guard let data = packet.data, packet.size > 0 else { return [] }
        let raw = UnsafeBufferPointer(start: data, count: packet.size)
        // Streams declared as length-prefixed occasionally still carry Annex B framing;
        // only treat a packet as Annex B if it doesn't parse as length-prefixed.
        let isH26x = codecID == AV_CODEC_ID_H264 || codecID == AV_CODEC_ID_HEVC
        let packetIsAnnexB = isH26x && (annexB || (!NALUnits.isLengthPrefixed(raw, lengthSize: nalLengthSize) && NALUnits.isAnnexB(raw)))
        if formatDescription == nil {
            // Annex B stream without extradata: parameter sets arrive in the first keyframe.
            guard packetIsAnnexB else { return [] }
            try makeParameterSetDescription(from: Data(raw))
            guard formatDescription != nil else { return [] }
            try createSession()
        }
        guard let session, let formatDescription else { return [] }
        // Decoding must start at a random access point (streams can begin mid-GOP).
        if !sawKeyframe && isH26x {
            guard packet.isKeyframe else { return [] }
            sawKeyframe = true
        }

        let payload: Data = packetIsAnnexB ? NALUnits.annexBToLengthPrefixed(raw) : Data(raw)
        let sample = try makeSampleBuffer(payload, packet: packet, format: formatDescription)
        let pts = cmTime(packet.pts != AV_NOPTS ? packet.pts : packet.dts, timeBase)
        if packet.dts != AV_NOPTS { lastDTS = cmTime(packet.dts, timeBase) } else { lastDTS = .invalid }

        let color = self.color
        let pending = self.pending
        var infoFlags = VTDecodeInfoFlags()
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: &infoFlags) {
            status, flags, imageBuffer, presentationTime, _ in
            guard status == noErr, let imageBuffer, !flags.contains(.frameDropped) else { return }
            // VideoToolbox guesses colour when the bitstream lacks a VUI description; the
            // probed description (container + bitstream) is authoritative.
            if color.primaries != 2 || CVBufferCopyAttachment(imageBuffer, kCVImageBufferColorPrimariesKey, nil) == nil {
                ColorAttachments.apply(color, to: imageBuffer)
            }
            let time = presentationTime.isValid ? presentationTime : pts
            pending.withLock { $0.append(DecodedFrame(pixelBuffer: imageBuffer, pts: time)) }
        }
        if status != noErr {
            consecutiveFailures += 1
            if status == kVTInvalidSessionErr {
                // The session can be invalidated (e.g. GPU reset); rebuild it once.
                self.session = nil
                VTDecompressionSessionInvalidate(session)
                try createSession()
            }
            if framesDecoded == 0 && consecutiveFailures >= 3 || consecutiveFailures >= 60 {
                throw MediaEngineError.decoderFailed("VideoToolbox error \(status)")
            }
        } else {
            consecutiveFailures = 0
        }
        return collect(final: false)
    }

    func drain() throws -> [DecodedFrame] {
        if let session {
            VTDecompressionSessionFinishDelayedFrames(session)
            VTDecompressionSessionWaitForAsynchronousFrames(session)
        }
        return collect(final: true)
    }

    func reset() {
        if let session {
            VTDecompressionSessionFinishDelayedFrames(session)
            VTDecompressionSessionWaitForAsynchronousFrames(session)
        }
        pending.withLock { $0.removeAll() }
        reorderBuffer.removeAll()
        lastDTS = .invalid
        sawKeyframe = false
        if let superframeSplitter { av_bsf_flush(superframeSplitter) }
    }

    /// Moves decoded frames into presentation order and returns the ones that are safe
    /// to emit: a frame can be released once the decode timestamp has passed its
    /// presentation timestamp (no later frame can precede it).
    private func collect(final: Bool) -> [DecodedFrame] {
        let fresh = pending.withLock { frames -> [DecodedFrame] in
            defer { frames.removeAll() }
            return frames
        }
        framesDecoded += fresh.count
        guard needsReordering else { return fresh }
        reorderBuffer.append(contentsOf: fresh)
        reorderBuffer.sort { $0.pts < $1.pts }
        var ready: [DecodedFrame] = []
        if final {
            ready = reorderBuffer
            reorderBuffer.removeAll()
            return ready
        }
        while let first = reorderBuffer.first {
            let safeByDTS = lastDTS.isValid && first.pts <= lastDTS
            let safeByDepth = reorderBuffer.count > max(reorderDepth, lastDTS.isValid ? 16 : reorderDepth)
            guard safeByDTS || safeByDepth else { break }
            ready.append(reorderBuffer.removeFirst())
        }
        return ready
    }

    private func makeSampleBuffer(_ payload: Data, packet: FFPacket, format: CMVideoFormatDescription) throws -> CMSampleBuffer {
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: payload.count,
                                                        blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                                                        dataLength: payload.count, flags: kCMBlockBufferAssureMemoryNowFlag,
                                                        blockBufferOut: &block)
        guard status == noErr, let block else { throw MediaEngineError.resourceAllocation("block buffer") }
        status = payload.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: payload.count)
        }
        guard status == noErr else { throw MediaEngineError.resourceAllocation("block buffer data") }
        var timing = CMSampleTimingInfo(
            duration: packet.duration > 0 ? cmTime(packet.duration, timeBase) : .invalid,
            presentationTimeStamp: cmTime(packet.pts != AV_NOPTS ? packet.pts : packet.dts, timeBase),
            decodeTimeStamp: cmTime(packet.dts, timeBase))
        var size = payload.count
        var sample: CMSampleBuffer?
        status = CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
                                           sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                           sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        guard status == noErr, let sample else { throw MediaEngineError.resourceAllocation("sample buffer") }
        return sample
    }
}
