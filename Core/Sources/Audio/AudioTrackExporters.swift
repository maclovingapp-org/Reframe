internal import CFFmpeg
import AVFoundation
import CoreMedia

/// One non-video track being carried into the output. The export loop interleaves these
/// with video by always writing whichever unit has the earliest timestamp.
protocol TrackExporter: AnyObject {
    /// Timestamp (output timeline) of the next unit. `nil` when the track is finished, or for subtitles when the next
    /// one isn't within reach yet.
    func peekTime() throws -> CMTime?
    func writeNext() throws
    /// Called once the track has nothing more to write (and again at the end of the export).
    func finish() throws
}

// MARK: - AVFoundation source → AVAssetWriter

/// Reads audio with AVAssetReader — compressed samples for passthrough, or LPCM that the
/// writer encodes to AAC/ALAC — and appends them to the native muxer.
final class NativeAudioTrackExporter: TrackExporter {
    private let output: AVAssetReaderTrackOutput
    private let reader: AVAssetReader?
    private let muxer: NativeMediaMuxer
    private let track: Int
    private let offset: CMTime
    private var lookahead: CMSampleBuffer?
    private var done = false

    init(output: AVAssetReaderTrackOutput, reader: AVAssetReader?, muxer: NativeMediaMuxer, track: Int, offset: CMTime) {
        self.output = output
        self.reader = reader
        self.muxer = muxer
        self.track = track
        self.offset = offset
    }

    func peekTime() throws -> CMTime? {
        while lookahead == nil && !done {
            if let next = output.copyNextSampleBuffer() {
                // The reader ends some tracks with an empty marker that has no time; it would never become due.
                if CMSampleBufferGetNumSamples(next) == 0 || !CMSampleBufferGetPresentationTimeStamp(next).isNumeric { continue }
                lookahead = try retime(next)
            } else {
                // A read error must not pass for the end of the track.
                if let reader, reader.status == .failed {
                    throw MediaEngineError.audioFailed(reader.error?.localizedDescription ?? "Reading audio")
                }
                done = true
            }
        }
        return lookahead.map { CMSampleBufferGetPresentationTimeStamp($0) }
    }

    func writeNext() throws {
        guard let sample = lookahead else { return }
        lookahead = nil
        try muxer.writeAudio(track: track, sample)
    }

    func finish() throws { try muxer.finishAudio(track: track) }

    private func retime(_ sample: CMSampleBuffer) throws -> CMSampleBuffer {
        guard offset != .zero else { return sample }
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        var timing = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: max(count, 1))
        CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: count, arrayToFill: &timing, entriesNeededOut: &count)
        for i in timing.indices {
            if timing[i].presentationTimeStamp.isValid { timing[i].presentationTimeStamp = CMTimeSubtract(timing[i].presentationTimeStamp, offset) }
            if timing[i].decodeTimeStamp.isValid { timing[i].decodeTimeStamp = CMTimeSubtract(timing[i].decodeTimeStamp, offset) }
        }
        var copy: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: sample,
                                                           sampleTimingEntryCount: count, sampleTimingArray: &timing,
                                                           sampleBufferOut: &copy)
        guard status == noErr, let copy else { throw MediaEngineError.audioFailed("Retiming audio (\(status))") }
        return copy
    }
}

// MARK: - FFmpeg source → FFmpeg muxer (stream copy)

/// Copies packets of one stream (audio or text subtitles) without re-encoding.
final class FFmpegStreamCopyExporter: TrackExporter {
    private let hub: FFmpegPacketHub
    private let streamIndex: Int
    private let muxer: FFmpegMuxer
    private let outputStream: Int32
    private let timeBase: AVRational
    private let offset: CMTime

    /// MP4 stores uncompressed sound without times, one sample after another, so a gap has to be filled with silence
    /// or everything after it plays early. nil when the container keeps the times itself.
    private struct Uncompressed {
        var rate: Int32
        var bytesPerFrame: Int
        /// Where the next sample belongs, in samples.
        var next: Int64?
    }
    private var uncompressed: Uncompressed?
    /// Subtitles: the next one can be an hour away, so it's only looked for as far as the hub's limit.
    private let isSparse: Bool

    init(hub: FFmpegPacketHub, streamIndex: Int, muxer: FFmpegMuxer, outputStream: Int32, offset: CMTime, containerKeepsTimes: Bool = true) {
        self.hub = hub
        self.streamIndex = streamIndex
        self.muxer = muxer
        self.outputStream = outputStream
        timeBase = hub.demuxer.timeBase(streamIndex)
        self.offset = offset
        isSparse = hub.demuxer.codecParameters(streamIndex)?.pointee.codec_type == AVMEDIA_TYPE_SUBTITLE
        if !containerKeepsTimes, let par = hub.demuxer.codecParameters(streamIndex)?.pointee, par.sample_rate > 0,
           let name = ffString(avcodec_get_name(par.codec_id)), name.hasPrefix("pcm_s") || name.hasPrefix("pcm_f") { // zero is silence
            let bytes = Int(av_get_bits_per_sample(par.codec_id)) / 8 * Int(par.ch_layout.nb_channels)
            if bytes > 0 { uncompressed = Uncompressed(rate: par.sample_rate, bytesPerFrame: bytes) }
        }
    }

    private func fillGap(before packet: FFPacket) throws {
        guard var u = uncompressed, packet.orderingTimestamp != AV_NOPTS else { return }
        let samples = AVRational(num: 1, den: u.rate)
        let start = av_rescale_q(packet.orderingTimestamp, timeBase, samples)
        guard start.magnitude < 1 << 52 else { return }
        var position = u.next ?? start
        // A day of silence is already absurd: past that the timestamp is damaged.
        if start - position > Int64(u.rate) / 10, start - position < Int64(u.rate) * 86_400 {
            while position < start {
                let count = min(start - position, Int64(u.rate))
                let silence = FFPacket()
                try ffCheck(av_new_packet(silence.pointer, Int32(Int(count) * u.bytesPerFrame)), "Allocating packet")
                memset(silence.pointer.pointee.data, 0, Int(count) * u.bytesPerFrame)
                silence.pointer.pointee.pts = position
                silence.pointer.pointee.dts = position
                silence.pointer.pointee.duration = count
                silence.pointer.pointee.flags |= AV_PKT_FLAG_KEY
                try muxer.writePacket(silence, stream: outputStream, timeBase: samples, offset: offset)
                position += count
            }
        }
        u.next = position + Int64(packet.size / u.bytesPerFrame)
        uncompressed = u
    }

    func peekTime() throws -> CMTime? {
        while try !isSparse || hub.prefetch(streamIndex), let packet = try hub.peek(for: streamIndex) {
            let ts = packet.orderingTimestamp
            if ts == AV_NOPTS {
                // Packets without timing can't be placed; drop them.
                _ = try hub.next(for: streamIndex)
                continue
            }
            return CMTimeSubtract(cmTime(ts, timeBase), offset)
        }
        return nil
    }

    func writeNext() throws {
        guard let packet = try hub.next(for: streamIndex) else { return }
        try fillGap(before: packet)
        try muxer.writePacket(packet, stream: outputStream, timeBase: timeBase, offset: offset)
    }

    func finish() throws {}
}

// MARK: - FFmpeg source → AVAssetWriter

/// Decodes audio with FFmpeg and hands LPCM to AVAssetWriter for AAC/ALAC encoding.
final class FFmpegToNativeAudioExporter: TrackExporter {
    private let hub: FFmpegPacketHub
    private let streamIndex: Int
    private let decoder: FFmpegAudioDecoder
    private let muxer: NativeMediaMuxer
    private let track: Int
    private let offset: CMTime
    private var chunks: [AudioChunk] = []
    private var drained = false

    init(hub: FFmpegPacketHub, streamIndex: Int, decoder: FFmpegAudioDecoder, muxer: NativeMediaMuxer, track: Int, offset: CMTime) {
        self.hub = hub
        self.streamIndex = streamIndex
        self.decoder = decoder
        self.muxer = muxer
        self.track = track
        self.offset = offset
    }

    func peekTime() throws -> CMTime? {
        while chunks.isEmpty && !drained {
            if let packet = try hub.next(for: streamIndex) {
                chunks = try decoder.decode(packet)
            } else {
                chunks = try decoder.decode(nil)
                drained = true
            }
        }
        return chunks.first.map { CMTimeSubtract($0.pts, offset) }
    }

    func writeNext() throws {
        guard !chunks.isEmpty else { return }
        let chunk = chunks.removeFirst()
        try muxer.writeAudio(track: track, try decoder.sampleBuffer(for: chunk, offset: offset))
    }

    func finish() throws { try muxer.finishAudio(track: track) }
}

/// Passes AAC packets from an FFmpeg-demuxed stream (e.g. MKV) straight into an MP4/MOV
/// without re-encoding, by describing them with an MPEG-4 elementary stream descriptor.
final class FFmpegAACPassthroughExporter: TrackExporter {
    private let hub: FFmpegPacketHub
    private let streamIndex: Int
    private let muxer: NativeMediaMuxer
    private let track: Int
    private let offset: CMTime
    private let timeBase: AVRational
    private let format: CMAudioFormatDescription

    init(hub: FFmpegPacketHub, streamIndex: Int, format: CMAudioFormatDescription, muxer: NativeMediaMuxer, track: Int, offset: CMTime) {
        self.hub = hub
        self.streamIndex = streamIndex
        self.format = format
        self.muxer = muxer
        self.track = track
        self.offset = offset
        timeBase = hub.demuxer.timeBase(streamIndex)
    }

    /// A format description for passing the stream through, or `nil` when it can't be
    /// (not AAC, or no AudioSpecificConfig — e.g. ADTS-framed AAC from MPEG-TS).
    static func passthroughFormat(for par: UnsafePointer<AVCodecParameters>) -> CMAudioFormatDescription? {
        guard par.pointee.codec_id == AV_CODEC_ID_AAC, let extradata = par.pointee.extradata,
              par.pointee.extradata_size >= 2 else { return nil }
        let asc = Data(bytes: extradata, count: Int(par.pointee.extradata_size))
        let esds = elementaryStreamDescriptor(asc: asc, bitRate: UInt32(clamping: par.pointee.bit_rate))
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Float64(par.pointee.sample_rate), mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0,
            mBytesPerPacket: 0, mFramesPerPacket: UInt32(par.pointee.frame_size > 0 ? par.pointee.frame_size : 1024),
            mBytesPerFrame: 0, mChannelsPerFrame: UInt32(par.pointee.ch_layout.nb_channels), mBitsPerChannel: 0, mReserved: 0)
        var desc: CMAudioFormatDescription?
        let status = esds.withUnsafeBytes { cookie in
            CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
                                           magicCookieSize: esds.count, magicCookie: cookie.baseAddress,
                                           extensions: nil, formatDescriptionOut: &desc)
        }
        return status == noErr ? desc : nil
    }

    func peekTime() throws -> CMTime? {
        while let packet = try hub.peek(for: streamIndex) {
            let ts = packet.orderingTimestamp
            if ts == AV_NOPTS || packet.size == 0 {
                _ = try hub.next(for: streamIndex)
                continue
            }
            return CMTimeSubtract(cmTime(ts, timeBase), offset)
        }
        return nil
    }

    func writeNext() throws {
        guard let packet = try hub.next(for: streamIndex), let data = packet.data else { return }
        let size = packet.size
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: size,
                                                        blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                                                        dataLength: size, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard status == noErr, let block else { throw MediaEngineError.resourceAllocation("audio block") }
        status = CMBlockBufferReplaceDataBytes(with: data, blockBuffer: block, offsetIntoDestination: 0, dataLength: size)
        guard status == noErr else { throw MediaEngineError.resourceAllocation("audio data") }
        var description = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(size))
        var sample: CMSampleBuffer?
        let pts = CMTimeSubtract(cmTime(packet.orderingTimestamp, timeBase), offset)
        status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: 1,
            presentationTimeStamp: pts, packetDescriptions: &description, sampleBufferOut: &sample)
        guard status == noErr, let sample else { throw MediaEngineError.audioFailed("AAC sample (\(status))") }
        try muxer.writeAudio(track: track, sample)
    }

    func finish() throws { try muxer.finishAudio(track: track) }

    /// Builds an ISO/IEC 14496-1 ES_Descriptor wrapping an AudioSpecificConfig.
    static func elementaryStreamDescriptor(asc: Data, bitRate: UInt32) -> Data {
        func descriptor(_ tag: UInt8, _ payload: Data) -> Data {
            var d = Data([tag])
            let n = payload.count
            d.append(contentsOf: [0x80 | UInt8((n >> 21) & 0x7F), 0x80 | UInt8((n >> 14) & 0x7F),
                                  0x80 | UInt8((n >> 7) & 0x7F), UInt8(n & 0x7F)])
            d.append(payload)
            return d
        }
        var config = Data([0x40, 0x15, 0x00, 0x00, 0x00]) // MPEG-4 audio, audio stream, buffer size 0
        for v in [bitRate, bitRate] {
            config.append(contentsOf: [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
        }
        config.append(descriptor(0x05, asc))
        var es = Data([0x00, 0x00, 0x00]) // ES_ID, flags
        es.append(descriptor(0x04, config))
        es.append(descriptor(0x06, Data([0x02])))
        return descriptor(0x03, es)
    }
}

// MARK: - FFmpeg source → FFmpeg muxer (transcode)

/// Re-encodes audio with FFmpeg's AAC encoder for containers that can't hold the source
/// codec (e.g. Vorbis or PCM into MP4).
final class FFmpegAudioTranscodeExporter: TrackExporter {
    private let hub: FFmpegPacketHub
    private let streamIndex: Int
    private let decoder: FFmpegAudioDecoder
    private var encoder: UnsafeMutablePointer<AVCodecContext>?
    private let muxer: FFmpegMuxer
    private var outputStream: Int32 = -1
    private let offset: CMTime
    private var fifo: [[Float]] = []      // per-channel pending samples
    private var packets: [FFPacket] = []
    private var drained = false
    private let frame = FFFrame()
    private let packet = FFPacket()
    /// Output position of the first sample in `fifo`; nil until the first chunk.
    private var nextPTS: Int64?

    init(hub: FFmpegPacketHub, streamIndex: Int, muxer: FFmpegMuxer, language: String?, offset: CMTime) throws {
        guard let par = hub.demuxer.codecParameters(streamIndex) else { throw MediaEngineError.audioFailed("Missing stream") }
        let channels = FFmpegAudioDecoder.preferredChannels(for: Int(par.pointee.ch_layout.nb_channels))
        let rate = Int(NativeMediaMuxer.aacSampleRate(Double(par.pointee.sample_rate)))
        decoder = try FFmpegAudioDecoder(parameters: par, timeBase: hub.demuxer.timeBase(streamIndex),
                                         channels: channels, sampleRate: rate, planar: true)
        guard let codec = avcodec_find_encoder(AV_CODEC_ID_AAC), let ctx = avcodec_alloc_context3(codec) else {
            throw MediaEngineError.encoderUnavailable("AAC")
        }
        encoder = ctx
        ctx.pointee.sample_fmt = AV_SAMPLE_FMT_FLTP
        ctx.pointee.sample_rate = Int32(rate)
        av_channel_layout_default(&ctx.pointee.ch_layout, Int32(channels))
        ctx.pointee.bit_rate = channels >= 6 ? 384_000 : (channels == 1 ? 128_000 : 256_000)
        ctx.pointee.time_base = AVRational(num: 1, den: Int32(rate))
        ctx.pointee.flags |= AV_CODEC_FLAG_GLOBAL_HEADER
        try ffCheck(avcodec_open2(ctx, codec, nil), "Opening AAC encoder")
        self.hub = hub
        self.streamIndex = streamIndex
        self.muxer = muxer
        self.offset = offset
        fifo = Array(repeating: [], count: channels)
        outputStream = try muxer.addEncodedStream(from: ctx, language: language)
    }

    deinit { avcodec_free_context(&encoder) }

    private var frameSize: Int { Int(encoder?.pointee.frame_size ?? 1024) }

    func peekTime() throws -> CMTime? {
        while packets.isEmpty {
            if drained { return nil }
            try produce()
        }
        guard let first = packets.first, let encoder else { return nil }
        return cmTime(first.pts, encoder.pointee.time_base)
    }

    func writeNext() throws {
        guard !packets.isEmpty, let encoder else { return }
        let p = packets.removeFirst()
        try muxer.writePacket(p, stream: outputStream, timeBase: encoder.pointee.time_base, offset: .zero)
    }

    func finish() throws {}

    private func produce() throws {
        guard let encoder else { return }
        if let source = try hub.next(for: streamIndex) {
            for chunk in try decoder.decode(source) { try append(chunk) }
        } else {
            for chunk in try decoder.decode(nil) { try append(chunk) }
            try encodeAvailable(flush: true)
            _ = avcodec_send_frame(encoder, nil)
            try receive()
            drained = true
            return
        }
        try encodeAvailable(flush: false)
    }

    private func append(_ chunk: AudioChunk) throws {
        // The chunk's place on the output timeline (offset removed), in encoder sample units.
        let start = CMTimeConvertScale(CMTimeSubtract(chunk.pts, offset), timescale: Int32(decoder.outputRate), method: .roundHalfAwayFromZero).value
        if let next = nextPTS {
            // The decoder moves its clock only for real gaps (over 0.1 s). Finish the frame before the gap with silence
            // and carry on at the right time; without this the sound after a gap runs early for the rest of the file.
            if start - (next + Int64(fifo[0].count)) > Int64(decoder.outputRate / 10) {
                let partial = fifo[0].count % frameSize
                if partial > 0 {
                    for c in fifo.indices { fifo[c].append(contentsOf: repeatElement(0, count: frameSize - partial)) }
                }
                try encodeAvailable(flush: false)
                nextPTS = max(start, nextPTS ?? start)
            }
        } else {
            nextPTS = start
        }
        for (c, plane) in chunk.planes.enumerated() where c < fifo.count {
            plane.withUnsafeBytes { raw in fifo[c].append(contentsOf: raw.bindMemory(to: Float.self)) }
        }
    }

    private func encodeAvailable(flush: Bool) throws {
        guard let encoder else { return }
        let size = frameSize
        while fifo[0].count >= size || (flush && !fifo[0].isEmpty) {
            let count = min(size, fifo[0].count)
            frame.unref()
            frame.pointer.pointee.nb_samples = Int32(count)
            frame.pointer.pointee.format = AV_SAMPLE_FMT_FLTP.rawValue
            frame.pointer.pointee.sample_rate = encoder.pointee.sample_rate
            try ffCheck(av_channel_layout_copy(&frame.pointer.pointee.ch_layout, &encoder.pointee.ch_layout), "Audio layout")
            try ffCheck(av_frame_get_buffer(frame.pointer, 0), "Audio frame")
            for c in 0..<fifo.count {
                guard let dst = rf_frame_data(frame.pointer, Int32(c)) else { continue }
                fifo[c].withUnsafeBytes { src in
                    UnsafeMutableRawPointer(dst).copyMemory(from: src.baseAddress!, byteCount: count * MemoryLayout<Float>.size)
                }
                fifo[c].removeFirst(count)
            }
            let pts = nextPTS ?? 0
            frame.pointer.pointee.pts = pts
            nextPTS = pts + Int64(count)
            try ffCheck(avcodec_send_frame(encoder, frame.pointer), "Encoding audio")
            try receive()
        }
    }

    private func receive() throws {
        guard let encoder else { return }
        while true {
            let status = avcodec_receive_packet(encoder, packet.pointer)
            if status == FFmpegError.eagain || status == FFmpegError.eof { return }
            try ffCheck(status, "Receiving audio packet")
            packets.append(FFPacket(moving: packet.pointer))
        }
    }
}
