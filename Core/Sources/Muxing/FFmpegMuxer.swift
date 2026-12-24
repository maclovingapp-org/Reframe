internal import CFFmpeg
import CoreMedia
import Foundation

/// Container writing through libavformat: Matroska (MKV) output, and MP4 output for
/// codecs AVAssetWriter cannot pass through (AV1, VP9).
final class FFmpegMuxer {
    private var context: UnsafeMutablePointer<AVFormatContext>?
    private let url: URL
    private var videoStream: UnsafeMutablePointer<AVStream>?
    private var started = false
    private var queued: [(stream: Int32, packet: FFPacket)] = []
    private var lastDTS: [Int32: Int64] = [:]
    private let packet = FFPacket()
    private let isMatroska: Bool

    struct VideoMetadata {
        var color: ColorDescription
        var hdr: HDRMetadata?
        var pixelAspect: Double
        var frameRate: Double
    }
    private let videoMetadata: VideoMetadata

    init(url: URL, container: OutputContainer, video: VideoMetadata) throws {
        _ = FFmpegRuntime.configure
        self.url = url
        videoMetadata = video
        isMatroska = container == .mkv
        var ctx: UnsafeMutablePointer<AVFormatContext>?
        let format = container == .mkv ? "matroska" : (container == .mov ? "mov" : "mp4")
        let status = url.withUnsafeFileSystemRepresentation { path in
            avformat_alloc_output_context2(&ctx, nil, format, path)
        }
        guard status >= 0, let ctx else { throw FFmpegError(status, "Creating \(format) muxer") }
        context = ctx
        av_dict_set(&ctx.pointee.metadata, "encoder", "Reframe", 0)
    }

    deinit {
        closeOutput()
        avformat_free_context(context)
    }

    // MARK: Stream setup (before the first video sample)

    /// Adds a stream copied from a demuxed source stream (audio/subtitles).
    func addCopiedStream(from source: UnsafePointer<AVStream>) throws -> Int32 {
        guard let context, let stream = avformat_new_stream(context, nil) else { throw MediaEngineError.muxerFailed("Adding stream") }
        try ffCheck(avcodec_parameters_copy(stream.pointee.codecpar, source.pointee.codecpar), "Copying stream parameters")
        stream.pointee.codecpar.pointee.codec_tag = 0
        stream.pointee.time_base = source.pointee.time_base
        stream.pointee.disposition = source.pointee.disposition
        av_dict_copy(&stream.pointee.metadata, source.pointee.metadata, 0)
        return stream.pointee.index
    }

    /// Adds a stream whose parameters come from an encoder context (transcoded audio).
    func addEncodedStream(from encoder: UnsafePointer<AVCodecContext>, language: String?) throws -> Int32 {
        guard let context, let stream = avformat_new_stream(context, nil) else { throw MediaEngineError.muxerFailed("Adding stream") }
        try ffCheck(avcodec_parameters_from_context(stream.pointee.codecpar, encoder), "Copying encoder parameters")
        stream.pointee.time_base = encoder.pointee.time_base
        if let language { av_dict_set(&stream.pointee.metadata, "language", language, 0) }
        return stream.pointee.index
    }

    /// Copies chapters from the source (Matroska only).
    func copyChapters(from source: UnsafePointer<AVFormatContext>) {
        guard isMatroska, let context, source.pointee.nb_chapters > 0, let chapters = source.pointee.chapters else { return }
        let count = Int(source.pointee.nb_chapters)
        guard let array = av_calloc(count, MemoryLayout<UnsafeMutablePointer<AVChapter>?>.size)?
            .assumingMemoryBound(to: UnsafeMutablePointer<AVChapter>?.self) else { return }
        var written = 0
        for i in 0..<count {
            guard let src = chapters[i],
                  let dst = av_mallocz(MemoryLayout<AVChapter>.size)?.assumingMemoryBound(to: AVChapter.self) else { continue }
            dst.pointee.id = src.pointee.id
            dst.pointee.time_base = src.pointee.time_base
            dst.pointee.start = src.pointee.start
            dst.pointee.end = src.pointee.end
            av_dict_copy(&dst.pointee.metadata, src.pointee.metadata, 0)
            array[written] = dst
            written += 1
        }
        context.pointee.chapters = array
        context.pointee.nb_chapters = UInt32(written)
    }

    /// Configures the video stream from the first VideoToolbox sample.
    private func addVideoStream(fromVideoToolbox sample: CMSampleBuffer) throws {
        guard let context, let format = CMSampleBufferGetFormatDescription(sample),
              let stream = avformat_new_stream(context, nil) else { throw MediaEngineError.muxerFailed("Adding video stream") }
        let par = stream.pointee.codecpar!
        par.pointee.codec_type = AVMEDIA_TYPE_VIDEO
        let dims = CMVideoFormatDescriptionGetDimensions(format)
        par.pointee.width = dims.width
        par.pointee.height = dims.height
        let subtype = CMFormatDescriptionGetMediaSubType(format)
        var atomKey: String?
        switch subtype {
        case kCMVideoCodecType_H264:
            par.pointee.codec_id = AV_CODEC_ID_H264
            atomKey = "avcC"
        case kCMVideoCodecType_HEVC:
            par.pointee.codec_id = AV_CODEC_ID_HEVC
            atomKey = "hvcC"
            if !isMatroska { par.pointee.codec_tag = 0x31637668 } // 'hvc1' for Apple compatibility
        case kCMVideoCodecType_AV1:
            par.pointee.codec_id = AV_CODEC_ID_AV1
            atomKey = "av1C"
        default:
            par.pointee.codec_id = AV_CODEC_ID_PRORES
            par.pointee.codec_tag = subtype.byteSwapped
        }
        if let atomKey,
           let atoms = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any],
           let data = atoms[atomKey] as? Data {
            try setExtradata(par, data)
        }
        try finishVideoStream(stream)
    }

    /// Configures the video stream from a libavcodec encoder.
    func addVideoStream(fromLibavcodec encoder: LibavcodecVideoEncoder) throws {
        guard let context, let stream = avformat_new_stream(context, nil) else { throw MediaEngineError.muxerFailed("Adding video stream") }
        try encoder.copyParameters(to: stream.pointee.codecpar)
        if encoder.codecTimeBase.isValid { stream.pointee.time_base = encoder.codecTimeBase }
        try finishVideoStream(stream)
    }

    private func finishVideoStream(_ stream: UnsafeMutablePointer<AVStream>) throws {
        let par = stream.pointee.codecpar!
        let m = videoMetadata
        par.pointee.color_primaries = AVColorPrimaries(rawValue: UInt32(m.color.primaries))
        par.pointee.color_trc = AVColorTransferCharacteristic(rawValue: UInt32(m.color.transfer))
        par.pointee.color_space = AVColorSpace(rawValue: UInt32(m.color.matrix))
        par.pointee.color_range = m.color.fullRange ? AVCOL_RANGE_JPEG : AVCOL_RANGE_MPEG
        if abs(m.pixelAspect - 1) > 0.001 {
            par.pointee.sample_aspect_ratio = av_d2q(m.pixelAspect, 10_000)
            stream.pointee.sample_aspect_ratio = par.pointee.sample_aspect_ratio
        }
        if m.frameRate > 0 {
            stream.pointee.avg_frame_rate = av_d2q(m.frameRate, 100_000)
        }
        if stream.pointee.time_base.num == 0 || !isMatroska {
            stream.pointee.time_base = AVRational(num: 1, den: 90_000)
        }
        if let hdr = m.hdr, m.color.isHDR {
            if hdr.hasMasteringDisplay, hdr.displayPrimaries.count == 6, hdr.whitePoint.count == 2,
               let sd = av_packet_side_data_new(&par.pointee.coded_side_data, &par.pointee.nb_coded_side_data,
                                                AV_PKT_DATA_MASTERING_DISPLAY_METADATA, MemoryLayout<AVMasteringDisplayMetadata>.size, 0) {
                let md = UnsafeMutableRawPointer(sd.pointee.data).assumingMemoryBound(to: AVMasteringDisplayMetadata.self)
                func q(_ v: UInt16) -> AVRational { AVRational(num: Int32(v), den: 50000) }
                let p = hdr.displayPrimaries
                // Stored as G, B, R; FFmpeg wants R, G, B.
                md.pointee.display_primaries = ((q(p[4]), q(p[5])), (q(p[0]), q(p[1])), (q(p[2]), q(p[3])))
                md.pointee.white_point = (q(hdr.whitePoint[0]), q(hdr.whitePoint[1]))
                md.pointee.max_luminance = AVRational(num: Int32(clamping: hdr.maxLuminance), den: 10000)
                md.pointee.min_luminance = AVRational(num: Int32(clamping: hdr.minLuminance), den: 10000)
                md.pointee.has_primaries = 1
                md.pointee.has_luminance = 1
            }
            if hdr.hasContentLightLevel,
               let sd = av_packet_side_data_new(&par.pointee.coded_side_data, &par.pointee.nb_coded_side_data,
                                                AV_PKT_DATA_CONTENT_LIGHT_LEVEL, MemoryLayout<AVContentLightMetadata>.size, 0) {
                let cl = UnsafeMutableRawPointer(sd.pointee.data).assumingMemoryBound(to: AVContentLightMetadata.self)
                cl.pointee.MaxCLL = UInt32(hdr.maxContentLightLevel)
                cl.pointee.MaxFALL = UInt32(hdr.maxFrameAverageLightLevel)
            }
        }
        videoStream = stream
    }

    private func setExtradata(_ par: UnsafeMutablePointer<AVCodecParameters>, _ data: Data) throws {
        let padding = Int(AV_INPUT_BUFFER_PADDING_SIZE)
        guard let buffer = av_mallocz(data.count + padding)?.assumingMemoryBound(to: UInt8.self) else {
            throw MediaEngineError.resourceAllocation("extradata")
        }
        data.copyBytes(to: buffer, count: data.count)
        par.pointee.extradata = buffer
        par.pointee.extradata_size = Int32(data.count)
    }

    private func start() throws {
        guard !started, let context else { return }
        if context.pointee.oformat.pointee.flags & AVFMT_NOFILE == 0 {
            let status = url.withUnsafeFileSystemRepresentation { path in
                avio_open(&context.pointee.pb, path, AVIO_FLAG_WRITE)
            }
            try ffCheck(status, "Opening output file")
        }
        var options: OpaquePointer?
        if !isMatroska { av_dict_set(&options, "movflags", "+faststart", 0) }
        let status = avformat_write_header(context, &options)
        av_dict_free(&options)
        try ffCheck(status, "Writing header")
        started = true
        for item in queued { try write(item.packet, stream: item.stream) }
        queued.removeAll()
    }

    // MARK: Writing

    func writeVideo(_ sample: EncodedVideoSample, libavcodecEncoder: LibavcodecVideoEncoder? = nil) throws {
        if videoStream == nil {
            if let libavcodecEncoder {
                try addVideoStream(fromLibavcodec: libavcodecEncoder)
            } else if let buffer = sample.sampleBuffer {
                try addVideoStream(fromVideoToolbox: buffer)
            }
            try start()
        }
        guard let videoStream else { return }
        let payload = try sample.payload()
        let p = FFPacket()
        try ffCheck(av_new_packet(p.pointer, Int32(payload.count)), "Allocating packet")
        payload.copyBytes(to: p.pointer.pointee.data, count: payload.count)
        let tb = videoStream.pointee.time_base
        p.pointer.pointee.pts = ffTimestamp(sample.pts, tb)
        p.pointer.pointee.dts = sample.dts.isValid ? ffTimestamp(sample.dts, tb) : p.pointer.pointee.pts
        p.pointer.pointee.duration = sample.duration.isValid ? ffTimestamp(sample.duration, tb) : 0
        if sample.isKeyframe { p.pointer.pointee.flags |= AV_PKT_FLAG_KEY }
        p.pointer.pointee.time_base = AVRational(num: 0, den: 1)
        try write(p, stream: videoStream.pointee.index)
    }

    /// Writes a packet for a copied or encoded stream. `timeBase` is the packet's time base;
    /// `offset` is subtracted to align with the video timeline.
    func writePacket(_ source: FFPacket, stream: Int32, timeBase: AVRational, offset: CMTime) throws {
        guard let p = source.clone() else { throw MediaEngineError.resourceAllocation("packet") }
        p.pointer.pointee.stream_index = stream
        let shift = ffTimestamp(offset, timeBase)
        if p.pointer.pointee.pts != AV_NOPTS { p.pointer.pointee.pts &-= shift }
        if p.pointer.pointee.dts != AV_NOPTS { p.pointer.pointee.dts &-= shift }
        p.pointer.pointee.pos = -1
        // write() rescales from this time base to the stream's (final) time base.
        p.pointer.pointee.time_base = timeBase
        if started {
            try write(p, stream: stream)
        } else {
            // Stream time bases can still change until the header is written.
            queued.append((stream, p))
        }
    }

    private func write(_ p: FFPacket, stream: Int32) throws {
        guard let context else { return }
        if p.pointer.pointee.time_base.num != 0, let target = context.pointee.streams[Int(stream)],
           av_cmp_q(p.pointer.pointee.time_base, target.pointee.time_base) != 0 {
            av_packet_rescale_ts(p.pointer, p.pointer.pointee.time_base, target.pointee.time_base)
        }
        p.pointer.pointee.time_base = AVRational(num: 0, den: 1)
        p.pointer.pointee.stream_index = stream
        // Muxers require strictly increasing DTS; rounding to a coarse time base (1 ms for
        // Matroska) can collapse neighbouring B-frame timestamps.
        if p.pointer.pointee.dts != AV_NOPTS {
            if let last = lastDTS[stream], p.pointer.pointee.dts <= last {
                p.pointer.pointee.dts = last &+ 1
            }
            if p.pointer.pointee.pts != AV_NOPTS, p.pointer.pointee.pts < p.pointer.pointee.dts {
                p.pointer.pointee.pts = p.pointer.pointee.dts
            }
            lastDTS[stream] = p.pointer.pointee.dts
        }
        try ffCheck(av_interleaved_write_frame(context, p.pointer), "Writing packet")
    }

    func finish() throws {
        guard let context else { return }
        if !started { throw MediaEngineError.muxerFailed("No video frames were produced.") }
        try ffCheck(av_write_trailer(context), "Finishing file")
        closeOutput()
    }

    private func closeOutput() {
        guard let context, context.pointee.pb != nil, context.pointee.oformat.pointee.flags & AVFMT_NOFILE == 0 else { return }
        avio_closep(&context.pointee.pb)
    }

    func cancel() { closeOutput() }
}
