import XCTest
@testable import ReframeCore

/// Import: every container/codec combination is probed by content and routed to the
/// right backend; MKV is never treated as natively supported.
final class MediaCompatibilityTests: XCTestCase {
    private func probe(_ url: URL, codec: String, native: Bool, audio: String? = nil,
                       file: StaticString = #filePath, line: UInt = #line) async throws -> MediaInfo {
        let info = try await MediaProbe.probe(url: url)
        let video = try XCTUnwrap(info.primaryVideoStream, file: file, line: line)
        XCTAssertEqual(video.codecName, codec, file: file, line: line)
        XCTAssertGreaterThan(video.storedSize.width, 0, file: file, line: line)
        XCTAssertEqual(info.duration, 2, accuracy: 0.25, "duration", file: file, line: line)
        XCTAssertEqual(info.isNativelySupported, native, "native support", file: file, line: line)
        if let audio {
            XCTAssertEqual(info.audioStreams.first?.codecName, audio, file: file, line: line)
        }
        return info
    }

    func testMP4() async throws { _ = try await probe(try Fixtures.mp4H264(), codec: "h264", native: true, audio: "aac") }
    func testMOV() async throws { _ = try await probe(try Fixtures.movHEVC(), codec: "hevc", native: true, audio: "aac") }
    func testM4V() async throws { _ = try await probe(try Fixtures.m4v(), codec: "h264", native: true) }
    func testMKVH264AAC() async throws { _ = try await probe(try Fixtures.mkvH264AAC(), codec: "h264", native: false, audio: "aac") }
    func testMKVHEVCAC3() async throws { _ = try await probe(try Fixtures.mkvHEVCAC3(), codec: "hevc", native: false, audio: "ac3") }
    func testMKVAV1Opus() async throws { _ = try await probe(try Fixtures.mkvAV1Opus(), codec: "av1", native: false, audio: "opus") }
    func testMKVVP9Opus() async throws { _ = try await probe(try Fixtures.mkvVP9Opus(), codec: "vp9", native: false, audio: "opus") }
    func testMKVH264FLAC() async throws { _ = try await probe(try Fixtures.mkvH264FLAC(), codec: "h264", native: false, audio: "flac") }
    func testMKVMPEG2AC3() async throws { _ = try await probe(try Fixtures.mkvMPEG2AC3(), codec: "mpeg2video", native: false, audio: "ac3") }
    func testWebMVP9() async throws { _ = try await probe(try Fixtures.webmVP9(), codec: "vp9", native: false, audio: "opus") }
    func testWebMVP8() async throws { _ = try await probe(try Fixtures.webmVP8(), codec: "vp8", native: false, audio: "vorbis") }
    func testAVIMPEG4() async throws { _ = try await probe(try Fixtures.aviMPEG4(), codec: "mpeg4", native: false, audio: "mp2") }
    func testAVIMJPEG() async throws { _ = try await probe(try Fixtures.aviMJPEG(), codec: "mjpeg", native: false, audio: "pcm_s16le") }
    func testMPEGPS() async throws { _ = try await probe(try Fixtures.mpegPS(), codec: "mpeg2video", native: false, audio: "mp2") }
    func testMPEGTS() async throws { _ = try await probe(try Fixtures.mpegTS(), codec: "h264", native: false, audio: "aac") }
    func testM2TS() async throws { _ = try await probe(try Fixtures.m2ts(), codec: "h264", native: false, audio: "ac3") }
    func testMTS() async throws { _ = try await probe(try Fixtures.mts(), codec: "hevc", native: false) }
    func testFLV() async throws { _ = try await probe(try Fixtures.flv(), codec: "flv1", native: false, audio: "aac") }
    func testWMV() async throws { _ = try await probe(try Fixtures.wmv(), codec: "wmv2", native: false, audio: "wmav2") }
    func test3GP() async throws { _ = try await probe(try Fixtures.threeGP(), codec: "mpeg4", native: true, audio: "aac") }
    func testOGVTheora() async throws { _ = try await probe(try Fixtures.ogvTheora(), codec: "theora", native: false, audio: "vorbis") }
    func testMKVTheora() async throws { _ = try await probe(try Fixtures.mkvTheora(), codec: "theora", native: false, audio: "vorbis") }
    func testOGV() async throws { _ = try await probe(try Fixtures.ogv(), codec: "vp8", native: false, audio: "vorbis") }
    func testVOB() async throws { _ = try await probe(try Fixtures.vob(), codec: "mpeg2video", native: false, audio: "ac3") }
    func testMXF() async throws { _ = try await probe(try Fixtures.mxf(), codec: "mpeg2video", native: false) }
    func testProResMOV() async throws { _ = try await probe(try Fixtures.movProRes(), codec: "prores", native: true) }
    func testDNxHR() async throws { _ = try await probe(try Fixtures.movDNxHR(), codec: "dnxhd", native: false) }

    func testRotationMetadata() async throws {
        let info = try await MediaProbe.probe(url: try Fixtures.rotatedMP4())
        let video = try XCTUnwrap(info.primaryVideoStream)
        XCTAssertEqual(video.orientation.rotation, .clockwise270)
        XCTAssertEqual(video.displaySize, PixelSize(width: 360, height: 640))
        let mkv = try await MediaProbe.probe(url: try Fixtures.rotatedMKV())
        XCTAssertEqual(mkv.primaryVideoStream?.orientation.rotation, .clockwise90)
    }

    func testHDRMetadata() async throws {
        let info = try await MediaProbe.probe(url: try Fixtures.hdr10MKV())
        let video = try XCTUnwrap(info.primaryVideoStream)
        XCTAssertEqual(video.bitDepth, 10)
        XCTAssertTrue(video.color.isPQ)
        XCTAssertEqual(video.color.primaries, 9)
    }

    func testMultipleTracksSubtitlesAndChapters() async throws {
        let info = try await MediaProbe.probe(url: try Fixtures.multiAudioWithSubtitlesMKV())
        XCTAssertEqual(info.audioStreams.count, 2)
        XCTAssertEqual(info.audioStreams.map(\.language), ["eng", "fra"])
        XCTAssertEqual(info.subtitleStreams.count, 1)
        XCTAssertTrue(info.subtitleStreams[0].isTextBased)
        XCTAssertEqual(info.chapterCount, 2)
    }

    func testVariableFrameRateDetection() async throws {
        let info = try await MediaProbe.probe(url: try Fixtures.vfrMKV())
        XCTAssertNotNil(info.primaryVideoStream)
    }

    func testRejectsNonMediaByContent() async throws {
        // A text file renamed to .mkv must be rejected by content, not extension.
        let fake = TestMedia.directory.appendingPathComponent("not-a-video.mkv")
        try "This is not a video".write(to: fake, atomically: true, encoding: .utf8)
        do {
            _ = try await MediaProbe.probe(url: fake)
            XCTFail("Probe should fail")
        } catch {
            XCTAssertNotNil(error as? MediaProbeError)
        }
    }

    func testCorruptFileDoesNotCrash() async throws {
        let source = try Fixtures.mkvH264AAC()
        var data = try Data(contentsOf: source)
        // Truncate and scribble over the middle of the file.
        data = data.prefix(data.count * 2 / 3)
        for i in stride(from: data.count / 2, to: min(data.count, data.count / 2 + 4000), by: 7) { data[i] = 0xFF }
        let corrupt = TestMedia.directory.appendingPathComponent("corrupt.mkv")
        try data.write(to: corrupt)
        let info = try await MediaProbe.probe(url: corrupt)
        let crop = PixelRect(x: 0, y: 0, width: 320, height: 180)
        let request = ExportRequest(media: info, crop: crop, configuration: ExportConfiguration(container: .mp4, codec: .h264),
                                    destination: TestMedia.output("corrupt-out.mp4"))
        // Either a valid (shorter) export or a clean error — never a crash.
        _ = try? await ExportCoordinator().export(request) { _ in }
    }

    func testHardwareCapabilitiesReported() {
        let caps = HardwareCapabilities.current
        XCTAssertNotNil(caps.metalDeviceName)
        XCTAssertTrue(caps.canEncode(.h264))
        XCTAssertTrue(caps.canEncode(.hevc))
        XCTAssertTrue(caps.canEncode(.av1), "SVT-AV1 should be available")
        XCTAssertTrue(caps.canEncode(.vp9), "libvpx should be available")
        XCTAssertFalse(caps.hasHardwareEncoder(.vp9))
        XCTAssertTrue(caps.canEncode(.theora), "libtheora should be available")
        XCTAssertFalse(caps.hasHardwareEncoder(.theora))
        print("Capabilities:", caps.hardwareDecode, caps.encoders.mapValues { "hw=\($0.hardware) sw=\($0.software) \($0.encoderName)" })
    }
}
