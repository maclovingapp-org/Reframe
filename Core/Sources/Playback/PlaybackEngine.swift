import AVFoundation
import QuartzCore

/// A uniform playback interface over AVPlayer (native media) and the compatibility
/// engine (FFmpeg demux + VideoToolbox/software decode). The UI never needs to know
/// which one is active.
@MainActor
public protocol PlaybackEngine: AnyObject {
    /// The layer presenting video frames.
    var videoLayer: CALayer { get }
    /// True if `videoLayer` already presents frames upright (AVPlayerLayer applies the
    /// track transform); otherwise the host applies the orientation.
    var appliesOrientation: Bool { get }
    var duration: CMTime { get }
    var currentTime: CMTime { get }
    var isPlaying: Bool { get }
    var backend: DecodeBackend { get }
    var volume: Float { get set }

    func play()
    func pause()
    /// `accurate` seeks land exactly on `time`; inaccurate ones may snap to a nearby
    /// keyframe for responsiveness while scrubbing.
    func seek(to time: CMTime, accurate: Bool)
    func step(by frames: Int)
    /// Called periodically by the host; returns true when playback reached the end.
    func pollEnded() -> Bool
    func invalidate()
}

public enum PlaybackEngineFactory {
    @MainActor
    public static func make(media: MediaInfo, videoStreamIndex: Int) async throws -> PlaybackEngine {
        let firstVideo = media.videoStreams.first?.index
        if media.nativelyDecodableVideoStreams.contains(videoStreamIndex) && videoStreamIndex == firstVideo {
            return try await NativePlaybackEngine(url: media.url, duration: media.duration)
        }
        guard let stream = media.videoStream(index: videoStreamIndex) else {
            throw MediaEngineError.decoderFailed("Missing video stream")
        }
        let audio = media.audioStreams.first(where: \.isDefault) ?? media.audioStreams.first
        return try await FallbackPlaybackEngine(media: media, stream: stream, audio: audio)
    }
}

/// AVPlayer-based playback for files AVFoundation handles natively.
@MainActor
final class NativePlaybackEngine: PlaybackEngine {
    private let player: AVPlayer
    private let layer: AVPlayerLayer
    private let item: AVPlayerItem
    private var ended = false
    private var endObserver: NSObjectProtocol?
    let duration: CMTime
    let appliesOrientation = true
    let backend = DecodeBackend.avFoundation

    init(url: URL, duration: Double) async throws {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let loaded = try await asset.load(.duration)
        item = AVPlayerItem(asset: asset)
        player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .pause
        player.preventsDisplaySleepDuringVideoPlayback = true
        layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resize
        layer.preferredDynamicRange = .high
        self.duration = loaded.isNumeric ? loaded : CMTime(seconds: duration, preferredTimescale: 600)
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item,
                                                             queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.ended = true }
        }
        // Show the first frame immediately.
        await player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    var videoLayer: CALayer { layer }
    var currentTime: CMTime { player.currentTime() }
    var isPlaying: Bool { player.rate != 0 }
    var volume: Float {
        get { player.volume }
        set { player.volume = newValue }
    }

    func play() {
        if ended || CMTimeCompare(currentTime, CMTimeSubtract(duration, CMTime(value: 1, timescale: 30))) >= 0 {
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        ended = false
        player.play()
    }

    func pause() { player.pause() }

    func seek(to time: CMTime, accurate: Bool) {
        ended = false
        let tolerance = accurate ? CMTime.zero : CMTime(seconds: 0.15, preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance)
    }

    func step(by frames: Int) {
        player.pause()
        item.step(byCount: frames)
    }

    func pollEnded() -> Bool {
        defer { ended = false }
        return ended
    }

    func invalidate() {
        player.pause()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        player.replaceCurrentItem(with: nil)
    }
}
