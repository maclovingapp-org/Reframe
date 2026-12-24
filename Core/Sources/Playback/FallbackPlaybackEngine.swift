internal import CFFmpeg
import AVFoundation
import QuartzCore

/// Playback for media AVFoundation can't open (MKV, WebM, AVI, …): FFmpeg demuxing,
/// VideoToolbox (or software) decoding, and presentation through
/// AVSampleBufferDisplayLayer + AVSampleBufferAudioRenderer driven by one
/// AVSampleBufferRenderSynchronizer, so audio and video share a media clock.
@MainActor
final class FallbackPlaybackEngine: PlaybackEngine {
    private let displayLayer = AVSampleBufferDisplayLayer()
    private let synchronizer = AVSampleBufferRenderSynchronizer()
    private let audioRenderer: AVSampleBufferAudioRenderer?
    let worker: PlaybackWorker
    private var rate: Float = 0
    let duration: CMTime
    let appliesOrientation = false
    let backend: DecodeBackend
    private let frameDuration: CMTime

    init(media: MediaInfo, stream: VideoStreamInfo, audio: AudioStreamInfo?) async throws {
        duration = CMTime(seconds: max(media.duration, 0.001), preferredTimescale: 600)
        frameDuration = stream.frameDuration
        displayLayer.videoGravity = .resize
        displayLayer.preferredDynamicRange = .high
        synchronizer.addRenderer(displayLayer.sampleBufferRenderer)
        if audio != nil {
            let renderer = AVSampleBufferAudioRenderer()
            synchronizer.addRenderer(renderer)
            audioRenderer = renderer
        } else {
            audioRenderer = nil
        }
        let targets = RenderTargets(video: displayLayer.sampleBufferRenderer, audio: audioRenderer, synchronizer: synchronizer)
        let worker = try await PlaybackWorker.make(url: media.url, stream: stream, audio: audio, targets: targets)
        self.worker = worker
        backend = worker.backend
        synchronizer.setRate(0, time: worker.startTime)
        worker.start()
    }

    var videoLayer: CALayer { displayLayer }

    /// Renderer health, for diagnostics and tests.
    var audioRendererFailed: Bool { audioRenderer?.status == .failed }
    var hasAudioRenderer: Bool { audioRenderer != nil }
    var hasDisplayedFrame: Bool { worker.hasEnqueuedFrame }

    var currentTime: CMTime {
        let t = CMTimeSubtract(synchronizer.currentTime(), worker.startTime)
        if !t.isNumeric || t < .zero { return .zero }
        return min(t, duration)
    }

    var isPlaying: Bool { rate != 0 }

    var volume: Float {
        get { audioRenderer?.volume ?? 0 }
        set { audioRenderer?.volume = newValue }
    }

    func play() {
        if worker.reachedEnd(at: synchronizer.currentTime()) {
            seek(to: .zero, accurate: true)
        }
        rate = 1
        synchronizer.setRate(1, time: synchronizer.currentTime())
    }

    func pause() {
        rate = 0
        synchronizer.setRate(0, time: synchronizer.currentTime())
    }

    func seek(to time: CMTime, accurate: Bool) {
        let clamped = max(.zero, min(time, duration))
        let target = CMTimeAdd(clamped, worker.startTime)
        // Move the clock now so the UI is responsive; frames arrive as they decode.
        synchronizer.setRate(0, time: target)
        worker.seek(to: target, accurate: accurate, resumeRate: rate)
    }

    func step(by frames: Int) {
        pause()
        let now = synchronizer.currentTime()
        if frames > 0, let next = worker.enqueuedFrame(after: now, offset: frames) {
            synchronizer.setRate(0, time: next)
        } else {
            let delta = CMTimeMultiply(frameDuration, multiplier: Int32(frames))
            let target = max(worker.startTime, CMTimeAdd(worker.previousFrame(before: now, offset: -frames) ?? CMTimeAdd(now, delta), .zero))
            synchronizer.setRate(0, time: target)
            worker.seek(to: target, accurate: true, resumeRate: 0)
        }
    }

    func pollEnded() -> Bool {
        guard rate != 0, worker.reachedEnd(at: synchronizer.currentTime()) else { return false }
        pause()
        return true
    }

    func invalidate() {
        pause()
        worker.stop()
        displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: true)
        audioRenderer?.flush()
    }
}

/// Sample-buffer renderers handed to the worker. They are designed to be fed from a
/// background queue, which is how the worker uses them.
struct RenderTargets: @unchecked Sendable {
    let video: AVSampleBufferVideoRenderer
    let audio: AVSampleBufferAudioRenderer?
    let synchronizer: AVSampleBufferRenderSynchronizer
}

/// Owns all FFmpeg state; confined to its serial queue.
final class PlaybackWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.macloving.Reframe.playback", qos: .userInteractive)
    private let hub: FFmpegPacketHub
    private let videoSource: FFmpegVideoFrameSource
    private let audioIndex: Int?
    private let audioDecoder: FFmpegAudioDecoder?
    private let videoRenderer: AVSampleBufferVideoRenderer
    private let audioRenderer: AVSampleBufferAudioRenderer?
    private let synchronizer: AVSampleBufferRenderSynchronizer
    private var timer: DispatchSourceTimer?
    private var formatDescription: CMVideoFormatDescription?
    private var endedStorage = false
    private var videoEnded: Bool {
        get { lock.withLock { endedStorage } }
        set { lock.withLock { endedStorage = newValue } }
    }
    private var audioEnded = false
    private var discardVideoBefore: CMTime?
    private var discardAudioBefore: CMTime?
    private var syncClockToFirstFrame = false
    private var resumeRate: Float = 0
    private let color: ColorDescription
    let startTime: CMTime
    let backend: DecodeBackend

    // Timestamps of recently enqueued frames, for frame stepping (guarded by `lock`).
    private let lock = NSLock()
    private var recentFrames: [CMTime] = []
    private var lastFrameEnd: CMTime = .invalid

    /// Decoded video kept ahead of the clock (bounded for memory on 8 GB Macs).
    private let videoLead = 0.5
    private let audioLead = 1.0

    private init(hub: FFmpegPacketHub, videoSource: FFmpegVideoFrameSource, audioIndex: Int?, audioDecoder: FFmpegAudioDecoder?,
                 videoRenderer: AVSampleBufferVideoRenderer, audioRenderer: AVSampleBufferAudioRenderer?,
                 synchronizer: AVSampleBufferRenderSynchronizer, startTime: CMTime, color: ColorDescription) {
        self.hub = hub
        self.videoSource = videoSource
        self.audioIndex = audioIndex
        self.audioDecoder = audioDecoder
        self.videoRenderer = videoRenderer
        self.audioRenderer = audioRenderer
        self.synchronizer = synchronizer
        self.startTime = startTime
        self.color = color
        backend = videoSource.backend
    }

    static func make(url: URL, stream: VideoStreamInfo, audio: AudioStreamInfo?, targets: RenderTargets) async throws -> PlaybackWorker {
        try await Task.detached(priority: .userInitiated) {
            let demuxer = try FFmpegDemuxer(url: url)
            var streams: Set<Int> = [stream.index]
            if let audio { streams.insert(audio.index) }
            let hub = FFmpegPacketHub(demuxer: demuxer, streams: streams)
            // Playback uses 4:2:0 at the source bit depth, which display layers handle natively.
            let format = FrameFormat(bitDepth: stream.bitDepth, chroma: .yuv420, fullRange: stream.color.fullRange)
            let color = stream.color.resolved(height: stream.storedSize.height)
            let source = try FFmpegVideoFrameSource(hub: hub, streamIndex: stream.index, outputFormat: format, color: color,
                                                    frameRate: stream.frameRate, preferHardware: true)
            var decoder: FFmpegAudioDecoder?
            if let audio, let par = demuxer.codecParameters(audio.index) {
                let rate = audio.sampleRate > 0 && audio.sampleRate <= 192_000 ? audio.sampleRate : 48_000
                decoder = try? FFmpegAudioDecoder(parameters: par, timeBase: demuxer.timeBase(audio.index),
                                                  channels: min(max(audio.channels, 1), 2), sampleRate: rate, planar: false)
            }
            let start = demuxer.startTime(stream.index)
            return PlaybackWorker(hub: hub, videoSource: source, audioIndex: decoder == nil ? nil : audio?.index, audioDecoder: decoder,
                                  videoRenderer: targets.video, audioRenderer: decoder == nil ? nil : targets.audio,
                                  synchronizer: targets.synchronizer, startTime: start.isNumeric ? start : .zero, color: color)
        }.value
    }

    func start() {
        queue.async { [self] in
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.setEventHandler { [weak self] in self?.feed() }
            self.timer = timer
            setIdle(false)
            timer.resume()
        }
    }

    /// Whether the worker only looks in now and then: paused, with everything it needs already decoded.
    private(set) var isIdle = false

    private func setIdle(_ idle: Bool) {
        isIdle = idle
        // Half a second is decoded ahead, so play can start long before the slow tick matters.
        timer?.schedule(deadline: .now(), repeating: .milliseconds(idle ? 100 : 8), leeway: .milliseconds(idle ? 50 : 2))
    }

    func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
        }
    }

    // MARK: Feeding (queue-confined)

    private func feed() {
        let now = synchronizer.currentTime()
        let before = lock.withLock { lastFrameEnd }
        do {
            try feedVideo(now: now)
            try feedAudio(now: now)
        } catch {
            videoEnded = true
            audioEnded = true
        }
        let settled = lock.withLock { lastFrameEnd == before && (before.isValid || endedStorage) }
        let idle = settled && synchronizer.rate == 0 && discardVideoBefore == nil && !syncClockToFirstFrame
        if idle != isIdle { setIdle(idle) }
    }

    private func feedVideo(now: CMTime) throws {
        var budget = 4 // frames per tick, keeps the queue responsive to seeks
        while !videoEnded, budget > 0, videoRenderer.isReadyForMoreMediaData {
            if let end = lock.withLock({ lastFrameEnd.isValid ? lastFrameEnd : nil }), !syncClockToFirstFrame,
               discardVideoBefore == nil, CMTimeSubtract(end, now).seconds > videoLead {
                return
            }
            guard let frame = try videoSource.nextFrame() else {
                // The seek target lies after the last stored frame (e.g. trailing held or
                // repeated frames): show that frame rather than nothing.
                if let pending = pendingFrame {
                    pendingFrame = nil
                    discardVideoBefore = nil
                    try enqueue(pending)
                }
                videoEnded = true
                return
            }
            if let target = discardVideoBefore {
                // Accurate seek: decode up to the target but only show from the frame covering it.
                if CMTimeCompare(frame.pts, target) < 0 {
                    pendingFrame = frame
                    continue
                }
                if let pending = pendingFrame, CMTimeCompare(frame.pts, target) > 0 {
                    try enqueue(pending)
                }
                pendingFrame = nil
                discardVideoBefore = nil
            }
            try enqueue(frame)
            budget -= 1
        }
    }

    private var pendingFrame: DecodedFrame?

    private func enqueue(_ frame: DecodedFrame) throws {
        let buffer = frame.pixelBuffer
        ColorAttachments.apply(color, to: buffer)
        if formatDescription == nil || !CMVideoFormatDescriptionMatchesImageBuffer(formatDescription!, imageBuffer: buffer) {
            var desc: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &desc)
            formatDescription = desc
        }
        guard let formatDescription else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: frame.pts, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescription: formatDescription,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample else { return }
        videoRenderer.enqueue(sample)
        if syncClockToFirstFrame {
            syncClockToFirstFrame = false
            synchronizer.setRate(resumeRate, time: frame.pts)
        }
        lock.withLock {
            recentFrames.append(frame.pts)
            if recentFrames.count > 240 { recentFrames.removeFirst(recentFrames.count - 240) }
            lastFrameEnd = frame.pts
        }
    }

    private func feedAudio(now: CMTime) throws {
        guard let audioRenderer, let audioDecoder, let audioIndex else { return }
        var budget = 16
        while !audioEnded, budget > 0, audioRenderer.isReadyForMoreMediaData {
            budget -= 1
            if let lead = lastAudioEnd, CMTimeSubtract(lead, now).seconds > audioLead { return }
            // A soundtrack that ends early must not pull the rest of the video into memory.
            guard try hub.prefetch(audioIndex) else { return }
            guard let packet = try hub.next(for: audioIndex) else {
                audioEnded = true
                return
            }
            for chunk in try audioDecoder.decode(packet) {
                let end = CMTimeAdd(chunk.pts, CMTime(value: CMTimeValue(chunk.frameCount), timescale: chunk.pts.timescale))
                if let cutoff = discardAudioBefore {
                    if CMTimeCompare(end, cutoff) <= 0 { continue }
                    discardAudioBefore = nil
                }
                audioRenderer.enqueue(try audioDecoder.sampleBuffer(for: chunk, offset: .zero))
                lastAudioEnd = end
            }
        }
    }

    private var lastAudioEnd: CMTime?

    // MARK: Control

    func seek(to target: CMTime, accurate: Bool, resumeRate: Float) {
        queue.async { [self] in
            videoRenderer.flush()
            audioRenderer?.flush()
            if timer != nil { setIdle(false) }
            do {
                try videoSource.seek(to: target)
            } catch {
                videoEnded = true
                return
            }
            audioDecoder?.reset()
            videoEnded = false
            audioEnded = false
            pendingFrame = nil
            lastAudioEnd = nil
            discardVideoBefore = accurate ? target : nil
            discardAudioBefore = target
            syncClockToFirstFrame = !accurate
            self.resumeRate = resumeRate
            if accurate { synchronizer.setRate(resumeRate, time: target) }
            lock.withLock {
                recentFrames.removeAll()
                lastFrameEnd = .invalid
            }
        }
    }

    /// The presentation time `offset` frames after `time`, if already decoded.
    func enqueuedFrame(after time: CMTime, offset: Int) -> CMTime? {
        lock.withLock {
            let later = recentFrames.filter { CMTimeCompare($0, time) > 0 }.sorted()
            return later.count >= offset ? later[offset - 1] : nil
        }
    }

    /// The presentation time `offset` frames before `time`, if known.
    func previousFrame(before time: CMTime, offset: Int) -> CMTime? {
        lock.withLock {
            let earlier = recentFrames.filter { CMTimeCompare($0, time) < 0 }.sorted()
            return earlier.count >= offset ? earlier[earlier.count - offset] : nil
        }
    }

    var hasEnqueuedFrame: Bool { lock.withLock { lastFrameEnd.isValid } }

    func reachedEnd(at time: CMTime) -> Bool {
        lock.withLock { endedStorage && (lastFrameEnd.isValid ? CMTimeCompare(time, lastFrameEnd) >= 0 : true) }
    }
}
