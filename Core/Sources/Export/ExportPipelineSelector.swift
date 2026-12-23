internal import CFFmpeg
import Foundation

public struct AudioTrackPlan: Sendable, Hashable, Identifiable {
    public enum Action: String, Sendable, Hashable {
        /// Compressed packets copied unchanged.
        case copy
        /// Encoded to AAC by AVFoundation.
        case aac
        /// Encoded to Apple Lossless by AVFoundation (lossless sources into MP4/MOV).
        case alac
        /// Encoded to AAC by FFmpeg (FFmpeg-muxed outputs).
        case ffmpegAAC
    }

    public var sourceIndex: Int
    public var action: Action
    public var explanation: String?
    public var id: Int { sourceIndex }
}

/// The processing route chosen for an export, explained in user terms.
public struct ExportPlan: Sendable {
    public enum Pipeline: String, Sendable {
        /// AVFoundation decode → GPU crop → VideoToolbox encode → native muxing.
        case nativeApple
        /// FFmpeg demux → VideoToolbox decode → GPU crop → encode.
        case hybridHardware
        /// FFmpeg demux + software decode → GPU crop → encode.
        case softwareDecode
    }

    public var pipeline: Pipeline
    public var decodeBackend: DecodeBackend
    public var encoderIsHardware: Bool
    public var encoderIsLibavcodec: Bool
    public var encoderName: String
    public var usesNativeMuxer: Bool
    public var frameFormat: FrameFormat
    public var cropSize: PixelSize
    public var outputSize: PixelSize
    public var audio: [AudioTrackPlan]
    public var subtitleStreams: [Int]
    public var notes: [String]
    public var warnings: [String]

    public var isScaling: Bool { cropSize != outputSize }

    /// e.g. "Hardware decode → GPU crop → Hardware HEVC encode → MP4"
    public var summary: String {
        let decode = decodeBackend.isHardwareAccelerated ? "Hardware decode" : "Software decode"
        let encode = "\(encoderIsHardware ? "Hardware" : "Software") \(encoderName) encode"
        return "\(decode) → GPU crop\(isScaling ? " + scale" : "") → \(encode)"
    }
}

public enum ExportPipelineSelector {
    public static func plan(for request: ExportRequest, capabilities: HardwareCapabilities = .current) throws -> ExportPlan {
        _ = FFmpegRuntime.configure
        guard let stream = request.videoStream else { throw MediaEngineError.decoderFailed("No video stream") }
        let config = request.configuration
        let media = request.media
        var notes: [String] = []
        var warnings: [String] = []

        guard config.container.supportedCodecs.contains(config.codec) else {
            throw MediaEngineError.unsupportedCodec("\(config.codec.displayName) in \(config.container.displayName)")
        }
        guard let encoder = capabilities.encoders[config.codec], encoder.isAvailable else {
            throw MediaEngineError.encoderUnavailable(config.codec.displayName)
        }

        let nativeDecode = media.nativelyDecodableVideoStreams.contains(stream.index)
        let decodeBackend: DecodeBackend = nativeDecode ? .avFoundation
            : (config.preferHardwareDecoding && VideoToolboxDecoder.supports(codecID: stream.codecID) ? .ffmpegVideoToolbox : .ffmpegSoftware)
        let pipeline: ExportPlan.Pipeline = nativeDecode ? .nativeApple : (decodeBackend == .ffmpegVideoToolbox ? .hybridHardware : .softwareDecode)

        let format = VideoEncoderSettings.inputFormat(for: config.codec, source: stream, preserveHDR: true)
        let wantsHardware = config.hardwareEncoding == .automatic
        let useLibavcodec = config.codec == .vp9 || config.codec == .theora || (config.codec == .av1 && !(encoder.hardware && wantsHardware))
        let hardwareEncode = !useLibavcodec && encoder.hardware && wantsHardware
        let nativeMuxer = config.container != .mkv && [.h264, .hevc, .proRes].contains(config.codec)

        // Output dimensions: native crop unless scaling was requested. 4:2:x codecs need
        // even dimensions; the crop editor already keeps them even.
        let crop = request.crop
        var output = config.outputSize ?? crop.size
        output = PixelSize(width: max(16, output.width - output.width % 2), height: max(16, output.height - output.height % 2))
        if output != crop.size {
            notes.append("Scaled from \(crop.size) to \(output) with high-quality GPU scaling.")
        }

        if useLibavcodec {
            switch config.codec {
            case .av1: notes.append("This Mac has no hardware AV1 encoder; SVT-AV1 software encoding is used (slower).")
            case .theora: notes.append("Theora is encoded in software with libtheora.")
            default: notes.append("VP9 is encoded in software with libvpx (slower than hardware codecs).")
            }
        } else if !hardwareEncode {
            notes.append(wantsHardware ? "No hardware \(config.codec.displayName) encoder is available; Apple’s software encoder is used."
                                       : "Software encoding was selected in Advanced settings.")
        }

        if config.codec.requiresConstantFrameRate && config.frameRate == nil && stream.isVariableFrameRate {
            notes.append("Theora uses a constant frame rate; the variable-rate source is retimed to \(String(format: "%g", stream.frameRate)) fps.")
        }

        // Colour / HDR.
        if stream.isHDR {
            if !config.codec.supportsHighBitDepth {
                warnings.append("\(config.codec.displayName) is limited to 8-bit. The HDR transfer is kept, but highlights may band. Choose HEVC, ProRes or AV1 to preserve HDR fully.")
            } else if !config.preserveHDR {
                warnings.append("HDR mastering metadata will be omitted. Players may display highlights less accurately.")
            }
            if stream.hasDolbyVision {
                notes.append("Dolby Vision dynamic metadata isn’t carried over; the HDR10/HLG base layer is exported.")
            }
        } else if stream.bitDepth > 8 && !config.codec.supportsHighBitDepth {
            warnings.append("\(config.codec.displayName) output is 8-bit; the \(stream.bitDepth)-bit source will be reduced to 8-bit.")
        }
        if stream.chroma == .yuv422 || stream.chroma == .yuv444, config.codec != .proRes {
            notes.append("\(stream.chroma.rawValue) chroma is converted to 4:2:0 for \(config.codec.displayName).")
        }

        // Audio.
        var audioPlans: [AudioTrackPlan] = []
        let selected: [AudioStreamInfo]
        switch config.audio {
        case .allTracks: selected = media.audioStreams
        case .primaryTrack: selected = [media.audioStreams.first(where: \.isDefault) ?? media.audioStreams.first].compactMap { $0 }
        case .none: selected = []
        }
        let muxerFormat = nativeMuxer ? nil : av_guess_format(config.container == .mkv ? "matroska" : "mp4", nil, nil)
        for audio in selected {
            let codec = audio.codecName
            let friendly = audio.codecLongName
            let lossless = ["flac", "alac", "truehd", "wavpack", "tta", "mlp"].contains(codec) || codec.hasPrefix("pcm_")
            if nativeMuxer {
                if nativeDecode {
                    let passthrough = ["aac", "alac", "ac3", "eac3"].contains(codec) || (codec.hasPrefix("pcm_") && config.container == .mov)
                    if passthrough {
                        audioPlans.append(AudioTrackPlan(sourceIndex: audio.index, action: .copy, explanation: nil))
                    } else if lossless {
                        audioPlans.append(AudioTrackPlan(sourceIndex: audio.index, action: .alac,
                                                         explanation: "\(friendly) → Apple Lossless (lossless conversion)"))
                    } else {
                        audioPlans.append(AudioTrackPlan(sourceIndex: audio.index, action: .aac,
                                                         explanation: "\(friendly) → AAC (\(config.container.displayName) can’t store \(friendly))"))
                    }
                } else if codec == "aac" && audio.channels > 0 {
                    audioPlans.append(AudioTrackPlan(sourceIndex: audio.index, action: .copy, explanation: nil))
                } else if lossless {
                    audioPlans.append(AudioTrackPlan(sourceIndex: audio.index, action: .alac,
                                                     explanation: "\(friendly) → Apple Lossless (lossless conversion)"))
                } else {
                    audioPlans.append(AudioTrackPlan(sourceIndex: audio.index, action: .aac,
                                                     explanation: "\(friendly) → AAC (\(config.container.displayName) can’t store \(friendly))"))
                }
            } else {
                let id = AVCodecID(rawValue: UInt32(bitPattern: audio.codecID))
                if let muxerFormat, avformat_query_codec(muxerFormat, id, FF_COMPLIANCE_NORMAL) == 1 {
                    audioPlans.append(AudioTrackPlan(sourceIndex: audio.index, action: .copy, explanation: nil))
                } else {
                    audioPlans.append(AudioTrackPlan(sourceIndex: audio.index, action: .ffmpegAAC,
                                                     explanation: "\(friendly) → AAC (\(config.container.displayName) can’t store \(friendly))"))
                }
            }
            if audio.channels > 2 && audio.channels != 6,
               audioPlans.last?.action == .aac || audioPlans.last?.action == .ffmpegAAC {
                notes.append("\(audio.channels)-channel audio is mixed down to stereo for AAC.")
            }
        }
        if media.audioStreams.isEmpty == false && selected.isEmpty {
            notes.append("Audio will not be included.")
        }

        // Subtitles.
        var subtitleStreams: [Int] = []
        if !media.subtitleStreams.isEmpty {
            if config.container == .mkv && config.includeSubtitles, let mkv = av_guess_format("matroska", nil, nil) {
                let text = media.subtitleStreams.filter {
                    $0.isTextBased && avformat_query_codec(mkv, AVCodecID(rawValue: UInt32(bitPattern: $0.codecID)), FF_COMPLIANCE_NORMAL) == 1
                }
                subtitleStreams = text.map(\.index)
                let skipped = media.subtitleStreams.count - text.count
                if !text.isEmpty { notes.append("\(text.count) text subtitle track\(text.count == 1 ? "" : "s") will be copied.") }
                if skipped > 0 {
                    notes.append("\(skipped) image-based subtitle track\(skipped == 1 ? "" : "s") can’t follow the crop and won’t be exported.")
                }
            } else if config.container != .mkv {
                notes.append("Subtitles aren’t exported to \(config.container.displayName). Choose MKV to keep text subtitles.")
            } else {
                notes.append("Subtitles won’t be exported.")
            }
        }
        if media.chapterCount > 0 && config.container == .mkv {
            notes.append("Chapters are preserved.")
        }

        return ExportPlan(
            pipeline: pipeline, decodeBackend: decodeBackend, encoderIsHardware: hardwareEncode,
            encoderIsLibavcodec: useLibavcodec, encoderName: config.codec == .proRes ? "ProRes" : config.codec.displayName.components(separatedBy: " ").first!,
            usesNativeMuxer: nativeMuxer, frameFormat: format, cropSize: crop.size, outputSize: output, audio: audioPlans,
            subtitleStreams: subtitleStreams, notes: notes, warnings: warnings)
    }
}
