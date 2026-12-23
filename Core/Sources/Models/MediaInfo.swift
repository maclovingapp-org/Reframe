import Foundation
import CoreMedia

/// Colour description of a video stream, using ISO/IEC 23091-2 (H.273) code points.
public struct ColorDescription: Hashable, Sendable, Codable {
    public var primaries: Int
    public var transfer: Int
    public var matrix: Int
    public var fullRange: Bool

    public init(primaries: Int = 2, transfer: Int = 2, matrix: Int = 2, fullRange: Bool = false) {
        self.primaries = primaries
        self.transfer = transfer
        self.matrix = matrix
        self.fullRange = fullRange
    }

    public static let unspecified = ColorDescription()

    public var isPQ: Bool { transfer == 16 }
    public var isHLG: Bool { transfer == 18 }
    public var isHDR: Bool { isPQ || isHLG }
    public var isWideGamut: Bool { primaries == 9 }

    public var primariesName: String {
        switch primaries {
        case 1: "Rec. 709"
        case 5, 6: "Rec. 601"
        case 9: "Rec. 2020"
        case 11: "DCI-P3"
        case 12: "Display P3"
        default: "Unspecified"
        }
    }

    public var transferName: String {
        switch transfer {
        case 1, 6, 14, 15: "Rec. 709"
        case 13: "sRGB"
        case 16: "PQ (HDR10)"
        case 18: "HLG"
        case 8: "Linear"
        default: "Unspecified"
        }
    }

    public var matrixName: String {
        switch matrix {
        case 1: "Rec. 709"
        case 5, 6: "Rec. 601"
        case 9: "Rec. 2020 NCL"
        case 10: "Rec. 2020 CL"
        case 0: "RGB"
        default: "Unspecified"
        }
    }

    /// Fills unspecified values with sensible defaults for the resolution, as players do.
    public func resolved(height: Int) -> ColorDescription {
        var c = self
        let hd = height > 576
        if c.primaries == 2 || c.primaries == 0 { c.primaries = hd ? 1 : 6 }
        if c.transfer == 2 || c.transfer == 0 { c.transfer = 1 }
        if c.matrix == 2 { c.matrix = hd ? 1 : 6 }
        return c
    }
}

/// HDR static metadata (SMPTE ST 2086 + CTA-861.3), in the units used by HEVC SEI messages.
public struct HDRMetadata: Hashable, Sendable, Codable {
    /// Display primaries G, B, R then white point, in 0.00002 units (x, y pairs).
    public var displayPrimaries: [UInt16]
    public var whitePoint: [UInt16]
    /// Luminance in 0.0001 cd/m².
    public var maxLuminance: UInt32
    public var minLuminance: UInt32
    public var maxContentLightLevel: UInt16
    public var maxFrameAverageLightLevel: UInt16
    public var hasMasteringDisplay: Bool
    public var hasContentLightLevel: Bool

    public init(displayPrimaries: [UInt16] = [], whitePoint: [UInt16] = [], maxLuminance: UInt32 = 0, minLuminance: UInt32 = 0,
                maxContentLightLevel: UInt16 = 0, maxFrameAverageLightLevel: UInt16 = 0,
                hasMasteringDisplay: Bool = false, hasContentLightLevel: Bool = false) {
        self.displayPrimaries = displayPrimaries
        self.whitePoint = whitePoint
        self.maxLuminance = maxLuminance
        self.minLuminance = minLuminance
        self.maxContentLightLevel = maxContentLightLevel
        self.maxFrameAverageLightLevel = maxFrameAverageLightLevel
        self.hasMasteringDisplay = hasMasteringDisplay
        self.hasContentLightLevel = hasContentLightLevel
    }

    /// 24-byte big-endian mastering display colour volume payload (as in HEVC SEI / mdcv box).
    public var masteringDisplayData: Data? {
        guard hasMasteringDisplay, displayPrimaries.count == 6, whitePoint.count == 2 else { return nil }
        var d = Data()
        for v in displayPrimaries + whitePoint { d.append(contentsOf: [UInt8(v >> 8), UInt8(v & 0xFF)]) }
        for v in [maxLuminance, minLuminance] {
            d.append(contentsOf: [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
        }
        return d
    }

    /// 4-byte big-endian content light level payload.
    public var contentLightLevelData: Data? {
        guard hasContentLightLevel else { return nil }
        return Data([UInt8(maxContentLightLevel >> 8), UInt8(maxContentLightLevel & 0xFF),
                     UInt8(maxFrameAverageLightLevel >> 8), UInt8(maxFrameAverageLightLevel & 0xFF)])
    }
}

public enum ChromaSubsampling: String, Sendable, Codable, Hashable {
    case yuv420 = "4:2:0"
    case yuv422 = "4:2:2"
    case yuv444 = "4:4:4"
    case other = "Other"
}

public struct VideoStreamInfo: Hashable, Sendable, Codable, Identifiable {
    /// FFmpeg stream index (also used to match AVFoundation tracks).
    public var index: Int
    /// Container track ID where available (MP4/MOV track_id).
    public var trackID: Int
    public var codecID: Int32
    public var codecName: String
    public var codecLongName: String
    public var profileName: String?
    /// Stored (coded) frame size.
    public var storedSize: PixelSize
    public var orientation: VideoOrientation
    public var pixelAspect: Double
    public var frameRate: Double
    public var averageFrameRate: Double
    public var isVariableFrameRate: Bool
    public var bitDepth: Int
    public var chroma: ChromaSubsampling
    public var pixelFormatName: String
    public var color: ColorDescription
    public var hdr: HDRMetadata?
    public var hasDolbyVision: Bool
    public var bitRate: Int64
    public var title: String?
    public var language: String?
    public var isDefault: Bool

    public var id: Int { index }

    public var displaySize: PixelSize { orientation.displaySize(forStored: storedSize) }
    public var isHDR: Bool { color.isHDR }

    public var frameDuration: CMTime {
        let fps = frameRate > 0 ? frameRate : (averageFrameRate > 0 ? averageFrameRate : 30)
        return CMTime(seconds: 1 / fps, preferredTimescale: 600_000)
    }

    public init(index: Int, trackID: Int, codecID: Int32, codecName: String, codecLongName: String, profileName: String?,
                storedSize: PixelSize, orientation: VideoOrientation, pixelAspect: Double, frameRate: Double,
                averageFrameRate: Double, isVariableFrameRate: Bool, bitDepth: Int, chroma: ChromaSubsampling,
                pixelFormatName: String, color: ColorDescription, hdr: HDRMetadata?, hasDolbyVision: Bool,
                bitRate: Int64, title: String?, language: String?, isDefault: Bool) {
        self.index = index
        self.trackID = trackID
        self.codecID = codecID
        self.codecName = codecName
        self.codecLongName = codecLongName
        self.profileName = profileName
        self.storedSize = storedSize
        self.orientation = orientation
        self.pixelAspect = pixelAspect
        self.frameRate = frameRate
        self.averageFrameRate = averageFrameRate
        self.isVariableFrameRate = isVariableFrameRate
        self.bitDepth = bitDepth
        self.chroma = chroma
        self.pixelFormatName = pixelFormatName
        self.color = color
        self.hdr = hdr
        self.hasDolbyVision = hasDolbyVision
        self.bitRate = bitRate
        self.title = title
        self.language = language
        self.isDefault = isDefault
    }
}

public struct AudioStreamInfo: Hashable, Sendable, Codable, Identifiable {
    public var index: Int
    public var trackID: Int
    public var codecID: Int32
    public var codecName: String
    public var codecLongName: String
    public var sampleRate: Int
    public var channels: Int
    public var channelLayoutName: String
    public var bitRate: Int64
    public var title: String?
    public var language: String?
    public var isDefault: Bool

    public var id: Int { index }

    public init(index: Int, trackID: Int, codecID: Int32, codecName: String, codecLongName: String, sampleRate: Int,
                channels: Int, channelLayoutName: String, bitRate: Int64, title: String?, language: String?, isDefault: Bool) {
        self.index = index
        self.trackID = trackID
        self.codecID = codecID
        self.codecName = codecName
        self.codecLongName = codecLongName
        self.sampleRate = sampleRate
        self.channels = channels
        self.channelLayoutName = channelLayoutName
        self.bitRate = bitRate
        self.title = title
        self.language = language
        self.isDefault = isDefault
    }

    public var summary: String {
        var parts = [codecLongName.isEmpty ? codecName : codecLongName]
        if !channelLayoutName.isEmpty { parts.append(channelLayoutName) }
        if sampleRate > 0 { parts.append("\(sampleRate / 1000) kHz") }
        return parts.joined(separator: " · ")
    }
}

public struct SubtitleStreamInfo: Hashable, Sendable, Codable, Identifiable {
    public var index: Int
    public var codecID: Int32
    public var codecName: String
    public var isTextBased: Bool
    public var language: String?
    public var title: String?

    public var id: Int { index }

    public init(index: Int, codecID: Int32, codecName: String, isTextBased: Bool, language: String?, title: String?) {
        self.index = index
        self.codecID = codecID
        self.codecName = codecName
        self.isTextBased = isTextBased
        self.language = language
        self.title = title
    }
}

/// Which decoding route Reframe will use for a stream.
public enum DecodeBackend: String, Sendable, Codable, Hashable {
    /// AVFoundation reads and decodes (VideoToolbox under the hood).
    case avFoundation
    /// FFmpeg demuxes, VideoToolbox decodes.
    case ffmpegVideoToolbox
    /// FFmpeg demuxes and decodes in software.
    case ffmpegSoftware

    public var displayName: String {
        switch self {
        case .avFoundation: "AVFoundation (hardware accelerated)"
        case .ffmpegVideoToolbox: "Compatibility demuxer + VideoToolbox (hardware accelerated)"
        case .ffmpegSoftware: "Compatibility demuxer + software decoding"
        }
    }

    public var isHardwareAccelerated: Bool { self != .ffmpegSoftware }
}

/// Everything Reframe knows about a media file.
public struct MediaInfo: Hashable, Sendable, Codable {
    public var url: URL
    public var fileSize: Int64
    public var containerName: String
    public var containerLongName: String
    public var duration: Double
    public var hasReliableDuration: Bool
    public var startTime: Double
    public var bitRate: Int64
    public var videoStreams: [VideoStreamInfo]
    public var audioStreams: [AudioStreamInfo]
    public var subtitleStreams: [SubtitleStreamInfo]
    public var chapterCount: Int
    /// AVFoundation can open this file and decode its primary video track.
    public var isNativelySupported: Bool
    /// FFmpeg stream indexes of video tracks AVFoundation can decode.
    public var nativelyDecodableVideoStreams: Set<Int>

    public init(url: URL, fileSize: Int64, containerName: String, containerLongName: String, duration: Double,
                hasReliableDuration: Bool, startTime: Double, bitRate: Int64, videoStreams: [VideoStreamInfo],
                audioStreams: [AudioStreamInfo], subtitleStreams: [SubtitleStreamInfo], chapterCount: Int,
                isNativelySupported: Bool, nativelyDecodableVideoStreams: Set<Int>) {
        self.url = url
        self.fileSize = fileSize
        self.containerName = containerName
        self.containerLongName = containerLongName
        self.duration = duration
        self.hasReliableDuration = hasReliableDuration
        self.startTime = startTime
        self.bitRate = bitRate
        self.videoStreams = videoStreams
        self.audioStreams = audioStreams
        self.subtitleStreams = subtitleStreams
        self.chapterCount = chapterCount
        self.isNativelySupported = isNativelySupported
        self.nativelyDecodableVideoStreams = nativelyDecodableVideoStreams
    }

    public var primaryVideoStream: VideoStreamInfo? {
        videoStreams.first(where: \.isDefault) ?? videoStreams.first
    }

    public func videoStream(index: Int) -> VideoStreamInfo? {
        videoStreams.first { $0.index == index }
    }

    /// A short, human-friendly container name, e.g. "MKV".
    public var formatDisplayName: String {
        let ext = url.pathExtension.uppercased()
        let name = containerName.lowercased()
        if name.contains("matroska") { return ext == "WEBM" ? "WebM" : "MKV" }
        if name.contains("mov") || name.contains("mp4") { return ext.isEmpty ? "MP4" : ext }
        return ext.isEmpty ? containerName.uppercased() : ext
    }
}
