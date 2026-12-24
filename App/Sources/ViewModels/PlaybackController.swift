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
    /// Ticks in a row in which nothing moved.
    private var quietTicks = 0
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

    /// Thirty times a second while something can move. After a second of standing still, twice a second is plenty.
    private func startTimer(quiet: Bool = false) {
        timer?.invalidate()
        quietTicks = 0
        let timer = Timer(timeInterval: quiet ? 0.5 : 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = quiet ? 0.2 : 0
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
        let moved = abs(CMTimeSubtract(now, currentTime).seconds) > 0.0005
        if moved { currentTime = now }
        if playing || moved {
            if quietTicks > 30 { startTimer() }
            quietTicks = 0
        } else {
            quietTicks += 1
            if quietTicks == 30 {
                startTimer(quiet: true)
                quietTicks = 31
            }
        }
    }

    /// Something is about to move: back to full speed.
    private func wakeTimer() {
        if quietTicks > 30 { startTimer() } else { quietTicks = 0 }
    }

    func togglePlayPause() {
        guard let engine else { return }
        if engine.isPlaying { engine.pause() } else { engine.play() }
        wakeTimer()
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
        wakeTimer()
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
        wakeTimer()
        isPlaying = false
    }
}
