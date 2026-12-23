internal import CFFmpeg
import CoreMedia
import CoreVideo
import Foundation

/// Software encoding for codecs without a VideoToolbox encoder: AV1 (SVT-AV1) and
/// VP9 (libvpx). Only used when actually required by the selected output codec.
final class LibavcodecVideoEncoder: VideoEncoding {
    private var context: UnsafeMutablePointer<AVCodecContext>?
    private let frame = FFFrame()
    private let packet = FFPacket()
    private var samples: [EncodedVideoSample] = []
    private let timeBase: AVRational
    private let highBitDepth: Bool
    let encoderDescription: String
    let usesHardware = false
    let pixelBufferPool: CVPixelBufferPool? = nil

    init(settings s: VideoEncoderSettings) throws {
        _ = FFmpegRuntime.configure
        let name: String
        switch s.codec {
        case .av1: name = "libsvtav1"
        case .vp9: name = "libvpx-vp9"
        case .theora: name = "libtheora"
        default: throw MediaEngineError.unsupportedCodec(s.codec.displayName)
        }
        let fps = s.frameRate > 0 ? s.frameRate : 30
        // libtheora derives its (constant) frame rate from the time base, so it must be
        // 1/fps; the others use a fine-grained clock that preserves source timing.
        timeBase = s.codec == .theora ? av_inv_q(av_d2q(fps, 100_000)) : AVRational(num: 1, den: 90_000)
        guard let codec = avcodec_find_encoder_by_name(name) else { throw MediaEngineError.encoderUnavailable(s.codec.displayName) }
        guard let ctx = avcodec_alloc_context3(codec) else { throw MediaEngineError.resourceAllocation("encoder context") }
        context = ctx
        highBitDepth = s.inputFormat.isHighBitDepth
        ctx.pointee.width = Int32(s.size.width)
        ctx.pointee.height = Int32(s.size.height)
        ctx.pointee.pix_fmt = highBitDepth ? AV_PIX_FMT_YUV420P10LE : AV_PIX_FMT_YUV420P
        ctx.pointee.time_base = timeBase
        ctx.pointee.framerate = av_d2q(fps, 100_000)
        // Theora: ~1 s keyframes (libtheora rounds up to a power of two) keep files
        // seekable in every player; demuxers struggle to seek inside a long final GOP.
        ctx.pointee.gop_size = Int32(max(1, s.codec == .theora ? fps.rounded() : fps * s.keyframeInterval * 2))
        ctx.pointee.color_primaries = AVColorPrimaries(rawValue: UInt32(s.color.primaries))
        ctx.pointee.color_trc = AVColorTransferCharacteristic(rawValue: UInt32(s.color.transfer))
        ctx.pointee.colorspace = AVColorSpace(rawValue: UInt32(s.color.matrix))
        ctx.pointee.color_range = s.inputFormat.fullRange ? AVCOL_RANGE_JPEG : AVCOL_RANGE_MPEG
        if abs(s.pixelAspect - 1) > 0.001 { ctx.pointee.sample_aspect_ratio = av_d2q(s.pixelAspect, 10_000) }
        ctx.pointee.flags |= AV_CODEC_FLAG_GLOBAL_HEADER
        let cores = ProcessInfo.processInfo.activeProcessorCount
        ctx.pointee.thread_count = Int32(min(cores, 8)) // bounds encoder memory on 8 GB Macs

        var options: OpaquePointer?
        let crf: Int
        switch (s.codec, s.quality) {
        case (.av1, .high): crf = 26
        case (.av1, .balanced): crf = 32
        case (.av1, .smaller): crf = 38
        case (_, .high): crf = 24
        case (_, .balanced): crf = 31
        default: crf = 37
        }
        if let mbps = s.bitrateMbps, mbps > 0 {
            ctx.pointee.bit_rate = Int64(mbps * 1_000_000)
        } else if s.codec == .theora {
            // Theora quality scale 0–10 (passed in QP units).
            let quality: Double = s.quality == .high ? 8 : (s.quality == .balanced ? 6 : 4)
            ctx.pointee.flags |= AV_CODEC_FLAG_QSCALE
            ctx.pointee.global_quality = Int32(quality * Double(FF_QP2LAMBDA))
        } else {
            av_dict_set(&options, "crf", String(crf), 0)
            if s.codec == .vp9 { ctx.pointee.bit_rate = 0 }
        }
        if s.codec == .av1 {
            let preset = s.performance == .fastest ? 10 : (s.performance == .highestQuality ? 5 : 8)
            av_dict_set(&options, "preset", String(preset), 0)
            var params: [String] = []
            if let hdr = s.hdr, highBitDepth {
                if hdr.hasMasteringDisplay, hdr.displayPrimaries.count == 6, hdr.whitePoint.count == 2 {
                    let p = hdr.displayPrimaries.map { Double($0) / 50000 }
                    let w = hdr.whitePoint.map { Double($0) / 50000 }
                    params.append(String(format: "mastering-display=G(%.4f,%.4f)B(%.4f,%.4f)R(%.4f,%.4f)WP(%.4f,%.4f)L(%.4f,%.4f)",
                                         p[0], p[1], p[2], p[3], p[4], p[5], w[0], w[1],
                                         Double(hdr.maxLuminance) / 10000, Double(hdr.minLuminance) / 10000))
                }
                if hdr.hasContentLightLevel {
                    params.append("content-light=\(hdr.maxContentLightLevel),\(hdr.maxFrameAverageLightLevel)")
                }
            }
            if !params.isEmpty { av_dict_set(&options, "svtav1-params", params.joined(separator: ":"), 0) }
        } else if s.codec == .vp9 {
            let cpuUsed = s.performance == .fastest ? 8 : (s.performance == .highestQuality ? 1 : 4)
            av_dict_set(&options, "deadline", s.performance == .fastest ? "realtime" : "good", 0)
            av_dict_set(&options, "cpu-used", String(cpuUsed), 0)
            av_dict_set(&options, "row-mt", "1", 0)
            if highBitDepth { ctx.pointee.profile = 2 }
        }
        let status = avcodec_open2(ctx, codec, &options)
        av_dict_free(&options)
        try ffCheck(status, "Opening \(name)")
        switch s.codec {
        case .av1: encoderDescription = "SVT-AV1 · software"
        case .theora: encoderDescription = "libtheora · software"
        default: encoderDescription = "libvpx VP9 · software"
        }

        frame.pointer.pointee.format = ctx.pointee.pix_fmt.rawValue
        frame.pointer.pointee.width = ctx.pointee.width
        frame.pointer.pointee.height = ctx.pointee.height
        try ffCheck(av_frame_get_buffer(frame.pointer, 0), "Allocating encoder frame")
    }

    deinit {
        avcodec_free_context(&context)
    }

    /// Codec parameters for the muxer (extradata, dimensions, colour).
    func copyParameters(to par: UnsafeMutablePointer<AVCodecParameters>) throws {
        guard let context else { return }
        try ffCheck(avcodec_parameters_from_context(par, context), "Copying encoder parameters")
    }

    var codecTimeBase: AVRational { timeBase }

    func encode(_ buffer: CVPixelBuffer, pts: CMTime, duration: CMTime) throws {
        guard let context else { return }
        try ffCheck(av_frame_make_writable(frame.pointer), "Preparing frame")
        try fill(frame.pointer, from: buffer)
        frame.pointer.pointee.pts = ffTimestamp(pts, timeBase)
        frame.pointer.pointee.duration = duration.isValid ? ffTimestamp(duration, timeBase) : 0
        try ffCheck(avcodec_send_frame(context, frame.pointer), "Encoding frame")
        try receive()
    }

    func finish() throws {
        guard let context else { return }
        _ = avcodec_send_frame(context, nil)
        try receive()
    }

    func takeOutput() throws -> [EncodedVideoSample] {
        defer { samples.removeAll() }
        return samples
    }

    private func receive() throws {
        guard let context else { return }
        while true {
            let status = avcodec_receive_packet(context, packet.pointer)
            if status == FFmpegError.eagain || status == FFmpegError.eof { return }
            try ffCheck(status, "Receiving packet")
            let p = packet.pointer.pointee
            let data = Data(bytes: p.data, count: Int(p.size))
            samples.append(EncodedVideoSample(sampleBuffer: nil, data: data, pts: cmTime(p.pts, timeBase),
                                              dts: cmTime(p.dts, timeBase), duration: cmTime(p.duration, timeBase),
                                              isKeyframe: p.flags & AV_PKT_FLAG_KEY != 0))
            av_packet_unref(packet.pointer)
        }
    }

    /// De-interleaves a bi-planar buffer into planar YUV (10-bit: MSB-aligned → LSB).
    private func fill(_ f: UnsafeMutablePointer<AVFrame>, from buffer: CVPixelBuffer) throws {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = Int(f.pointee.width), height = Int(f.pointee.height)
        guard let srcY = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
              let srcC = CVPixelBufferGetBaseAddressOfPlane(buffer, 1),
              let dstY = rf_frame_data(f, 0), let dstU = rf_frame_data(f, 1), let dstV = rf_frame_data(f, 2) else {
            throw MediaEngineError.encoderFailed("Frame planes")
        }
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), cStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        let dyStride = Int(rf_frame_linesize(f, 0)), duStride = Int(rf_frame_linesize(f, 1)), dvStride = Int(rf_frame_linesize(f, 2))
        let cw = (width + 1) / 2, ch = (height + 1) / 2
        if highBitDepth {
            for row in 0..<height {
                let s = (srcY + row * yStride).assumingMemoryBound(to: UInt16.self)
                let d = UnsafeMutableRawPointer(dstY + row * dyStride).assumingMemoryBound(to: UInt16.self)
                for x in 0..<width { d[x] = s[x] >> 6 }
            }
            for row in 0..<ch {
                let s = (srcC + row * cStride).assumingMemoryBound(to: UInt16.self)
                let u = UnsafeMutableRawPointer(dstU + row * duStride).assumingMemoryBound(to: UInt16.self)
                let v = UnsafeMutableRawPointer(dstV + row * dvStride).assumingMemoryBound(to: UInt16.self)
                for x in 0..<cw {
                    u[x] = s[2 * x] >> 6
                    v[x] = s[2 * x + 1] >> 6
                }
            }
        } else {
            for row in 0..<height {
                UnsafeMutableRawPointer(dstY + row * dyStride).copyMemory(from: srcY + row * yStride, byteCount: width)
            }
            for row in 0..<ch {
                let s = (srcC + row * cStride).assumingMemoryBound(to: UInt8.self)
                let u = dstU + row * duStride, v = dstV + row * dvStride
                for x in 0..<cw {
                    u[x] = s[2 * x]
                    v[x] = s[2 * x + 1]
                }
            }
        }
    }
}
