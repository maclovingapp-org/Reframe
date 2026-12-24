internal import CFFmpeg
import Foundation
import CoreMedia

/// Software decoding through libavcodec (dav1d for AV1), used when VideoToolbox cannot
/// decode a stream: VP8, MPEG-2, MPEG-4 Part 2, Theora, WMV/VC-1, DNxHD/HR, MJPEG, and
/// AV1/VP9 on Macs without hardware support.
final class FFmpegSoftwareDecoder: VideoDecoding {
    let backend = DecodeBackend.ffmpegSoftware

    private var context: UnsafeMutablePointer<AVCodecContext>?
    private let frame = FFFrame()
    private let converter: FrameConverter
    private let timeBase: AVRational
    private var lastPTS: Int64 = AV_NOPTS
    private var lastBuffer: CVPixelBuffer?
    /// Timestamps of zero-length "repeat" packets not yet emitted (frame threading
    /// delays decoded pictures, so repeats are merged in as pictures arrive).
    private var pendingRepeats: [Int64] = []
    private let frameDuration: Int64

    init(parameters par: UnsafePointer<AVCodecParameters>, timeBase: AVRational, outputFormat: FrameFormat,
         color: ColorDescription, frameRate: Double) throws {
        _ = FFmpegRuntime.configure
        self.timeBase = timeBase
        converter = FrameConverter(target: outputFormat, color: color)
        let fps = frameRate > 0 ? frameRate : 30
        let ticks = timeBase.double > 0 ? (1 / fps) / timeBase.double : 1
        frameDuration = max(1, Int64(min(ticks, 1e15)))

        var codec: UnsafePointer<AVCodec>?
        if par.pointee.codec_id == AV_CODEC_ID_AV1 {
            codec = avcodec_find_decoder_by_name("libdav1d")
        }
        if codec == nil { codec = avcodec_find_decoder(par.pointee.codec_id) }
        guard let codec else {
            throw MediaEngineError.unsupportedCodec(String(cString: avcodec_get_name(par.pointee.codec_id)))
        }
        guard let ctx = avcodec_alloc_context3(codec) else { throw MediaEngineError.resourceAllocation("decoder context") }
        context = ctx
        try ffCheck(avcodec_parameters_to_context(ctx, par), "Configuring decoder")
        ctx.pointee.pkt_timebase = timeBase
        // Bounded threading: enough for real-time 4K on entry-level Macs without
        // over-subscribing the CPU while the GPU and encoder run.
        let cores = ProcessInfo.processInfo.activeProcessorCount
        ctx.pointee.thread_count = Int32(min(max(cores - 2, 2), 8))
        ctx.pointee.thread_type = FF_THREAD_FRAME | FF_THREAD_SLICE
        try ffCheck(avcodec_open2(ctx, codec, nil), "Opening \(String(cString: codec.pointee.name)) decoder")
    }

    deinit {
        avcodec_free_context(&context)
    }

    func decode(_ packet: FFPacket) throws -> [DecodedFrame] {
        guard let context else { return [] }
        // A zero-length packet means "repeat the previous frame" (Theora, VP8 dropped
        // frames). Emit the last picture at this timestamp to keep the frame cadence;
        // sending it to libavcodec would be interpreted as a flush request.
        if packet.size == 0 {
            let pts = packet.pts != AV_NOPTS ? packet.pts : packet.dts
            if pts != AV_NOPTS { pendingRepeats.append(pts) }
            var frames: [DecodedFrame] = []
            emitRepeats(before: nil, into: &frames, onlyIfDecodedPast: true)
            return frames
        }
        var frames: [DecodedFrame] = []
        var status = avcodec_send_packet(context, packet.pointer)
        if status == FFmpegError.eagain {
            try receive(into: &frames)
            status = avcodec_send_packet(context, packet.pointer)
        }
        // Corrupt packets are skipped rather than aborting playback/export.
        if status < 0 && status != FFmpegError.eagain && status != rf_error_einval() {
            if status == rf_error_enomem() { throw FFmpegError(status, "Decoding") }
        }
        try receive(into: &frames)
        return frames
    }

    func drain() throws -> [DecodedFrame] {
        guard let context else { return [] }
        var frames: [DecodedFrame] = []
        _ = avcodec_send_packet(context, nil)
        try receive(into: &frames)
        emitRepeats(before: nil, into: &frames, onlyIfDecodedPast: false)
        avcodec_flush_buffers(context)
        return frames
    }

    func reset() {
        if let context { avcodec_flush_buffers(context) }
        lastPTS = AV_NOPTS
        lastBuffer = nil
        pendingRepeats.removeAll()
    }

    /// Emits queued repeats of the last picture whose timestamps precede `limit`.
    /// While decoding is behind (no picture past a repeat yet), repeats wait unless
    /// `onlyIfDecodedPast` is false (end of stream).
    private func emitRepeats(before limit: Int64?, into frames: inout [DecodedFrame], onlyIfDecodedPast: Bool) {
        guard !pendingRepeats.isEmpty else { return }
        pendingRepeats.sort()
        while let pts = pendingRepeats.first {
            if let limit, pts >= limit { break }
            if limit == nil && onlyIfDecodedPast { break }
            pendingRepeats.removeFirst()
            guard let lastBuffer, lastPTS == AV_NOPTS || pts > lastPTS else { continue }
            lastPTS = pts
            frames.append(DecodedFrame(pixelBuffer: lastBuffer, pts: cmTime(pts, timeBase)))
        }
    }

    private func receive(into frames: inout [DecodedFrame]) throws {
        guard let context else { return }
        while true {
            let status = avcodec_receive_frame(context, frame.pointer)
            if status == FFmpegError.eagain || status == FFmpegError.eof { return }
            try ffCheck(status, "Decoding frame")
            defer { frame.unref() }
            var pts = frame.pointer.pointee.best_effort_timestamp
            if pts == AV_NOPTS { pts = frame.pointer.pointee.pts }
            if pts == AV_NOPTS { pts = lastPTS == AV_NOPTS ? 0 : lastPTS &+ frameDuration }
            if lastPTS != AV_NOPTS && pts <= lastPTS {
                // Guard against duplicate/backwards timestamps from broken files.
                pts = lastPTS &+ 1
            }
            // Repeats that fall before this picture show the previous one.
            emitRepeats(before: pts, into: &frames, onlyIfDecodedPast: true)
            lastPTS = pts
            let buffer = try converter.convert(frame.pointer)
            lastBuffer = buffer
            frames.append(DecodedFrame(pixelBuffer: buffer, pts: cmTime(pts, timeBase)))
        }
    }
}
