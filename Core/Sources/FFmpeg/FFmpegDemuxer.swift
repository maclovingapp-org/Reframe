internal import CFFmpeg
import Foundation
import CoreMedia

/// Container demuxing through libavformat. Used for formats AVFoundation cannot open
/// (MKV, WebM, AVI, FLV, …) and for stream-copying audio into FFmpeg-muxed outputs.
///
/// Not thread-safe: confine each instance to one queue.
final class FFmpegDemuxer {
    private(set) var context: UnsafeMutablePointer<AVFormatContext>?
    private let interruptFlag: UnsafeMutablePointer<Int32>
    let url: URL

    /// Every demuxer except the ones that open other files named inside the file (playlists, manifests, image
    /// patterns). FFmpeg goes by content, so a "movie.mkv" could be a playlist that pulls in someone's other videos.
    static let selfContainedFormats: String = {
        let blocked: Set<String> = ["concat", "concatf", "hls", "dash", "imf", "image2", "webm_dash_manifest", "sdp", "rtsp"]
        var names: [String] = []
        var state: UnsafeMutableRawPointer?
        while let format = av_demuxer_iterate(&state) {
            guard let name = ffString(format.pointee.name) else { continue }
            if name.split(separator: ",").allSatisfy({ !blocked.contains(String($0)) }) { names.append(name) }
        }
        return names.joined(separator: ",")
    }()

    init(url: URL, analyzeStreams: Bool = true) throws {
        _ = FFmpegRuntime.configure
        self.url = url
        interruptFlag = rf_atomic_flag_create()
        var ctx = avformat_alloc_context()
        guard ctx != nil else { throw FFmpegError(rf_error_enomem(), "Allocating demuxer") }
        rf_install_interrupt(ctx, interruptFlag)
        var options: OpaquePointer?
        // Generous probing so files with late-starting streams or odd timestamps are detected.
        av_dict_set(&options, "probesize", "50000000", 0)
        av_dict_set(&options, "analyzeduration", "20000000", 0)
        av_dict_set(&options, "protocol_whitelist", "file", 0)
        av_dict_set(&options, "format_whitelist", Self.selfContainedFormats, 0)
        let status = url.withUnsafeFileSystemRepresentation { path in
            avformat_open_input(&ctx, path, nil, &options)
        }
        av_dict_free(&options)
        // On failure libavformat frees the context; `deinit` (which still runs for a
        // throwing class initializer) releases the interrupt flag.
        guard status >= 0, let opened = ctx else {
            throw FFmpegError(status, "Opening \(url.lastPathComponent)")
        }
        context = opened
        if analyzeStreams {
            let infoStatus = avformat_find_stream_info(opened, nil)
            if infoStatus < 0 {
                close()
                throw FFmpegError(infoStatus, "Reading stream information")
            }
        }
    }

    deinit {
        close()
        av_free(interruptFlag)
    }

    func close() {
        if context != nil {
            avformat_close_input(&context)
        }
    }

    /// Aborts any blocking I/O (callable from any thread).
    func interrupt() { rf_atomic_flag_set(interruptFlag, 1) }

    var streamCount: Int { Int(context?.pointee.nb_streams ?? 0) }

    func stream(_ index: Int) -> UnsafeMutablePointer<AVStream>? {
        guard let context, index >= 0, index < streamCount else { return nil }
        return context.pointee.streams[index]
    }

    func codecParameters(_ index: Int) -> UnsafeMutablePointer<AVCodecParameters>? {
        stream(index)?.pointee.codecpar
    }

    func timeBase(_ index: Int) -> AVRational {
        stream(index)?.pointee.time_base ?? AVRational(num: 1, den: 1)
    }

    /// Only packets of `streams` are returned; others are discarded inside libavformat.
    func select(streams: Set<Int>) {
        for i in 0..<streamCount {
            stream(i)?.pointee.discard = streams.contains(i) ? AVDISCARD_DEFAULT : AVDISCARD_ALL
        }
    }

    /// Reads the next packet. Returns `nil` at end of file.
    func readPacket() throws -> FFPacket? {
        guard let context else { return nil }
        let packet = FFPacket()
        while true {
            let status = av_read_frame(context, packet.pointer)
            if status >= 0 { return packet }
            if status == FFmpegError.eof { return nil }
            if status == FFmpegError.eagain { continue }
            // A corrupt packet in the middle of a file should not end processing if the
            // container can continue; libavformat reports real EOF via AVERROR_EOF.
            if context.pointee.pb != nil, avio_feof(context.pointee.pb) != 0 { return nil }
            throw FFmpegError(status, "Reading packet")
        }
    }

    /// Seeks so that the next packet of `streamIndex` is the keyframe at or before `time`.
    func seek(streamIndex: Int, to time: CMTime) throws {
        guard let context else { return }
        let tb = timeBase(streamIndex)
        var target = ffTimestamp(time, tb)
        if let start = stream(streamIndex)?.pointee.start_time, start != AV_NOPTS, target != AV_NOPTS {
            target = max(target, start)
        }
        var status = av_seek_frame(context, Int32(streamIndex), target, AVSEEK_FLAG_BACKWARD)
        if status < 0 {
            // Some demuxers (e.g. raw streams) can only seek by byte or any frame.
            status = av_seek_frame(context, Int32(streamIndex), target, AVSEEK_FLAG_BACKWARD | AVSEEK_FLAG_ANY)
        }
        if status < 0 {
            status = avformat_seek_file(context, Int32(streamIndex), Int64.min, target, target, 0)
        }
        try ffCheck(status, "Seeking")
    }

    /// The stream's start time, if known.
    func startTime(_ index: Int) -> CMTime {
        guard let s = stream(index), s.pointee.start_time != AV_NOPTS else { return .zero }
        return cmTime(s.pointee.start_time, s.pointee.time_base)
    }
}
