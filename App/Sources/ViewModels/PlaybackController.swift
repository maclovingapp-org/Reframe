import CoreMedia
import QuartzCore
import ReframeCore
import SwiftUI

/// Publishes playback state for the UI from whichever engine is active.
@Observable
final class PlaybackController {
    private(set) var engine: PlaybackEngine?
    private(set) var currentTime: CMTime = .zero
    private(set) var duration: CMTime = .zero
    private(set) var isPlaying = false
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private(set) var isScrubbing = false
    var isLooping = false
    var frameRate: Double = 30
    private var timer: Timer?
    private var loadTask: Task<Void, Never>?

    var currentSeconds: Double { currentTime.isNumeric ? currentTime.seconds : 0 }
    /// The playhead in seconds. Setting it moves to that exact time.
    var position: Double {
        get { currentSeconds }
        set { seek(to: newValue, accurate: true) }
    }
    var durationSeconds: Double { duration.isNumeric ? duration.seconds : 0 }

    func load(media: MediaInfo, streamIndex: Int) {
        detach()
        isLoading = true
        errorMessage = nil
        frameRate = media.videoStream(index: streamIndex)?.frameRate ?? 30
        loadTask = Task { [weak self] in
            do {
                let engine = try await PlaybackEngineFactory.make(media: media, videoStreamIndex: streamIndex)
                guard let self, !Task.isCancelled else {
                    engine.invalidate()
                    return
                }
                self.engine = engine
                self.duration = engine.duration
                self.currentTime = .zero
                self.isLoading = false
                self.startTimer()
            } catch {
                // A cancelled load belongs to a video that is no longer selected.
                guard !Task.isCancelled else { return }
                self?.isLoading = false
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    func detach() {
        loadTask?.cancel()
        loadTask = nil
        timer?.invalidate()
        timer = nil
        engine?.invalidate()
        engine = nil
        isPlaying = false
        isScrubbing = false
        isLoading = false
        errorMessage = nil
        currentTime = .zero
        duration = .zero
    }

    private func startTimer() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        guard let engine else { return }
        if engine.pollEnded() {
            if isLooping, !isScrubbing {
                // Both engines restart from the beginning when play() is called at the end.
                engine.play()
            } else {
                isPlaying = false
            }
        }
        let playing = engine.isPlaying
        if playing != isPlaying { isPlaying = playing }
        guard !isScrubbing else { return }
        let now = engine.currentTime
        if abs(CMTimeSubtract(now, currentTime).seconds) > 0.0005 { currentTime = now }
    }

    func togglePlayPause() {
        guard let engine else { return }
        if engine.isPlaying { engine.pause() } else { engine.play() }
        isPlaying = engine.isPlaying
    }

    func pause() {
        engine?.pause()
        isPlaying = false
    }

    func seek(to seconds: Double, accurate: Bool) {
        guard let engine else { return }
        let time = CMTime(seconds: max(0, min(seconds, durationSeconds)), preferredTimescale: 600_000)
        currentTime = time
        engine.seek(to: time, accurate: accurate)
    }

    /// Follows a drag on the timeline: quick seeks while moving, an exact one at the end.
    func scrub(to seconds: Double) {
        guard engine != nil else { return }
        isScrubbing = true
        seek(to: seconds, accurate: false)
    }

    func endScrubbing() {
        guard isScrubbing else { return }
        seek(to: currentSeconds, accurate: true)
        isScrubbing = false
    }

    func goToStart() { seek(to: 0, accurate: true) }

    func step(by frames: Int) {
        guard let engine else { return }
        engine.step(by: frames)
        isPlaying = false
    }
}
