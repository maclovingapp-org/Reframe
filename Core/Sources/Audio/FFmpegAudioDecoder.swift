internal import CFFmpeg
import AVFoundation
import CoreMedia

/// A block of decoded, resampled PCM audio.
struct AudioChunk {
    /// Interleaved samples (packed formats) or one buffer per channel (planar formats).
    var planes: [Data]
    var frameCount: Int
    var pts: CMTime
}

/// Decodes one audio stream with libavcodec and converts it with libswresample to a
/// fixed sample format, channel count and rate. Timestamps are kept sample-accurate.
final class FFmpegAudioDecoder {
    private var context: UnsafeMutablePointer<AVCodecContext>?
    private var resampler: OpaquePointer?
    private let frame = FFFrame()
    private let timeBase: AVRational
    let outputChannels: Int
    let outputRate: Int
    let outputFormat: AVSampleFormat
    private var nextSample: Int64?
    private var configuredInput: (Int32, Int32, Int32)?

    init(parameters par: UnsafePointer<AVCodecParameters>, timeBase: AVRational, channels: Int, sampleRate: Int, planar: Bool) throws {
        _ = FFmpegRuntime.configure
        self.timeBase = timeBase
        outputChannels = channels
        outputRate = sampleRate
        outputFormat = planar ? AV_SAMPLE_FMT_FLTP : AV_SAMPLE_FMT_FLT
        guard let codec = avcodec_find_decoder(par.pointee.codec_id) else {
            throw MediaEngineError.unsupportedCodec(String(cString: avcodec_get_name(par.pointee.codec_id)))
        }
        guard let ctx = avcodec_alloc_context3(codec) else { throw MediaEngineError.resourceAllocation("audio decoder") }
        context = ctx
        try ffCheck(avcodec_parameters_to_context(ctx, par), "Configuring audio decoder")
        ctx.pointee.pkt_timebase = timeBase
        try ffCheck(avcodec_open2(ctx, codec, nil), "Opening audio decoder")
    }

    deinit {
        swr_free(&resampler)
        avcodec_free_context(&context)
    }

    /// Output channel count for a source: mono, stereo and 5.1 are preserved; other
    /// layouts are mixed to stereo.
    static func preferredChannels(for source: Int) -> Int {
        switch source {
        case 1: 1
        case 6: 6
        default: 2
        }
    }

    func decode(_ packet: FFPacket?) throws -> [AudioChunk] {
        guard let context else { return [] }
        var chunks: [AudioChunk] = []
        let status = avcodec_send_packet(context, packet?.pointer)
        if status < 0 && status != FFmpegError.eagain && status != FFmpegError.eof {
            // Skip corrupt audio packets instead of failing the whole job.
            return []
        }
        while true {
            let r = avcodec_receive_frame(context, frame.pointer)
            if r == FFmpegError.eagain || r == FFmpegError.eof { break }
            if r < 0 { break }
            defer { frame.unref() }
            if let chunk = try convert(frame.pointer) { chunks.append(chunk) }
        }
        if packet == nil, let tail = try flushResampler() { chunks.append(tail) }
        return chunks
    }

    func reset() {
        if let context { avcodec_flush_buffers(context) }
        swr_free(&resampler)
        configuredInput = nil
        nextSample = nil
    }

    private func configureResampler(for f: UnsafeMutablePointer<AVFrame>) throws {
        let key = (f.pointee.format, f.pointee.sample_rate, f.pointee.ch_layout.nb_channels)
        if let configuredInput, configuredInput == key, resampler != nil { return }
        swr_free(&resampler)
        var inLayout = AVChannelLayout()
        if f.pointee.ch_layout.order == AV_CHANNEL_ORDER_UNSPEC || av_channel_layout_check(&f.pointee.ch_layout) == 0 {
            av_channel_layout_default(&inLayout, max(1, f.pointee.ch_layout.nb_channels))
        } else {
            try ffCheck(av_channel_layout_copy(&inLayout, &f.pointee.ch_layout), "Copying channel layout")
        }
        var outLayout = AVChannelLayout()
        av_channel_layout_default(&outLayout, Int32(outputChannels))
        defer {
            av_channel_layout_uninit(&inLayout)
            av_channel_layout_uninit(&outLayout)
        }
        var swr: OpaquePointer?
        try ffCheck(swr_alloc_set_opts2(&swr, &outLayout, outputFormat, Int32(outputRate), &inLayout,
                                        AVSampleFormat(rawValue: f.pointee.format), f.pointee.sample_rate, 0, nil),
                    "Configuring resampler")
        try ffCheck(swr_init(swr), "Initialising resampler")
        resampler = swr
        configuredInput = key
    }

    private func convert(_ f: UnsafeMutablePointer<AVFrame>) throws -> AudioChunk? {
        try configureResampler(for: f)
        // Establish/realign the timeline from the frame timestamp.
        var ts = f.pointee.best_effort_timestamp
        if ts == AV_NOPTS { ts = f.pointee.pts }
        if ts != AV_NOPTS {
            let sample = av_rescale_q(ts, timeBase, AVRational(num: 1, den: Int32(outputRate)))
            // Damaged files can hold any 64-bit number here; a time past a few thousand years isn't one.
            if sample.magnitude < 1 << 52, nextSample == nil || abs(sample - nextSample!) > Int64(outputRate / 10) {
                nextSample = sample
            }
        }
        if nextSample == nil { nextSample = 0 }
        let inputCount = f.pointee.nb_samples
        let capacity = swr_get_out_samples(resampler, inputCount)
        guard capacity > 0 else { return nil }
        let produced = try runResampler(input: f.pointee.extended_data, inputCount: inputCount, capacity: capacity)
        return produced
    }

    private func flushResampler() throws -> AudioChunk? {
        guard resampler != nil else { return nil }
        let capacity = swr_get_out_samples(resampler, 0)
        guard capacity > 0 else { return nil }
        return try runResampler(input: nil, inputCount: 0, capacity: capacity)
    }

    private func runResampler(input: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?, inputCount: Int32, capacity: Int32) throws -> AudioChunk? {
        let planar = outputFormat == AV_SAMPLE_FMT_FLTP
        let planeCount = planar ? outputChannels : 1
        let bytesPerPlane = Int(capacity) * MemoryLayout<Float>.size * (planar ? 1 : outputChannels)
        var buffers = (0..<planeCount).map { _ in UnsafeMutablePointer<UInt8>.allocate(capacity: bytesPerPlane) }
        defer { buffers.forEach { $0.deallocate() } }
        let converted: Int32 = buffers.withUnsafeMutableBufferPointer { ptrs in
            ptrs.baseAddress!.withMemoryRebound(to: UnsafeMutablePointer<UInt8>?.self, capacity: planeCount) { out in
                let inPtr = input.map { UnsafeMutableRawPointer($0).assumingMemoryBound(to: UnsafePointer<UInt8>?.self) }
                return swr_convert(resampler, out, capacity, inPtr, inputCount)
            }
        }
        try ffCheck(converted, "Resampling audio")
        guard converted > 0 else { return nil }
        let used = Int(converted) * MemoryLayout<Float>.size * (planar ? 1 : outputChannels)
        let planes = buffers.map { Data(bytes: $0, count: used) }
        let start = nextSample ?? 0
        nextSample = start + Int64(converted)
        return AudioChunk(planes: planes, frameCount: Int(converted), pts: CMTime(value: start, timescale: CMTimeScale(outputRate)))
    }

    // MARK: Core Media bridging

    private var cachedFormat: CMAudioFormatDescription?

    /// Wraps an interleaved float chunk in an LPCM `CMSampleBuffer`.
    func sampleBuffer(for chunk: AudioChunk, offset: CMTime) throws -> CMSampleBuffer {
        precondition(outputFormat == AV_SAMPLE_FMT_FLT)
        if cachedFormat == nil {
            var asbd = AudioStreamBasicDescription(
                mSampleRate: Float64(outputRate), mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                mBytesPerPacket: UInt32(4 * outputChannels), mFramesPerPacket: 1,
                mBytesPerFrame: UInt32(4 * outputChannels), mChannelsPerFrame: UInt32(outputChannels),
                mBitsPerChannel: 32, mReserved: 0)
            var layout = AudioChannelLayout()
            layout.mChannelLayoutTag = outputChannels == 1 ? kAudioChannelLayoutTag_Mono
                : (outputChannels == 6 ? kAudioChannelLayoutTag_MPEG_5_1_A : kAudioChannelLayoutTag_Stereo)
            var format: CMAudioFormatDescription?
            let status = CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd,
                                                        layoutSize: MemoryLayout<AudioChannelLayout>.size, layout: &layout,
                                                        magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                                        formatDescriptionOut: &format)
            guard status == noErr, let format else { throw MediaEngineError.audioFailed("PCM format (\(status))") }
            cachedFormat = format
        }
        let data = chunk.planes[0]
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: data.count,
                                                        blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                                                        dataLength: data.count, flags: kCMBlockBufferAssureMemoryNowFlag,
                                                        blockBufferOut: &block)
        guard status == noErr, let block else { throw MediaEngineError.resourceAllocation("audio block") }
        status = data.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count) }
        guard status == noErr else { throw MediaEngineError.resourceAllocation("audio data") }
        var sample: CMSampleBuffer?
        status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: cachedFormat!, sampleCount: chunk.frameCount,
            presentationTimeStamp: CMTimeSubtract(chunk.pts, offset), packetDescriptions: nil, sampleBufferOut: &sample)
        guard status == noErr, let sample else { throw MediaEngineError.audioFailed("PCM sample (\(status))") }
        return sample
    }
}
