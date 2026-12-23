import XCTest
import CoreMedia
@testable import ReframeCore

/// End-to-end exports verified on the actual output files: dimensions, crop position
/// (pixel comparison with the source region), codecs, audio, timing and metadata.
final class ExportTests: XCTestCase {
    /// Blocks (1,1)…(2,2) of the 4×4 pattern on a 640×360 frame.
    let centerCrop = PixelRect(x: 160, y: 90, width: 320, height: 180)

    // MARK: Pipeline A — native

    func testMP4ToMP4H264() async throws {
        let (result, probe) = try await exportAndVerify(source: try Fixtures.mp4H264(), crop: centerCrop,
                                                        config: ExportConfiguration(container: .mp4, codec: .h264), name: "a-h264.mp4")
        XCTAssertEqual(result.decodeBackend, .avFoundation)
        XCTAssertEqual(probe.videoCodec, "h264")
        XCTAssertEqual(probe.audio.count, 1)
        XCTAssertEqual(probe.audio.first?["codec_name"] as? String, "aac")
        XCTAssertEqual(probe.duration, 2, accuracy: 0.15)
        XCTAssertEqual(try TestMedia.frameCount(result.url), 60)
        XCTAssertTrue(result.usedHardwareEncoder)
    }

    func testMOVToMOVHEVC() async throws {
        let (_, probe) = try await exportAndVerify(source: try Fixtures.movHEVC(), crop: PixelRect(x: 2, y: 4, width: 600, height: 300),
                                                   config: ExportConfiguration(container: .mov, codec: .hevc), name: "a-hevc.mov")
        XCTAssertEqual(probe.videoCodec, "hevc")
        XCTAssertEqual(probe.audio.count, 1)
    }

    func testProResExport() async throws {
        let (_, probe) = try await exportAndVerify(source: try Fixtures.movProRes(), crop: centerCrop,
                                                   config: ExportConfiguration(container: .mov, codec: .proRes, quality: .high), name: "a-prores.mov")
        XCTAssertEqual(probe.videoCodec, "prores")
        XCTAssertEqual(probe.video?["profile"] as? String, "HQ")
        XCTAssertTrue(probe.pixelFormat.contains("422"), probe.pixelFormat)
        XCTAssertEqual(probe.audio.first?["codec_name"] as? String, "pcm_s16le", "PCM passes through into MOV")
    }

    // MARK: Pipeline B — FFmpeg demux + VideoToolbox decode

    func testMKVH264ToMP4HEVCWithAACPassthrough() async throws {
        let (result, probe) = try await exportAndVerify(source: try Fixtures.mkvH264AAC(), crop: centerCrop,
                                                        config: ExportConfiguration(container: .mp4, codec: .hevc), name: "b-mkv-hevc.mp4")
        XCTAssertEqual(result.decodeBackend, .ffmpegVideoToolbox)
        XCTAssertEqual(probe.videoCodec, "hevc")
        XCTAssertEqual(probe.audio.first?["codec_name"] as? String, "aac")
        XCTAssertEqual(probe.duration, 2, accuracy: 0.15)
    }

    func testMKVHEVCToMKVWithAC3Copy() async throws {
        let (result, probe) = try await exportAndVerify(source: try Fixtures.mkvHEVCAC3(), crop: centerCrop,
                                                        config: ExportConfiguration(container: .mkv, codec: .h264), name: "b-hevc-ac3.mkv")
        XCTAssertEqual(result.decodeBackend, .ffmpegVideoToolbox)
        XCTAssertEqual(probe.videoCodec, "h264")
        XCTAssertEqual(probe.audio.first?["codec_name"] as? String, "ac3", "AC-3 is stream-copied into MKV")
        XCTAssertEqual(try TestMedia.frameCount(result.url), 60)
    }

    func testTransportStreamAnnexB() async throws {
        let (result, probe) = try await exportAndVerify(source: try Fixtures.mpegTS(), crop: centerCrop,
                                                        config: ExportConfiguration(container: .mp4, codec: .h264), name: "b-ts.mp4")
        XCTAssertEqual(result.decodeBackend, .ffmpegVideoToolbox, "Annex B H.264 is converted for VideoToolbox")
        XCTAssertEqual(probe.audio.count, 1)
        XCTAssertGreaterThanOrEqual(try TestMedia.frameCount(result.url), 58)
    }

    func testM2TSHEVCAnnexB() async throws {
        let (result, _) = try await exportAndVerify(source: try Fixtures.mts(), crop: centerCrop,
                                                    config: ExportConfiguration(container: .mkv, codec: .hevc), name: "b-mts.mkv")
        XCTAssertEqual(result.decodeBackend, .ffmpegVideoToolbox)
    }

    func testProResInMKV() async throws {
        let (result, probe) = try await exportAndVerify(source: try Fixtures.mkvProRes(), crop: centerCrop,
                                                        config: ExportConfiguration(container: .mkv, codec: .proRes, quality: .balanced), name: "b-prores.mkv")
        XCTAssertEqual(result.decodeBackend, .ffmpegVideoToolbox)
        XCTAssertEqual(probe.videoCodec, "prores")
        XCTAssertEqual(probe.audio.first?["codec_name"] as? String, "pcm_s16le")
    }

    func testAV1OpusMKVToMP4() async throws {
        let (result, probe) = try await exportAndVerify(source: try Fixtures.mkvAV1Opus(), crop: centerCrop,
                                                        config: ExportConfiguration(container: .mp4, codec: .h264), name: "b-av1.mp4")
        let hardwareAV1 = HardwareCapabilities.current.hardwareDecode["AV1"] ?? false
        XCTAssertEqual(result.decodeBackend, hardwareAV1 ? .ffmpegVideoToolbox : .ffmpegSoftware)
        XCTAssertEqual(probe.audio.first?["codec_name"] as? String, "aac", "Opus is transcoded to AAC for MP4")
    }

    // MARK: Pipeline C — software decode

    func testWebMVP8ToMOV() async throws {
        let (result, probe) = try await exportAndVerify(source: try Fixtures.webmVP8(), crop: centerCrop,
                                                        config: ExportConfiguration(container: .mov, codec: .h264), name: "c-vp8.mov")
        XCTAssertEqual(result.decodeBackend, .ffmpegSoftware)
        XCTAssertEqual(probe.audio.first?["codec_name"] as? String, "aac")
    }

    func testAVIMPEG4ToMP4() async throws {
        let (result, probe) = try await exportAndVerify(source: try Fixtures.aviMPEG4(), crop: centerCrop,
                                                        config: ExportConfiguration(container: .mp4, codec: .h264), name: "c-avi.mp4")
        XCTAssertEqual(result.decodeBackend, .ffmpegSoftware)
        XCTAssertEqual(probe.audio.first?["codec_name"] as? String, "aac")
    }

    func testMJPEGFullRangeToMP4() async throws {
        let (_, probe) = try await exportAndVerify(source: try Fixtures.aviMJPEG(), crop: centerCrop,
                                                   config: ExportConfiguration(container: .mp4, codec: .hevc), name: "c-mjpeg.mp4")
        XCTAssertEqual(probe.audio.first?["codec_name"] as? String, "alac", "PCM becomes Apple Lossless in MP4")
    }

    func testMPEG2ProgramStreamToMKV() async throws {
        let (_, probe) = try await exportAndVerify(source: try Fixtures.mpegPS(), crop: centerCrop,
                                                   config: ExportConfiguration(container: .mkv, codec: .h264), name: "c-mpg.mkv")
        XCTAssertEqual(probe.audio.first?["codec_name"] as? String, "mp2")
    }

    func testMPEG2MKVWithAC3() async throws {
        try await exportAndVerify(source: try Fixtures.mkvMPEG2AC3(), crop: centerCrop,
                                  config: ExportConfiguration(container: .mp4, codec: .h264), name: "c-mpeg2.mp4")
    }

    func testFLVToMP4() async throws {
        try await exportAndVerify(source: try Fixtures.flv(), crop: centerCrop,
                                  config: ExportConfiguration(container: .mp4, codec: .h264), name: "c-flv.mp4", tolerance: 9)
    }

    func testWMVToMP4() async throws {
        let (_, probe) = try await exportAndVerify(source: try Fixtures.wmv(), crop: centerCrop,
                                                   config: ExportConfiguration(container: .mp4, codec: .h264), name: "c-wmv.mp4", tolerance: 9)
        XCTAssertEqual(probe.audio.first?["codec_name"] as? String, "aac")
    }

    func testOGVToMKV() async throws {
        let (_, probe) = try await exportAndVerify(source: try Fixtures.ogv(), crop: centerCrop,
                                                   config: ExportConfiguration(container: .mkv, codec: .hevc), name: "c-ogv.mkv")
        XCTAssertEqual(probe.audio.first?["codec_name"] as? String, "vorbis")
    }

    func testTheoraOGVToMP4() async throws {
        let (result, probe) = try await exportAndVerify(source: try Fixtures.ogvTheora(), crop: centerCrop,
                                                        config: ExportConfiguration(container: .mp4, codec: .h264), name: "c-theora.mp4")
        XCTAssertEqual(result.decodeBackend, .ffmpegSoftware, "Theora is decoded in software")
        XCTAssertEqual(probe.audio.first?["codec_name"] as? String, "aac", "Vorbis is transcoded to AAC for MP4")
        XCTAssertEqual(try TestMedia.frameCount(result.url), 60)
    }

    func testTheoraMKVToMKV() async throws {
        let (_, probe) = try await exportAndVerify(source: try Fixtures.mkvTheora(), crop: PixelRect(x: 2, y: 2, width: 636, height: 356),
                                                   config: ExportConfiguration(container: .mkv, codec: .hevc), name: "c-theora.mkv")
        XCTAssertEqual(probe.audio.first?["codec_name"] as? String, "vorbis", "Vorbis is copied into MKV")
    }

    func testVOBToMP4() async throws {
        try await exportAndVerify(source: try Fixtures.vob(), crop: PixelRect(x: 180, y: 120, width: 360, height: 240),
                                  config: ExportConfiguration(container: .mp4, codec: .h264), name: "c-vob.mp4")
    }

    func testMXFToMOV() async throws {
        try await exportAndVerify(source: try Fixtures.mxf(), crop: PixelRect(x: 480, y: 270, width: 960, height: 540),
                                  config: ExportConfiguration(container: .mov, codec: .proRes), name: "c-mxf.mov")
    }

    func testDNxHRToMP4() async throws {
        let (result, _) = try await exportAndVerify(source: try Fixtures.movDNxHR(), crop: centerCrop,
                                                    config: ExportConfiguration(container: .mp4, codec: .h264), name: "c-dnxhr.mp4")
        XCTAssertEqual(result.decodeBackend, .ffmpegSoftware)
    }

    func test3GPToMP4() async throws {
        try await exportAndVerify(source: try Fixtures.threeGP(), crop: PixelRect(x: 88, y: 72, width: 176, height: 144),
                                  config: ExportConfiguration(container: .mp4, codec: .h264), name: "c-3gp.mp4")
    }

    // MARK: Software encoders (Pipeline D)

    func testVP9EncodeToMKV() async throws {
        let (result, probe) = try await exportAndVerify(source: try Fixtures.webmVP9(), crop: centerCrop,
                                                        config: ExportConfiguration(container: .mkv, codec: .vp9, performance: .fastest), name: "d-vp9.mkv")
        XCTAssertFalse(result.usedHardwareEncoder)
        XCTAssertEqual(probe.videoCodec, "vp9")
        XCTAssertEqual(probe.audio.first?["codec_name"] as? String, "opus", "Opus is copied into MKV")
    }

    func testAV1EncodeToMP4() async throws {
        let (_, probe) = try await exportAndVerify(source: try Fixtures.mp4H264(), crop: centerCrop,
                                                   config: ExportConfiguration(container: .mp4, codec: .av1, performance: .fastest), name: "d-av1.mp4")
        XCTAssertEqual(probe.videoCodec, "av1")
        XCTAssertEqual(probe.audio.first?["codec_name"] as? String, "aac")
    }

    func testTheoraEncodeToMKV() async throws {
        let (result, probe) = try await exportAndVerify(source: try Fixtures.motionMP4(), crop: centerCrop,
                                                        config: ExportConfiguration(container: .mkv, codec: .theora), name: "d-theora.mkv",
                                                        tolerance: 9)
        XCTAssertFalse(result.usedHardwareEncoder)
        XCTAssertEqual(probe.videoCodec, "theora")
        XCTAssertEqual(probe.pixelFormat, "yuv420p")
        XCTAssertEqual(probe.audio.first?["codec_name"] as? String, "aac", "AAC is copied into MKV")
        XCTAssertEqual(try TestMedia.frameCount(result.url), 60)
        XCTAssertEqual(probe.duration, 2, accuracy: 0.1)
        // Regular keyframes keep the file seekable, including inside the final GOP.
        let keyframes = try TestMedia.run(TestMedia.ffprobe, ["-v", "error", "-select_streams", "v", "-show_entries", "packet=flags",
                                                              "-of", "csv=p=0", result.url.path])
        XCTAssertGreaterThanOrEqual(String(decoding: keyframes.output, as: UTF8.self).filter { $0 == "K" }.count, 2)
        _ = try TestMedia.frame(result.url, at: 1.8)
        // Round trip: Reframe reads its own Theora output, seeking near the end.
        let reimported = try await MediaProbe.probe(url: result.url)
        let stream = try XCTUnwrap(reimported.primaryVideoStream)
        XCTAssertEqual(stream.codecName, "theora")
        let hub = FFmpegPacketHub(demuxer: try FFmpegDemuxer(url: result.url), streams: [stream.index])
        let source = try FFmpegVideoFrameSource(hub: hub, streamIndex: stream.index, outputFormat: .nv12, color: stream.color,
                                                frameRate: stream.frameRate, preferHardware: true)
        try source.seek(to: CMTime(seconds: 1.8, preferredTimescale: 600))
        var afterSeek = 0
        while try source.nextFrame() != nil { afterSeek += 1 }
        XCTAssertGreaterThan(afterSeek, 5, "Frames decode after seeking near the end")
    }

    /// Unchanged frames become Theora "repeat" packets, which Matroska doesn't store;
    /// players hold the previous frame. Timing and the picture must still be right, and
    /// Reframe's own player must show a frame when seeking into the held stretch.
    func testTheoraStaticContentHoldsFrames() async throws {
        let (result, probe) = try await exportAndVerify(source: try Fixtures.mp4H264(), crop: centerCrop,
                                                        config: ExportConfiguration(container: .mkv, codec: .theora), name: "d-theora-static.mkv",
                                                        tolerance: 8, sampleTime: 0)
        XCTAssertEqual(probe.duration, 2, accuracy: 0.1)
        try await Self.assertShowsFrameAfterSeekingNearEnd(result.url)
    }

    @MainActor
    private static func assertShowsFrameAfterSeekingNearEnd(_ url: URL) async throws {
        let media = try await MediaProbe.probe(url: url)
        let engine = try await PlaybackEngineFactory.make(media: media, videoStreamIndex: try XCTUnwrap(media.primaryVideoStream).index)
        defer { engine.invalidate() }
        engine.seek(to: CMTime(seconds: 1.8, preferredTimescale: 600), accurate: true)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(engine.currentTime.seconds, 1.8, accuracy: 0.05)
        let fallback = try XCTUnwrap(engine as? FallbackPlaybackEngine)
        XCTAssertTrue(fallback.hasDisplayedFrame, "A frame is shown after seeking past the last stored frame")
    }

    func testTheoraQualityLevelsAffectSize() async throws {
        let source = try Fixtures.motionMP4()
        var sizes: [ExportQuality: Int64] = [:]
        for quality in [ExportQuality.high, .smaller] {
            var config = ExportConfiguration(container: .mkv, codec: .theora, quality: quality)
            config.audio = .none
            let (result, _) = try await exportAndVerify(source: source, crop: PixelRect(x: 0, y: 0, width: 640, height: 360),
                                                        config: config, name: "d-theora-\(quality.rawValue).mkv", tolerance: 14)
            sizes[quality] = (try FileManager.default.attributesOfItem(atPath: result.url.path)[.size] as? Int64) ?? 0
        }
        XCTAssertGreaterThan(sizes[.high]!, sizes[.smaller]!, "Higher quality produces a larger file")
    }

    func testTheoraRetimesVariableFrameRate() async throws {
        let source = try Fixtures.motionVFRMKV()
        let media = try await MediaProbe.probe(url: source)
        let plan = try ExportPipelineSelector.plan(for: ExportRequest(media: media, crop: centerCrop,
                                                                      configuration: ExportConfiguration(container: .mkv, codec: .theora),
                                                                      destination: TestMedia.output("plan-theora.mkv")))
        if media.primaryVideoStream?.isVariableFrameRate == true {
            XCTAssertTrue(plan.notes.contains { $0.contains("constant frame rate") })
        }
        let (result, probe) = try await exportAndVerify(source: source, crop: centerCrop,
                                                        config: ExportConfiguration(container: .mkv, codec: .theora), name: "d-theora-vfr.mkv",
                                                        tolerance: 9, sampleTime: 0)
        let fps = media.primaryVideoStream?.frameRate ?? 30
        let frames = try TestMedia.frameCount(result.url)
        XCTAssertEqual(Double(frames), probe.duration * fps, accuracy: 3, "Constant cadence across the clip")
    }

    func testTheoraOnlyOfferedForMKV() {
        XCTAssertTrue(OutputContainer.mkv.supportedCodecs.contains(.theora))
        XCTAssertFalse(OutputContainer.mp4.supportedCodecs.contains(.theora))
        XCTAssertFalse(OutputContainer.mov.supportedCodecs.contains(.theora))
        XCTAssertFalse(VideoCodec.theora.supportsHighBitDepth)
    }

    func testSoftwareH264Encoder() async throws {
        var config = ExportConfiguration(container: .mp4, codec: .h264)
        config.hardwareEncoding = .softwareOnly
        let (result, _) = try await exportAndVerify(source: try Fixtures.mp4H264(), crop: centerCrop, config: config, name: "d-sw-h264.mp4")
        XCTAssertFalse(result.usedHardwareEncoder)
    }

    // MARK: Geometry correctness

    func testRotatedSourceCropsDisplayRegion() async throws {
        // Display is 360×640 (portrait); crop a region in display coordinates.
        let crop = PixelRect(x: 90, y: 160, width: 180, height: 320)
        let (_, probe) = try await exportAndVerify(source: try Fixtures.rotatedMP4(), crop: crop,
                                                   config: ExportConfiguration(container: .mp4, codec: .h264), name: "g-rot90.mp4")
        XCTAssertNil((probe.video?["side_data_list"] as? [[String: Any]])?.first { $0["rotation"] != nil }, "Output is upright")
    }

    func testRotatedMKVCrop() async throws {
        try await exportAndVerify(source: try Fixtures.rotatedMKV(), crop: PixelRect(x: 0, y: 320, width: 360, height: 320),
                                  config: ExportConfiguration(container: .mkv, codec: .hevc), name: "g-rot270.mkv")
    }

    func testOddOffsetAndBoundaryCrop() async throws {
        // Odd x/y offsets exercise chroma resampling; the crop touches the frame edge.
        try await exportAndVerify(source: try Fixtures.mp4H264(), crop: PixelRect(x: 321, y: 181, width: 318, height: 178),
                                  config: ExportConfiguration(container: .mp4, codec: .h264), name: "g-odd.mp4")
    }

    func testSmallCrop() async throws {
        try await exportAndVerify(source: try Fixtures.mp4H264(), crop: PixelRect(x: 200, y: 100, width: 64, height: 64),
                                  config: ExportConfiguration(container: .mp4, codec: .h264), name: "g-small.mp4", tolerance: 10)
    }

    func testSquareAndPortraitCrops() async throws {
        try await exportAndVerify(source: try Fixtures.mkvH264AAC(), crop: PixelRect(x: 140, y: 0, width: 360, height: 360),
                                  config: ExportConfiguration(container: .mp4, codec: .hevc), name: "g-square.mp4")
        try await exportAndVerify(source: try Fixtures.mkvH264AAC(), crop: PixelRect(x: 220, y: 0, width: 202, height: 360),
                                  config: ExportConfiguration(container: .mp4, codec: .h264), name: "g-portrait.mp4")
    }

    func testScaledExport() async throws {
        var config = ExportConfiguration(container: .mp4, codec: .h264)
        config.outputSize = PixelSize(width: 640, height: 360)
        let (_, probe) = try await exportAndVerify(source: try Fixtures.mp4H264(), crop: centerCrop, config: config, name: "g-scaled.mp4")
        XCTAssertEqual(probe.width, 640)
        // Spot-check that the top-left block of the upscaled crop has block (1,1)'s colour.
        let frame = try TestMedia.frame(TestMedia.outputDirectory.appendingPathComponent("g-scaled.mp4"), pixelFormat: "rgb24")
        let p = frame.pixel(80, 45)
        let expected = TestMedia.palette[5]
        XCTAssertLessThan(abs(p.0 - Int(expected.0)) + abs(p.1 - Int(expected.1)) + abs(p.2 - Int(expected.2)), 40)
    }

    // MARK: Timing, audio, metadata

    func testFrameRateConversion() async throws {
        var config = ExportConfiguration(container: .mp4, codec: .h264)
        config.frameRate = 15
        let (result, probe) = try await exportAndVerify(source: try Fixtures.mp4H264(), crop: centerCrop, config: config, name: "t-15fps.mp4")
        XCTAssertEqual(try TestMedia.frameCount(result.url), 30)
        XCTAssertEqual(probe.duration, 2, accuracy: 0.15)
    }

    func testVariableFrameRatePreserved() async throws {
        let source = try Fixtures.vfrMKV()
        let (result, _) = try await exportAndVerify(source: source, crop: centerCrop,
                                                    config: ExportConfiguration(container: .mkv, codec: .h264), name: "t-vfr.mkv")
        XCTAssertEqual(try TestMedia.frameCount(result.url), try TestMedia.frameCount(source))
    }

    func testAudioRemoval() async throws {
        var config = ExportConfiguration(container: .mp4, codec: .h264)
        config.audio = .none
        let (_, probe) = try await exportAndVerify(source: try Fixtures.mp4H264(), crop: centerCrop, config: config, name: "t-noaudio.mp4")
        XCTAssertTrue(probe.audio.isEmpty)
    }

    func testMultipleAudioSubtitlesAndChaptersInMKV() async throws {
        let (_, probe) = try await exportAndVerify(source: try Fixtures.multiAudioWithSubtitlesMKV(), crop: centerCrop,
                                                   config: ExportConfiguration(container: .mkv, codec: .h264), name: "t-multi.mkv")
        XCTAssertEqual(probe.audio.count, 2)
        XCTAssertEqual(probe.subtitles.count, 1)
        XCTAssertEqual(probe.chapters, 2)
        let languages = probe.audio.compactMap { ($0["tags"] as? [String: Any])?["language"] as? String }
        XCTAssertEqual(languages, ["eng", "fra"])
    }

    func testMultipleAudioIntoMP4() async throws {
        var config = ExportConfiguration(container: .mp4, codec: .h264)
        let (_, all) = try await exportAndVerify(source: try Fixtures.multiAudioWithSubtitlesMKV(), crop: centerCrop, config: config, name: "t-multi.mp4")
        XCTAssertEqual(all.audio.count, 2)
        config.audio = .primaryTrack
        let (_, primary) = try await exportAndVerify(source: try Fixtures.multiAudioWithSubtitlesMKV(), crop: centerCrop, config: config, name: "t-primary.mp4")
        XCTAssertEqual(primary.audio.count, 1)
    }

    func testHDR10Preserved() async throws {
        let (_, probe) = try await exportAndVerify(source: try Fixtures.hdr10MKV(), crop: centerCrop,
                                                   config: ExportConfiguration(container: .mp4, codec: .hevc), name: "t-hdr.mp4", tolerance: 9)
        XCTAssertEqual(probe.pixelFormat, "yuv420p10le", "10-bit is preserved")
        XCTAssertEqual(probe.video?["color_transfer"] as? String, "smpte2084")
        XCTAssertEqual(probe.video?["color_primaries"] as? String, "bt2020")
        XCTAssertEqual(probe.video?["color_space"] as? String, "bt2020nc")
    }

    /// Mastering display / content light metadata survive export into MKV and MP4 and are
    /// read back by the probe. (The FFmpeg CLI can't author this metadata, so it's attached
    /// to the probed source.)
    func testHDRMasteringMetadataRoundTrip() async throws {
        var media = try await MediaProbe.probe(url: try Fixtures.hdr10MKV())
        media.videoStreams[0].hdr = Fixtures.hdr10Metadata
        for container in [OutputContainer.mkv, .mp4] {
            let destination = TestMedia.output("t-hdr-meta.\(container.fileExtension)")
            let request = ExportRequest(media: media, crop: centerCrop, configuration: ExportConfiguration(container: container, codec: .hevc),
                                        destination: destination)
            _ = try await ExportCoordinator().export(request) { _ in }
            let reprobed = try await MediaProbe.probe(url: destination)
            let hdr = try XCTUnwrap(reprobed.primaryVideoStream?.hdr, "\(container)")
            XCTAssertTrue(hdr.hasMasteringDisplay, "\(container)")
            XCTAssertEqual(hdr.maxLuminance, 10_000_000, "\(container)")
            XCTAssertEqual(hdr.maxContentLightLevel, 1000, "\(container)")
            XCTAssertEqual(hdr.displayPrimaries, Fixtures.hdr10Metadata.displayPrimaries, "\(container)")
        }
    }

    func testAudioSyncAndDuration() async throws {
        let (_, probe) = try await exportAndVerify(source: try Fixtures.mkvHEVCAC3(), crop: centerCrop,
                                                   config: ExportConfiguration(container: .mp4, codec: .h264), name: "t-sync.mp4")
        let video = try XCTUnwrap(probe.video)
        let audio = try XCTUnwrap(probe.audio.first)
        let vStart = Double(video["start_time"] as? String ?? "0") ?? 0
        let aStart = Double(audio["start_time"] as? String ?? "0") ?? 0
        XCTAssertEqual(vStart, aStart, accuracy: 0.05, "Audio and video start together")
        XCTAssertEqual(Double(audio["duration"] as? String ?? "0") ?? 0, 2, accuracy: 0.1)
    }

    // MARK: Cancellation and cleanup

    private func temporaryReframeFiles() -> Set<String> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? [])
            .filter { $0.hasPrefix("Reframe-") })
    }

    func testCancellationRemovesPartialOutput() async throws {
        let media = try await MediaProbe.probe(url: try Fixtures.longMP4())
        let destination = TestMedia.output("cancelled.mov")
        let config = ExportConfiguration(container: .mov, codec: .proRes, quality: .high)
        let request = ExportRequest(media: media, crop: PixelRect(x: 0, y: 0, width: 1920, height: 1080), configuration: config, destination: destination)
        let before = temporaryReframeFiles()
        let coordinator = ExportCoordinator()
        do {
            _ = try await coordinator.export(request) { progress in
                if progress.framesProcessed > 30 { coordinator.cancel() }
            }
            XCTFail("Export should have been cancelled")
        } catch let error as MediaEngineError {
            guard case .cancelled = error else { return XCTFail("Unexpected error \(error)") }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path), "No partial output at the destination")
        XCTAssertTrue(temporaryReframeFiles().subtracting(before).isEmpty, "Temporary files cleaned up")
    }

    func testTaskCancellationStopsExport() async throws {
        let media = try await MediaProbe.probe(url: try Fixtures.longMP4())
        let destination = TestMedia.output("task-cancelled.mp4")
        let request = ExportRequest(media: media, crop: PixelRect(x: 0, y: 0, width: 1920, height: 1080),
                                    configuration: ExportConfiguration(container: .mp4, codec: .hevc, performance: .highestQuality),
                                    destination: destination)
        let frames = Locked(0)
        let task = Task { try await ExportCoordinator().export(request) { p in frames.withLock { $0 = p.framesProcessed } } }
        while frames.current < 20 { try await Task.sleep(for: .milliseconds(5)) }
        task.cancel()
        let result = await task.result
        if case .success = result { XCTFail("Export should have been cancelled") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testPlanExplainsConversions() async throws {
        let media = try await MediaProbe.probe(url: try Fixtures.mkvAV1Opus())
        let request = ExportRequest(media: media, crop: centerCrop, configuration: ExportConfiguration(container: .mp4, codec: .h264),
                                    destination: TestMedia.output("plan.mp4"))
        let plan = try ExportPipelineSelector.plan(for: request)
        XCTAssertEqual(plan.audio.first?.action, .aac)
        XCTAssertNotNil(plan.audio.first?.explanation)
        let hdr = try await MediaProbe.probe(url: try Fixtures.hdr10MKV())
        let h264Plan = try ExportPipelineSelector.plan(for: ExportRequest(media: hdr, crop: centerCrop,
                                                                          configuration: ExportConfiguration(container: .mp4, codec: .h264),
                                                                          destination: TestMedia.output("plan2.mp4")))
        XCTAssertFalse(h264Plan.warnings.isEmpty, "HDR → H.264 must warn")
        let theoraPlan = try ExportPipelineSelector.plan(for: ExportRequest(media: hdr, crop: centerCrop,
                                                                            configuration: ExportConfiguration(container: .mkv, codec: .theora),
                                                                            destination: TestMedia.output("plan3.mkv")))
        XCTAssertTrue(theoraPlan.warnings.contains { $0.contains("Theora") }, "HDR → Theora must warn about 8-bit")
    }
}
