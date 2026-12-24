import CFFmpeg
import CoreMedia
import CoreVideo
import XCTest
@testable import ReframeCore

/// Damaged and hostile files, long files with sparse tracks, and what happens when saving goes wrong.
final class RobustnessTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ReframeRobustness-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Files that open other files

    /// FFmpeg looks at the content, so a playlist called movie.mkv would open the videos it names.
    func testPlaylistsAreRefused() throws {
        try FileManager.default.copyItem(at: try Fixtures.mpegTS(), to: folder.appendingPathComponent("private.ts"))
        let playlists = [
            "movie.mkv": "ffconcat version 1.0\nfile private.ts\n",
            "movie.mp4": "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:10\n#EXTINF:2,\nprivate.ts\n#EXT-X-ENDLIST\n",
            "movie.m3u8": "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:10\n#EXTINF:2,\nprivate.ts\n#EXT-X-ENDLIST\n",
        ]
        for (name, text) in playlists {
            let url = folder.appendingPathComponent(name)
            try Data(text.utf8).write(to: url)
            XCTAssertThrowsError(try FFmpegDemuxer(url: url), name)
        }
        XCTAssertNoThrow(try FFmpegDemuxer(url: folder.appendingPathComponent("private.ts")))
    }

    // MARK: Damaged files

    private struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// Opens, decodes and measures a file the way the app does. A crash here takes the test run down.
    private func use(_ url: URL) {
        guard let info = try? MediaProbe.probeWithFFmpeg(url: url), let stream = info.primaryVideoStream,
              stream.storedSize.width * stream.storedSize.height < 20_000_000, let demuxer = try? FFmpegDemuxer(url: url) else { return }
        _ = MediaProbe.estimateDuration(demuxer: demuxer, streamIndex: stream.index)
        guard let again = try? FFmpegDemuxer(url: url) else { return }
        let hub = FFmpegPacketHub(demuxer: again, streams: Set([stream.index] + info.audioStreams.map(\.index)))
        if let source = try? FFmpegVideoFrameSource(hub: hub, streamIndex: stream.index, outputFormat: .nv12, color: stream.color.resolved(height: 360),
                                                    frameRate: stream.frameRate, preferHardware: false) {
            var frames = 0
            while frames < 12, let frame = try? source.nextFrame() { frames += 1; _ = frame }
        }
        if let audio = info.audioStreams.first, let par = again.codecParameters(audio.index),
           let decoder = try? FFmpegAudioDecoder(parameters: par, timeBase: again.timeBase(audio.index), channels: 2, sampleRate: 48_000, planar: false) {
            var packets = 0
            while packets < 40, let packet = try? hub.next(for: audio.index) {
                packets += 1
                for chunk in (try? decoder.decode(packet)) ?? [] { _ = try? decoder.sampleBuffer(for: chunk, offset: .zero) }
            }
        }
    }

    func testDamagedFilesDontCrash() throws {
        let sources = [try Fixtures.mkvH264AAC(), try Fixtures.webmVP8(), try Fixtures.aviMPEG4(), try Fixtures.aviMJPEG(), try Fixtures.mpegTS(),
                       try Fixtures.flv(), try Fixtures.wmv(), try Fixtures.ogvTheora(), try Fixtures.mp4H264()]
        var generator = Generator(state: 2026)
        let deadline = Date().addingTimeInterval(15)
        var rounds = 0
        while Date() < deadline, rounds < 540 {
            let source = sources[rounds % sources.count]
            var data = try Data(contentsOf: source).prefix(400_000)
            let reach = rounds % 2 == 0 ? min(3000, data.count) : data.count
            for _ in 0..<Int.random(in: 1...20, using: &generator) {
                let at = Int.random(in: 4..<reach, using: &generator)
                let byte: UInt8 = [0xFF, 0, 0x7F, 0x80, UInt8.random(in: 0...255, using: &generator)].randomElement(using: &generator)!
                for i in at..<min(at + Int.random(in: 1...8, using: &generator), data.count) { data[i] = byte }
            }
            let url = folder.appendingPathComponent("damaged." + source.pathExtension)
            try data.write(to: url)
            use(url)
            rounds += 1
        }
        print("DAMAGED FILES: \(rounds) variants opened")
        XCTAssertGreaterThan(rounds, 20)
    }

    /// 16-bit video whose samples are all white used to overflow while it was reduced to 8 bits.
    func testWhite16BitFrame() throws {
        let frame = FFFrame()
        frame.pointer.pointee.width = 64
        frame.pointer.pointee.height = 64
        frame.pointer.pointee.format = AV_PIX_FMT_YUV420P16LE.rawValue
        XCTAssertGreaterThanOrEqual(av_frame_get_buffer(frame.pointer, 0), 0)
        for plane in 0..<3 {
            memset(rf_frame_data(frame.pointer, Int32(plane)), 0xFF, Int(rf_frame_linesize(frame.pointer, Int32(plane))) * (plane == 0 ? 64 : 32))
        }
        let buffer = try FrameConverter(target: .nv12, color: .unspecified).convert(frame.pointer)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        XCTAssertEqual(CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.load(as: UInt8.self), 255)
    }

    // MARK: Memory

    /// Looking for a far-away subtitle must not read the rest of the video into memory, and nothing may be lost for it.
    func testSparseTracksDontPullInTheWholeFile() throws {
        let url = try Fixtures.multiAudioWithSubtitlesMKV()
        let info = try MediaProbe.probeWithFFmpeg(url: url)
        let video = try XCTUnwrap(info.primaryVideoStream).index, subtitle = try XCTUnwrap(info.subtitleStreams.first).index
        func count(limit: Int?) throws -> (video: Int, subtitles: Int, most: Int) {
            let hub = FFmpegPacketHub(demuxer: try FFmpegDemuxer(url: url), streams: [video, subtitle])
            hub.readAheadLimit = limit
            var result = (video: 0, subtitles: 0, most: 0)
            func takeSubtitles() throws {
                while try hub.prefetch(subtitle), try hub.next(for: subtitle) != nil { result.subtitles += 1 }
                result.most = max(result.most, hub.queuedBytes)
            }
            repeat { try takeSubtitles(); result.video += 1 } while try hub.next(for: video) != nil
            hub.readAheadLimit = nil
            try takeSubtitles()
            return result
        }
        let free = try count(limit: nil), limited = try count(limit: 1000)
        XCTAssertGreaterThan(free.subtitles, 0)
        XCTAssertEqual(limited.video, free.video)
        XCTAssertEqual(limited.subtitles, free.subtitles)
        XCTAssertLessThan(limited.most, free.most)
    }

    // MARK: Sound

    /// Sound that stops for two seconds must come back at the right time, not two seconds early.
    func testGapInSoundStaysInSync() async throws {
        for codec in ["pcm_s16le", "wmav2"] { try await checkGap(codec) } // copied, and converted to AAC
    }

    private func checkGap(_ codec: String) async throws {
        let url = folder.appendingPathComponent("gap-\(codec).mkv")
        let png = try TestMedia.patternPNG(width: 320, height: 240)
        let made = try TestMedia.run(TestMedia.ffmpeg, [
            "-hide_banner", "-y", "-loop", "1", "-framerate", "30", "-i", png.path,
            "-filter_complex", "sine=frequency=440:sample_rate=48000:duration=4,aselect='lt(t,1)+gte(t,3)'[a]",
            "-t", "4", "-map", "0:v", "-map", "[a]", "-c:v", "h264_videotoolbox", "-b:v", "1M", "-pix_fmt", "yuv420p", "-c:a", codec, url.path,
        ])
        XCTAssertEqual(made.status, 0, made.error)
        let media = try await MediaProbe.probe(url: url)
        var config = ExportConfiguration(container: .mp4, codec: .av1)
        config.performance = .fastest
        let output = TestMedia.output("gap-\(codec).mp4")
        let request = ExportRequest(media: media, crop: PixelRect(x: 0, y: 0, width: 320, height: 240), configuration: config, destination: output)
        _ = try await ExportCoordinator().export(request) { _ in }
        let r = try TestMedia.run(TestMedia.ffprobe, ["-v", "error", "-select_streams", "a:0", "-show_entries", "packet=pts_time", "-of", "csv=p=0", output.path])
        let times = String(decoding: r.output, as: UTF8.self).split(whereSeparator: { "\n,".contains($0) }).compactMap { Double($0) }
        XCTAssertEqual(try XCTUnwrap(times.max()), 4, accuracy: 0.15, codec)
        // Loudness of the sound itself: the gap is silent and the tone is back after it.
        func level(from start: Double, to end: Double) throws -> Double {
            let pcm = try TestMedia.run(TestMedia.ffmpeg, ["-v", "error", "-i", output.path, "-map", "0:a:0", "-af", "aresample=async=1:first_pts=0,atrim=\(start):\(end)",
                                                           "-ac", "1", "-f", "f32le", "-"])
            let samples = pcm.output.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            return samples.isEmpty ? -1 : Double(samples.map { abs($0) }.max() ?? 0)
        }
        XCTAssertGreaterThan(try level(from: 0.2, to: 0.8), 0.05, codec)
        XCTAssertLessThan(try level(from: 1.3, to: 2.7), 0.01, codec)
        XCTAssertGreaterThan(try level(from: 3.3, to: 3.8), 0.05, codec)
    }

    /// A soundtrack that ends long before the picture must not stop the export.
    func testShortSoundtrack() async throws {
        let png = try TestMedia.patternPNG(width: 320, height: 240)
        for ext in ["mp4", "mkv"] {
            let url = folder.appendingPathComponent("short.\(ext)")
            let made = try TestMedia.run(TestMedia.ffmpeg, [
                "-hide_banner", "-y", "-loop", "1", "-framerate", "30", "-i", png.path, "-filter_complex", "sine=frequency=440:sample_rate=48000:duration=1[a]",
                "-t", "20", "-map", "0:v", "-map", "[a]", "-c:v", "h264_videotoolbox", "-b:v", "1M", "-pix_fmt", "yuv420p", "-c:a", "aac", url.path,
            ])
            XCTAssertEqual(made.status, 0, made.error)
            let media = try await MediaProbe.probe(url: url)
            let output = TestMedia.output("short-\(ext).mp4")
            let request = ExportRequest(media: media, crop: PixelRect(x: 0, y: 0, width: 160, height: 160),
                                        configuration: ExportConfiguration(container: .mp4, codec: .hevc), destination: output)
            let start = Date()
            let result = try await ExportCoordinator().export(request) { _ in }
            XCTAssertEqual(result.framesWritten, 600, accuracy: 2)
            XCTAssertLessThan(Date().timeIntervalSince(start), 45, "No waiting for sound that never comes")
        }
    }

    // MARK: Saving

    func testFailedReplaceKeepsTheOldFile() throws {
        let destination = folder.appendingPathComponent("movie.mp4")
        try Data("old".utf8).write(to: destination)
        XCTAssertThrowsError(try ExportJob.place(folder.appendingPathComponent("missing.mp4"), at: destination))
        XCTAssertEqual(try Data(contentsOf: destination), Data("old".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["movie.mp4"])

        let new = folder.appendingPathComponent("new.mp4")
        try Data("new".utf8).write(to: new)
        try ExportJob.place(new, at: destination)
        XCTAssertEqual(try Data(contentsOf: destination), Data("new".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["movie.mp4"])
    }

    func testAbandonedTemporaryFilesAreRemoved() throws {
        let old = folder.appendingPathComponent("Reframe-\(UUID().uuidString).mp4")
        let running = folder.appendingPathComponent("Reframe-\(UUID().uuidString).mov")
        let other = folder.appendingPathComponent("Reframe notes.mp4")
        for url in [old, running, other] { try Data([1]).write(to: url) }
        for url in [old, other] { try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-200_000)], ofItemAtPath: url.path) }
        ExportJob.removeAbandonedFiles(in: folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: running.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
    }

    // MARK: Energy

    @MainActor
    func testPausedPlaybackGoesQuiet() async throws {
        let media = try await MediaProbe.probe(url: try Fixtures.mkvH264AAC())
        let made = try await PlaybackEngineFactory.make(media: media, videoStreamIndex: try XCTUnwrap(media.primaryVideoStream).index)
        let engine = try XCTUnwrap(made as? FallbackPlaybackEngine)
        engine.volume = 0
        defer { engine.invalidate() }
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertTrue(engine.worker.isIdle, "Paused with frames ready")
        engine.play()
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertFalse(engine.worker.isIdle, "Playing")
        XCTAssertGreaterThan(engine.currentTime.seconds, 0.1)
    }
}
