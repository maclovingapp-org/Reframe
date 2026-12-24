internal import CFFmpeg
import AVFoundation
import Foundation

public enum MediaProbeError: Error, LocalizedError, Sendable {
    case notMedia(String)
    case noVideo(String)
    case unreadable(String, underlying: String)

    public var errorDescription: String? {
        switch self {
        case let .notMedia(name): "“\(name)” isn’t a video file Reframe can read."
        case let .noVideo(name): "“\(name)” doesn’t contain a video track."
        case let .unreadable(name, underlying): "“\(name)” couldn’t be opened. \(underlying)"
        }
    }
}

/// Inspects media files by content (not file extension).
public enum MediaProbe {
    /// Probes a file: container, streams, colour, HDR, rotation, timing, and whether
    /// AVFoundation can handle it natively.
    public static func probe(url: URL) async throws -> MediaInfo {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        var info = try probeWithFFmpeg(url: url)
        guard !info.videoStreams.isEmpty else { throw MediaProbeError.noVideo(url.lastPathComponent) }

        let native = await nativeSupport(url: url, info: info)
        info.nativelyDecodableVideoStreams = native
        if let primary = info.primaryVideoStream {
            info.isNativelySupported = native.contains(primary.index)
        }
        return info
    }

    // MARK: - FFmpeg

    static func probeWithFFmpeg(url: URL) throws -> MediaInfo {
        let demuxer: FFmpegDemuxer
        do {
            demuxer = try FFmpegDemuxer(url: url)
        } catch let error as FFmpegError {
            if error.code == rf_error_einval() || error.message.localizedCaseInsensitiveContains("invalid data") {
                throw MediaProbeError.notMedia(url.lastPathComponent)
            }
            throw MediaProbeError.unreadable(url.lastPathComponent, underlying: error.message)
        }
        guard let ctx = demuxer.context else { throw MediaProbeError.notMedia(url.lastPathComponent) }

        var videos: [VideoStreamInfo] = []
        var audios: [AudioStreamInfo] = []
        var subtitles: [SubtitleStreamInfo] = []

        for i in 0..<demuxer.streamCount {
            guard let stream = demuxer.stream(i), let par = stream.pointee.codecpar else { continue }
            let disposition = stream.pointee.disposition
            let codecID = par.pointee.codec_id
            let descriptor = avcodec_descriptor_get(codecID)
            let codecName = ffString(avcodec_get_name(codecID)) ?? "unknown"
            let longName = ffString(descriptor?.pointee.long_name) ?? codecName
            let title = ffMetadata(stream.pointee.metadata, "title")
            let language = ffMetadata(stream.pointee.metadata, "language").flatMap { $0 == "und" ? nil : $0 }
            let isDefault = disposition & AV_DISPOSITION_DEFAULT != 0

            switch par.pointee.codec_type {
            case AVMEDIA_TYPE_VIDEO:
                // Cover art and thumbnails are stored as video streams; they are not videos.
                if disposition & AV_DISPOSITION_ATTACHED_PIC != 0 { continue }
                if codecID == AV_CODEC_ID_NONE || par.pointee.width <= 0 || par.pointee.height <= 0 { continue }
                videos.append(videoInfo(ctx: ctx, stream: stream, par: par, codecName: codecName, longName: longName,
                                        title: title, language: language, isDefault: isDefault))
            case AVMEDIA_TYPE_AUDIO:
                var layoutName = [CChar](repeating: 0, count: 64)
                av_channel_layout_describe(&par.pointee.ch_layout, &layoutName, layoutName.count)
                audios.append(AudioStreamInfo(
                    index: i, trackID: Int(stream.pointee.id), codecID: Int32(bitPattern: codecID.rawValue),
                    codecName: codecName, codecLongName: AudioCodecNames.friendly(codecName) ?? longName,
                    sampleRate: Int(par.pointee.sample_rate), channels: Int(par.pointee.ch_layout.nb_channels),
                    channelLayoutName: AudioCodecNames.layout(layoutName.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }, channels: Int(par.pointee.ch_layout.nb_channels)),
                    bitRate: par.pointee.bit_rate, title: title, language: language, isDefault: isDefault))
            case AVMEDIA_TYPE_SUBTITLE:
                let props = descriptor?.pointee.props ?? 0
                subtitles.append(SubtitleStreamInfo(
                    index: i, codecID: Int32(bitPattern: codecID.rawValue), codecName: codecName,
                    isTextBased: props & AV_CODEC_PROP_TEXT_SUB != 0, language: language, title: title))
            default:
                continue
            }
        }

        // Prefer an explicitly default video stream; otherwise the first.
        if !videos.contains(where: \.isDefault), !videos.isEmpty { videos[0].isDefault = true }

        var duration = ctx.pointee.duration != AV_NOPTS ? Double(ctx.pointee.duration) / Double(AV_TIME_BASE) : 0
        var reliable = duration > 0
        if !reliable, let v = videos.first, let s = demuxer.stream(v.index), s.pointee.duration != AV_NOPTS {
            duration = Double(s.pointee.duration) * s.pointee.time_base.double
            reliable = duration > 0
        }
        if !reliable, let v = videos.first {
            duration = estimateDuration(demuxer: demuxer, streamIndex: v.index)
        }
        let start = ctx.pointee.start_time != AV_NOPTS ? Double(ctx.pointee.start_time) / Double(AV_TIME_BASE) : 0
        let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0

        return MediaInfo(
            url: url, fileSize: fileSize,
            containerName: ffString(ctx.pointee.iformat.pointee.name) ?? "unknown",
            containerLongName: ffString(ctx.pointee.iformat.pointee.long_name) ?? "",
            duration: duration, hasReliableDuration: reliable, startTime: start, bitRate: ctx.pointee.bit_rate,
            videoStreams: videos, audioStreams: audios, subtitleStreams: subtitles,
            chapterCount: Int(ctx.pointee.nb_chapters), isNativelySupported: false, nativelyDecodableVideoStreams: [])
    }

    private static func videoInfo(ctx: UnsafeMutablePointer<AVFormatContext>, stream: UnsafeMutablePointer<AVStream>,
                                  par: UnsafeMutablePointer<AVCodecParameters>, codecName: String, longName: String,
                                  title: String?, language: String?, isDefault: Bool) -> VideoStreamInfo {
        let p = par.pointee
        let pixFmt = AVPixelFormat(rawValue: p.format)
        let desc = av_pix_fmt_desc_get(pixFmt)
        var bitDepth = Int(p.bits_per_raw_sample)
        var chroma = ChromaSubsampling.other
        if let desc {
            if bitDepth <= 0 { bitDepth = Int(desc.pointee.comp.0.depth) }
            switch (desc.pointee.log2_chroma_w, desc.pointee.log2_chroma_h) {
            case (1, 1): chroma = .yuv420
            case (1, 0): chroma = .yuv422
            case (0, 0): chroma = desc.pointee.flags & UInt64(AV_PIX_FMT_FLAG_RGB) != 0 ? .other : .yuv444
            default: chroma = .other
            }
        }
        if bitDepth <= 0 { bitDepth = 8 }
        if chroma == .other && desc == nil { chroma = .yuv420 }

        // Orientation from the display matrix.
        var orientation = VideoOrientation.identity
        if let sd = av_packet_side_data_get(p.coded_side_data, p.nb_coded_side_data, AV_PKT_DATA_DISPLAYMATRIX),
           sd.pointee.size >= 36 {
            sd.pointee.data.withMemoryRebound(to: Int32.self, capacity: 9) { m in
                orientation = orientationFromDisplayMatrix(m)
            }
        }

        let sar = av_guess_sample_aspect_ratio(ctx, stream, nil)
        let pixelAspect = sar.isValid && sar.double > 0.1 && sar.double < 10 ? sar.double : 1

        let guessed = av_guess_frame_rate(ctx, stream, nil).double
        let average = stream.pointee.avg_frame_rate.double
        let real = stream.pointee.r_frame_rate.double
        let frameRate = guessed > 0 && guessed < 1000 ? guessed : (average > 0 ? average : 30)
        let isVFR = average > 0 && real > 0 && abs(average - real) / real > 0.02

        var hdr: HDRMetadata?
        if let sd = av_packet_side_data_get(p.coded_side_data, p.nb_coded_side_data, AV_PKT_DATA_MASTERING_DISPLAY_METADATA) {
            let m = UnsafeRawPointer(sd.pointee.data).assumingMemoryBound(to: AVMasteringDisplayMetadata.self).pointee
            var meta = hdr ?? HDRMetadata()
            if m.has_primaries != 0 {
                func chromaticity(_ r: AVRational) -> UInt16 { UInt16(clamping: Int((r.double * 50000).rounded())) }
                // FFmpeg order is R, G, B; the SEI/mdcv order is G, B, R.
                let dp = m.display_primaries
                meta.displayPrimaries = [chromaticity(dp.1.0), chromaticity(dp.1.1),
                                         chromaticity(dp.2.0), chromaticity(dp.2.1),
                                         chromaticity(dp.0.0), chromaticity(dp.0.1)]
                meta.whitePoint = [chromaticity(m.white_point.0), chromaticity(m.white_point.1)]
            }
            if m.has_luminance != 0 {
                meta.maxLuminance = UInt32(clamping: Int((m.max_luminance.double * 10000).rounded()))
                meta.minLuminance = UInt32(clamping: Int((m.min_luminance.double * 10000).rounded()))
            }
            meta.hasMasteringDisplay = m.has_primaries != 0 && m.has_luminance != 0
            hdr = meta
        }
        if let sd = av_packet_side_data_get(p.coded_side_data, p.nb_coded_side_data, AV_PKT_DATA_CONTENT_LIGHT_LEVEL) {
            let c = UnsafeRawPointer(sd.pointee.data).assumingMemoryBound(to: AVContentLightMetadata.self).pointee
            var meta = hdr ?? HDRMetadata()
            meta.maxContentLightLevel = UInt16(clamping: c.MaxCLL)
            meta.maxFrameAverageLightLevel = UInt16(clamping: c.MaxFALL)
            meta.hasContentLightLevel = true
            hdr = meta
        }
        let dolby = av_packet_side_data_get(p.coded_side_data, p.nb_coded_side_data, AV_PKT_DATA_DOVI_CONF) != nil

        let color = ColorDescription(
            primaries: Int(p.color_primaries.rawValue), transfer: Int(p.color_trc.rawValue),
            matrix: Int(p.color_space.rawValue),
            fullRange: p.color_range == AVCOL_RANGE_JPEG || [AV_PIX_FMT_YUVJ420P, AV_PIX_FMT_YUVJ422P, AV_PIX_FMT_YUVJ444P].contains(pixFmt))

        return VideoStreamInfo(
            index: Int(stream.pointee.index), trackID: Int(stream.pointee.id),
            codecID: Int32(bitPattern: p.codec_id.rawValue), codecName: codecName,
            codecLongName: VideoCodecNames.friendly(codecName) ?? longName,
            profileName: ffString(avcodec_profile_name(p.codec_id, p.profile)),
            storedSize: PixelSize(width: Int(p.width), height: Int(p.height)), orientation: orientation,
            pixelAspect: pixelAspect, frameRate: frameRate, averageFrameRate: average, isVariableFrameRate: isVFR,
            bitDepth: bitDepth, chroma: chroma, pixelFormatName: ffString(av_get_pix_fmt_name(pixFmt)) ?? "unknown",
            color: color, hdr: hdr, hasDolbyVision: dolby, bitRate: p.bit_rate, title: title, language: language,
            isDefault: isDefault)
    }

    /// Interprets an FFmpeg/QuickTime display matrix (16.16 fixed point, row-major).
    static func orientationFromDisplayMatrix(_ m: UnsafePointer<Int32>) -> VideoOrientation {
        var a = Double(m[0]), b = Double(m[1])
        let c = Double(m[3]), d = Double(m[4])
        let mirrored = a * d - b * c < 0
        if mirrored {
            // Remove the horizontal flip (negate the x basis) before reading the angle.
            a = -a
            b = -b
        }
        // QuickTime matrices map (x, y) -> (a x + c y, b x + d y); for a clockwise
        // rotation θ in a y-down space, a = cos θ and b = sin θ.
        let degrees = atan2(b, a) * 180 / .pi
        return VideoOrientation(rotation: VideoRotation(degreesClockwise: degrees), mirrored: mirrored)
    }

    /// For files whose container lacks a duration (common with streamed MKV/WebM), find
    /// the last timestamp near the end of the file.
    static func estimateDuration(demuxer: FFmpegDemuxer, streamIndex: Int) -> Double {
        guard let ctx = demuxer.context, let pb = ctx.pointee.pb else { return 0 }
        let size = avio_size(pb)
        guard size > 0 else { return 0 }
        let tb = demuxer.timeBase(streamIndex)
        let start = demuxer.stream(streamIndex)?.pointee.start_time ?? 0
        defer { _ = avformat_seek_file(ctx, -1, Int64.min, 0, 0, 0) }
        var lastEnd: Int64 = 0
        for back in [Int64(4 << 20), Int64(32 << 20), size] {
            let pos = max(0, size - back)
            guard avformat_seek_file(ctx, -1, Int64.min, pos, Int64.max, AVSEEK_FLAG_BYTE) >= 0 else { continue }
            var reads = 0
            while reads < 200_000, let packet = try? demuxer.readPacket() {
                reads += 1
                guard packet.streamIndex == streamIndex else { continue }
                let ts = packet.orderingTimestamp
                if ts != AV_NOPTS, ts < Int64.max / 4 { lastEnd = max(lastEnd, ts + min(max(packet.duration, 0), Int64.max / 4)) }
            }
            if lastEnd > 0 { break }
        }
        guard lastEnd > 0 else { return 0 }
        return max(0, Double(lastEnd) - (start == AV_NOPTS ? 0 : Double(start))) * tb.double
    }

    // MARK: - AVFoundation

    /// Returns FFmpeg stream indexes of the video tracks AVFoundation can decode.
    static func nativeSupport(url: URL, info: MediaInfo) async -> Set<Int> {
        // Only the QuickTime/MP4 family gives a reliable one-to-one track mapping and is
        // read natively by AVAssetReader.
        guard info.containerName.contains("mov") || info.containerName.contains("mp4") else { return [] }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard (try? await asset.load(.isReadable)) == true,
              let tracks = try? await asset.loadTracks(withMediaType: .video) else { return [] }
        var supported = Set<Int>()
        for track in tracks {
            guard (try? await track.load(.isDecodable)) == true,
                  (try? await track.load(.isPlayable)) == true else { continue }
            if let stream = info.videoStreams.first(where: { $0.trackID == Int(track.trackID) }) {
                supported.insert(stream.index)
            }
        }
        return supported
    }
}

enum VideoCodecNames {
    static func friendly(_ name: String) -> String? {
        switch name {
        case "h264": "H.264"
        case "hevc": "HEVC"
        case "av1": "AV1"
        case "vp9": "VP9"
        case "vp8": "VP8"
        case "prores": "Apple ProRes"
        case "mpeg2video": "MPEG-2"
        case "mpeg1video": "MPEG-1"
        case "mpeg4": "MPEG-4 Part 2"
        case "dnxhd": "Avid DNxHD/DNxHR"
        case "mjpeg": "Motion JPEG"
        case "theora": "Theora"
        case "wmv1", "wmv2", "wmv3": "Windows Media Video"
        case "vc1": "VC-1"
        case "flv1": "Sorenson Spark"
        case "h263": "H.263"
        default: nil
        }
    }
}

enum AudioCodecNames {
    static func friendly(_ name: String) -> String? {
        switch name {
        case "aac": "AAC"
        case "alac": "Apple Lossless"
        case "mp3", "mp3float": "MP3"
        case "opus": "Opus"
        case "vorbis": "Vorbis"
        case "ac3": "Dolby Digital"
        case "eac3": "Dolby Digital Plus"
        case "truehd": "Dolby TrueHD"
        case "dts": "DTS"
        case "flac": "FLAC"
        case "mp2": "MPEG Audio Layer II"
        case "wmav1", "wmav2", "wmapro": "Windows Media Audio"
        default: name.hasPrefix("pcm_") ? "PCM" : nil
        }
    }

    static func layout(_ described: String, channels: Int) -> String {
        switch described {
        case "mono": "Mono"
        case "stereo": "Stereo"
        case "5.1", "5.1(side)": "5.1"
        case "7.1", "7.1(wide)": "7.1"
        default: channels > 0 ? "\(channels) ch" : described
        }
    }
}
