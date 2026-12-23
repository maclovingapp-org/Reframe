import Foundation

public enum OutputContainer: String, CaseIterable, Codable, Sendable, Identifiable {
    case mp4, mov, mkv

    public var id: String { rawValue }
    public var fileExtension: String { rawValue }
    public var displayName: String {
        switch self {
        case .mp4: "MP4"
        case .mov: "MOV"
        case .mkv: "MKV"
        }
    }

    public var supportedCodecs: [VideoCodec] {
        switch self {
        case .mp4: [.h264, .hevc, .av1, .vp9]
        case .mov: [.h264, .hevc, .proRes]
        case .mkv: [.h264, .hevc, .proRes, .av1, .vp9, .theora]
        }
    }
}

public enum VideoCodec: String, CaseIterable, Codable, Sendable, Identifiable {
    case h264, hevc, proRes, av1, vp9, theora

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .h264: "H.264"
        case .hevc: "HEVC (H.265)"
        case .proRes: "Apple ProRes"
        case .av1: "AV1"
        case .vp9: "VP9"
        case .theora: "Theora"
        }
    }

    public var supportsHighBitDepth: Bool { self != .h264 && self != .theora }

    /// Codecs whose bitstream only expresses a constant frame rate.
    public var requiresConstantFrameRate: Bool { self == .theora }
}

public enum ExportQuality: String, CaseIterable, Codable, Sendable, Identifiable {
    case high, balanced, smaller

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .high: "High Quality"
        case .balanced: "Balanced"
        case .smaller: "Smaller File"
        }
    }
}

public enum PerformanceMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case auto, fastest, highestQuality

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .auto: "Auto"
        case .fastest: "Fastest"
        case .highestQuality: "Highest Quality"
        }
    }

    public var explanation: String {
        switch self {
        case .auto: "Chooses the best supported pipeline, preferring hardware acceleration."
        case .fastest: "Prioritises speed: hardware encoding with faster encoder settings."
        case .highestQuality: "Prioritises fidelity with slower, more thorough encoder settings."
        }
    }
}

public enum AudioPolicy: String, CaseIterable, Codable, Sendable, Identifiable {
    case allTracks, primaryTrack, none

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .allTracks: "All Tracks"
        case .primaryTrack: "Primary Track Only"
        case .none: "No Audio"
        }
    }
}

public enum HardwareEncodingPolicy: String, CaseIterable, Codable, Sendable, Identifiable {
    case automatic, softwareOnly

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .automatic: "Automatic"
        case .softwareOnly: "Software Only"
        }
    }
}

public struct ExportConfiguration: Codable, Sendable, Hashable {
    public var container: OutputContainer
    public var codec: VideoCodec
    public var quality: ExportQuality
    public var performance: PerformanceMode
    /// Output size; `nil` keeps the native crop resolution.
    public var outputSize: PixelSize?
    /// Constant output frame rate; `nil` preserves the source timing.
    public var frameRate: Double?
    public var audio: AudioPolicy
    public var hardwareEncoding: HardwareEncodingPolicy
    /// Average video bitrate override in megabits per second; `nil` = quality-based.
    public var bitrateMbps: Double?
    public var preserveHDR: Bool
    /// Copy text subtitle streams into MKV outputs.
    public var includeSubtitles: Bool
    /// Selected source video stream (FFmpeg index); `nil` = primary.
    public var videoStreamIndex: Int?
    /// Use VideoToolbox for FFmpeg-demuxed streams when it supports the codec.
    public var preferHardwareDecoding: Bool = true

    public init(container: OutputContainer = .mp4, codec: VideoCodec = .h264, quality: ExportQuality = .high,
                performance: PerformanceMode = .auto, outputSize: PixelSize? = nil, frameRate: Double? = nil,
                audio: AudioPolicy = .allTracks, hardwareEncoding: HardwareEncodingPolicy = .automatic,
                bitrateMbps: Double? = nil, preserveHDR: Bool = true, includeSubtitles: Bool = true,
                videoStreamIndex: Int? = nil) {
        self.container = container
        self.codec = codec
        self.quality = quality
        self.performance = performance
        self.outputSize = outputSize
        self.frameRate = frameRate
        self.audio = audio
        self.hardwareEncoding = hardwareEncoding
        self.bitrateMbps = bitrateMbps
        self.preserveHDR = preserveHDR
        self.includeSubtitles = includeSubtitles
        self.videoStreamIndex = videoStreamIndex
    }

    /// Ensures the codec is valid for the container, picking the closest alternative.
    public mutating func reconcile(capabilities: HardwareCapabilities) {
        let available = container.supportedCodecs.filter { capabilities.canEncode($0) }
        if !available.contains(codec) {
            codec = available.contains(.hevc) && codec == .proRes ? .hevc : (available.first ?? .h264)
        }
    }
}

/// A crop applied to a specific file, ready to export.
public struct ExportRequest: Sendable {
    public var media: MediaInfo
    public var crop: PixelRect
    public var configuration: ExportConfiguration
    public var destination: URL

    public init(media: MediaInfo, crop: PixelRect, configuration: ExportConfiguration, destination: URL) {
        self.media = media
        self.crop = crop
        self.configuration = configuration
        self.destination = destination
    }

    public var videoStream: VideoStreamInfo? {
        configuration.videoStreamIndex.flatMap { media.videoStream(index: $0) } ?? media.primaryVideoStream
    }
}

public struct ExportProgress: Sendable {
    public var fraction: Double
    public var framesProcessed: Int
    public var framesPerSecond: Double
    public var elapsed: TimeInterval
    public var estimatedRemaining: TimeInterval?
    public var phase: String

    public init(fraction: Double, framesProcessed: Int, framesPerSecond: Double, elapsed: TimeInterval,
                estimatedRemaining: TimeInterval?, phase: String) {
        self.fraction = fraction
        self.framesProcessed = framesProcessed
        self.framesPerSecond = framesPerSecond
        self.elapsed = elapsed
        self.estimatedRemaining = estimatedRemaining
        self.phase = phase
    }
}

public struct ExportResult: Sendable {
    public var url: URL
    public var outputSize: PixelSize
    public var framesWritten: Int
    public var duration: TimeInterval
    public var decodeBackend: DecodeBackend
    public var encoderDescription: String
    public var usedHardwareEncoder: Bool
    public var processorName: String
    public var audioTracksWritten: Int
}
