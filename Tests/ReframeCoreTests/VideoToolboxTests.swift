import XCTest
import CoreMedia
@testable import ReframeCore

/// VideoToolbox decoding of FFmpeg-demuxed streams must match software decoding frame
/// for frame: same count, same (strictly increasing) presentation timestamps.
final class VideoToolboxTests: XCTestCase {
    private func decodeAll(_ url: URL, hardware: Bool, withAudio: Bool = false) throws -> (DecodeBackend, [CMTime]) {
        let info = try XCTUnwrap(try MediaProbe.probeWithFFmpeg(url: url).primaryVideoStream)
        let demuxer = try FFmpegDemuxer(url: url)
        let audio = withAudio ? Set((0..<demuxer.streamCount).filter { $0 != info.index }) : []
        let hub = FFmpegPacketHub(demuxer: demuxer, streams: Set([info.index]).union(audio))
        let source = try FFmpegVideoFrameSource(hub: hub, streamIndex: info.index, outputFormat: .nv12, color: info.color,
                                                frameRate: info.frameRate, preferHardware: hardware)
        var times: [CMTime] = []
        while let frame = try source.nextFrame() {
            times.append(frame.pts)
            // Interleave audio reads the way the export loop does.
            for a in audio { _ = try hub.peek(for: a); _ = try hub.next(for: a) }
        }
        return (source.backend, times)
    }

    private func assertMatchesSoftware(_ url: URL, expectHardware: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws {
        let (hwBackend, hw) = try decodeAll(url, hardware: true)
        let (_, sw) = try decodeAll(url, hardware: false)
        if expectHardware { XCTAssertEqual(hwBackend, .ffmpegVideoToolbox, file: file, line: line) }
        XCTAssertEqual(hw.count, sw.count, "frame count", file: file, line: line)
        XCTAssertEqual(hw.map(\.seconds), sw.map(\.seconds), "timestamps", file: file, line: line)
        XCTAssertTrue(zip(hw, hw.dropFirst()).allSatisfy { $0 < $1 }, "monotonic", file: file, line: line)
        let (_, interleaved) = try decodeAll(url, hardware: true, withAudio: true)
        XCTAssertEqual(interleaved.count, sw.count, "frame count with audio interleaving", file: file, line: line)
    }

    func testH264AvcCInMKV() throws { try assertMatchesSoftware(try Fixtures.mkvH264AAC()) }
    func testHEVCHvcCInMKV() throws { try assertMatchesSoftware(try Fixtures.mkvHEVCAC3()) }
    func testH264AnnexBInTS() throws { try assertMatchesSoftware(try Fixtures.mpegTS()) }
    func testHEVCAnnexBInMTS() throws { try assertMatchesSoftware(try Fixtures.mts()) }
    func testProResInMKV() throws { try assertMatchesSoftware(try Fixtures.mkvProRes()) }

    func testAV1() throws {
        try assertMatchesSoftware(try Fixtures.mkvAV1Opus(), expectHardware: HardwareCapabilities.current.hardwareDecode["AV1"] ?? false)
    }

    func testVP9() throws {
        try assertMatchesSoftware(try Fixtures.mkvVP9Opus(), expectHardware: HardwareCapabilities.current.hardwareDecode["VP9"] ?? false)
    }

    func testVP9Profile1FallsBackToSoftware() throws {
        let (backend, frames) = try decodeAll(try Fixtures.webmVP9Profile1(), hardware: true)
        XCTAssertEqual(backend, .ffmpegSoftware, "4:4:4 VP9 isn't supported by VideoToolbox")
        XCTAssertEqual(frames.count, 60)
    }

    func testTheoraUsesSoftwareDecoder() throws {
        let (backend, frames) = try decodeAll(try Fixtures.ogvTheora(), hardware: true)
        XCTAssertEqual(backend, .ffmpegSoftware, "VideoToolbox has no Theora decoder")
        XCTAssertEqual(frames.count, 60)
        XCTAssertTrue(zip(frames, frames.dropFirst()).allSatisfy { $0 < $1 })
    }

    /// B-frame streams require reordering decode-order output into presentation order.
    func testBFrameReordering() throws {
        let url = try TestMedia.make("h264_bframes.mkv", seconds: 2, video: [
            "-c:v", "h264_videotoolbox", "-b:v", "4M", "-pix_fmt", "yuv420p", "-profile:v", "high",
            "-vf", "noise=alls=40:allf=t", // motion so the encoder actually uses B-frames
        ])
        try assertMatchesSoftware(url)
    }

    func testSeekThenDecode() throws {
        let url = try Fixtures.mkvH264AAC()
        let info = try XCTUnwrap(try MediaProbe.probeWithFFmpeg(url: url).primaryVideoStream)
        let hub = FFmpegPacketHub(demuxer: try FFmpegDemuxer(url: url), streams: [info.index])
        let source = try FFmpegVideoFrameSource(hub: hub, streamIndex: info.index, outputFormat: .nv12, color: info.color,
                                                frameRate: info.frameRate, preferHardware: true)
        try source.seek(to: CMTime(seconds: 1.0, preferredTimescale: 600))
        let first = try XCTUnwrap(try source.nextFrame())
        XCTAssertLessThanOrEqual(first.pts.seconds, 1.0 + 1e-6, "Seek lands on the keyframe at or before the target")
        var count = 1
        while try source.nextFrame() != nil { count += 1 }
        XCTAssertGreaterThan(count, 25)
    }
}
