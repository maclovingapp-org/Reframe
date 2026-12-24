import CoreMedia
import XCTest
@testable import ReframeCore

/// Playback engines run headlessly: the media clock advances, seeks land where asked,
/// frame stepping moves one frame, and audio-bearing files keep a shared clock.
@MainActor
final class PlaybackTests: XCTestCase {
    private func engine(for url: URL) async throws -> PlaybackEngine {
        let media = try await MediaProbe.probe(url: url)
        let engine = try await PlaybackEngineFactory.make(media: media, videoStreamIndex: try XCTUnwrap(media.primaryVideoStream).index)
        engine.volume = 0 // the test tone must not come out of the speakers
        return engine
    }

    private func wait(_ seconds: Double) async throws {
        try await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
    }

    private func exercise(_ url: URL, expectedBackend: DecodeBackend) async throws {
        let engine = try await engine(for: url)
        defer { engine.invalidate() }
        XCTAssertEqual(engine.backend, expectedBackend)
        XCTAssertEqual(engine.duration.seconds, 2, accuracy: 0.2)
        XCTAssertEqual(engine.currentTime.seconds, 0, accuracy: 0.05)

        engine.play()
        try await wait(0.6)
        XCTAssertTrue(engine.isPlaying)
        let played = engine.currentTime.seconds
        XCTAssertGreaterThan(played, 0.35, "Clock advances during playback")
        XCTAssertLessThan(played, 1.0)
        engine.pause()
        let paused = engine.currentTime.seconds
        try await wait(0.3)
        XCTAssertEqual(engine.currentTime.seconds, paused, accuracy: 0.02, "Clock holds while paused")

        engine.seek(to: CMTime(seconds: 1.2, preferredTimescale: 600), accurate: true)
        try await wait(0.4)
        XCTAssertEqual(engine.currentTime.seconds, 1.2, accuracy: 0.04, "Accurate seek")

        let before = engine.currentTime.seconds
        engine.step(by: 1)
        try await wait(0.3)
        XCTAssertEqual(engine.currentTime.seconds - before, 1.0 / 30, accuracy: 0.012, "Step forward one frame")
        engine.step(by: -1)
        try await wait(0.4)
        XCTAssertEqual(engine.currentTime.seconds, before, accuracy: 0.012, "Step back one frame")

        // Play to the end: the engine reports completion and stops.
        engine.seek(to: CMTime(seconds: 1.7, preferredTimescale: 600), accurate: true)
        try await wait(0.3)
        engine.play()
        var ended = false
        for _ in 0..<40 {
            try await wait(0.05)
            if engine.pollEnded() { ended = true; break }
        }
        XCTAssertTrue(ended || !engine.isPlaying, "Playback ends")
    }

    func testNativePlayback() async throws {
        try await exercise(try Fixtures.mp4H264(), expectedBackend: .avFoundation)
    }

    func testMKVHardwarePlayback() async throws {
        try await exercise(try Fixtures.mkvHEVCAC3(), expectedBackend: .ffmpegVideoToolbox)
    }

    func testCompatibilityAudioRenders() async throws {
        for url in [try Fixtures.mkvHEVCAC3(), try Fixtures.mkvAV1Opus(), try Fixtures.webmVP8()] {
            let made = try await engine(for: url)
            let engine = try XCTUnwrap(made as? FallbackPlaybackEngine)
            XCTAssertTrue(engine.hasAudioRenderer, url.lastPathComponent)
            engine.play()
            try await wait(0.5)
            XCTAssertFalse(engine.audioRendererFailed, "Audio renderer accepted \(url.lastPathComponent)")
            XCTAssertGreaterThan(engine.currentTime.seconds, 0.3)
            engine.invalidate()
        }
    }

    func testSoftwareDecodedPlayback() async throws {
        try await exercise(try Fixtures.webmVP8(), expectedBackend: .ffmpegSoftware)
    }

    func testTheoraPlayback() async throws {
        try await exercise(try Fixtures.ogvTheora(), expectedBackend: .ffmpegSoftware)
    }

    func testAVIPlayback() async throws {
        try await exercise(try Fixtures.aviMPEG4(), expectedBackend: .ffmpegSoftware)
    }

    func testRotatedMKVPlaybackReportsOrientation() async throws {
        let engine = try await engine(for: try Fixtures.rotatedMKV())
        defer { engine.invalidate() }
        XCTAssertFalse(engine.appliesOrientation, "Host applies rotation for the compatibility engine")
        engine.play()
        try await wait(0.4)
        XCTAssertGreaterThan(engine.currentTime.seconds, 0.2)
    }
}
