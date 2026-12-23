import Darwin
import XCTest
@testable import ReframeCore

/// Memory stability (always run) and throughput benchmarks (run with
/// `TEST_RUNNER_REFRAME_BENCHMARKS=1`). Benchmarks print measured numbers only.
final class PerformanceTests: XCTestCase {
    static func footprint() -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Int64(info.phys_footprint) : 0
    }

    static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6 + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
    }

    struct Measurement {
        var seconds: Double
        var fps: Double
        var peakMB: Double
        var cpuPercent: Double
        var result: ExportResult
        /// Footprint samples at ~25 % and ~95 % progress.
        var midMB: Double
        var lateMB: Double
    }

    func measureExport(_ url: URL, crop: PixelRect, config: ExportConfiguration, name: String) async throws -> Measurement {
        let media = try await MediaProbe.probe(url: url)
        let request = ExportRequest(media: media, crop: crop, configuration: config, destination: TestMedia.output(name))
        let baseline = Self.footprint()
        let peak = Locked(baseline), mid = Locked(Int64(0)), late = Locked(Int64(0))
        let sampling = Locked(true)
        let sampler = Thread {
            while sampling.current {
                let f = Self.footprint()
                peak.withLock { $0 = max($0, f) }
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        sampler.start()
        let cpu0 = Self.cpuSeconds()
        let start = Date()
        let result = try await ExportCoordinator().export(request) { p in
            if p.fraction >= 0.25 && mid.current == 0 { mid.withLock { $0 = Self.footprint() } }
            if p.fraction >= 0.95 && late.current == 0 { late.withLock { $0 = Self.footprint() } }
        }
        let wall = Date().timeIntervalSince(start)
        let cpu = Self.cpuSeconds() - cpu0
        sampling.withLock { $0 = false }
        let mb = { (v: Int64) in Double(v - baseline) / 1_048_576 }
        return Measurement(seconds: wall, fps: Double(result.framesWritten) / wall, peakMB: mb(peak.current),
                           cpuPercent: cpu / wall * 100 / Double(ProcessInfo.processInfo.activeProcessorCount),
                           result: result, midMB: mb(mid.current), lateMB: mb(late.current))
    }

    /// Long exports must not accumulate memory (bounded queues, pooled buffers).
    func testMemoryStableDuringLongExport() async throws {
        let m = try await measureExport(try Fixtures.longMP4(), crop: PixelRect(x: 240, y: 0, width: 1440, height: 1080),
                                        config: ExportConfiguration(container: .mp4, codec: .hevc), name: "perf-memory.mp4")
        print(String(format: "MEMORY 1080p 20 s: peak +%.0f MB, at 25%% +%.0f MB, at 95%% +%.0f MB", m.peakMB, m.midMB, m.lateMB))
        XCTAssertLessThan(m.peakMB, 400, "Peak memory over baseline")
        XCTAssertLessThan(m.lateMB - m.midMB, 40, "Memory grows during export")
    }

    // MARK: Benchmarks

    private func requireBenchmarks() throws {
        guard ProcessInfo.processInfo.environment["REFRAME_BENCHMARKS"] == "1" else {
            throw XCTSkip("Set TEST_RUNNER_REFRAME_BENCHMARKS=1 to run benchmarks")
        }
    }

    /// Moving content (testsrc2) so encoders do realistic work.
    private func clip(_ name: String, width: Int, height: Int, seconds: Int, codec: [String]) throws -> URL {
        let url = TestMedia.directory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let r = try TestMedia.run(TestMedia.ffmpeg, [
            "-hide_banner", "-y", "-filter_complex",
            "testsrc2=size=\(width)x\(height):rate=30:duration=\(seconds)[v];sine=frequency=440:sample_rate=48000:duration=\(seconds)[a]",
            "-map", "[v]", "-map", "[a]", "-c:a", "aac",
        ] + codec + [url.path])
        guard r.status == 0 else { throw NSError(domain: "bench", code: 1, userInfo: [NSLocalizedDescriptionKey: r.error]) }
        return url
    }

    private func report(_ label: String, _ m: Measurement) {
        print(String(format: "BENCH %-42@ %6.2f s  %7.1f fps  peak +%4.0f MB  CPU %4.0f%%  [%@ · %@]",
                     label as NSString, m.seconds, m.fps, m.peakMB, m.cpuPercent,
                     m.result.decodeBackend.rawValue as NSString, m.result.encoderDescription as NSString))
    }

    func testBenchmarks() async throws {
        try requireBenchmarks()
        let h264_1080 = try clip("bench_1080p_h264.mp4", width: 1920, height: 1080, seconds: 10, codec: ["-c:v", "h264_videotoolbox", "-b:v", "12M", "-pix_fmt", "yuv420p"])
        let h264_1080_mkv = try clip("bench_1080p_h264.mkv", width: 1920, height: 1080, seconds: 10, codec: ["-c:v", "h264_videotoolbox", "-b:v", "12M", "-pix_fmt", "yuv420p"])
        let hevc_1080_mkv = try clip("bench_1080p_hevc.mkv", width: 1920, height: 1080, seconds: 10, codec: ["-c:v", "hevc_videotoolbox", "-b:v", "8M", "-pix_fmt", "yuv420p"])
        let h264_4k = try clip("bench_4k_h264.mp4", width: 3840, height: 2160, seconds: 5, codec: ["-c:v", "h264_videotoolbox", "-b:v", "40M", "-pix_fmt", "yuv420p"])
        let hevc_4k_mkv = try clip("bench_4k_hevc.mkv", width: 3840, height: 2160, seconds: 5, codec: ["-c:v", "hevc_videotoolbox", "-b:v", "30M", "-pix_fmt", "yuv420p"])
        let av1_4k_mkv = try clip("bench_4k_av1.mkv", width: 3840, height: 2160, seconds: 5, codec: ["-c:v", "libsvtav1", "-preset", "10", "-crf", "35", "-pix_fmt", "yuv420p"])
        let prores = try clip("bench_1080p_prores.mov", width: 1920, height: 1080, seconds: 10, codec: ["-c:v", "prores_ks", "-profile:v", "2", "-pix_fmt", "yuv422p10le"])

        let crop1080 = PixelRect(x: 420, y: 0, width: 1080, height: 1080)
        let crop4k = PixelRect(x: 960, y: 540, width: 1920, height: 1080)
        let h264 = ExportConfiguration(container: .mp4, codec: .h264)
        let hevc = ExportConfiguration(container: .mp4, codec: .hevc)

        report("1080p H.264 MP4 → H.264 (native A)", try await measureExport(h264_1080, crop: crop1080, config: h264, name: "b1.mp4"))
        report("1080p H.264 MKV → H.264 (hybrid B)", try await measureExport(h264_1080_mkv, crop: crop1080, config: h264, name: "b2.mp4"))
        var softwareDecode = h264
        softwareDecode.preferHardwareDecoding = false
        report("1080p H.264 MKV → H.264 (software decode C)", try await measureExport(h264_1080_mkv, crop: crop1080, config: softwareDecode, name: "b3.mp4"))
        report("1080p HEVC MKV → HEVC", try await measureExport(hevc_1080_mkv, crop: crop1080, config: hevc, name: "b4.mp4"))
        var fastest = hevc
        fastest.performance = .fastest
        report("1080p HEVC MKV → HEVC (Fastest)", try await measureExport(hevc_1080_mkv, crop: crop1080, config: fastest, name: "b5.mp4"))
        var best = hevc
        best.performance = .highestQuality
        report("1080p HEVC MKV → HEVC (Highest Quality)", try await measureExport(hevc_1080_mkv, crop: crop1080, config: best, name: "b6.mp4"))
        var softwareEncode = h264
        softwareEncode.hardwareEncoding = .softwareOnly
        report("1080p H.264 MP4 → H.264 (software encode D)", try await measureExport(h264_1080, crop: crop1080, config: softwareEncode, name: "b7.mp4"))
        report("4K H.264 MP4 → H.264 1080p crop", try await measureExport(h264_4k, crop: crop4k, config: h264, name: "b8.mp4"))
        report("4K HEVC MKV → HEVC 1080p crop", try await measureExport(hevc_4k_mkv, crop: crop4k, config: hevc, name: "b9.mp4"))
        report("4K HEVC MKV → HEVC full frame", try await measureExport(hevc_4k_mkv, crop: PixelRect(x: 0, y: 0, width: 3840, height: 2160), config: hevc, name: "b10.mp4"))
        report("4K AV1 MKV → HEVC 1080p crop", try await measureExport(av1_4k_mkv, crop: crop4k, config: hevc, name: "b11.mp4"))
        var av1Software = hevc
        av1Software.preferHardwareDecoding = false
        report("4K AV1 MKV → HEVC (dav1d software decode)", try await measureExport(av1_4k_mkv, crop: crop4k, config: av1Software, name: "b12.mp4"))
        report("1080p ProRes MOV → ProRes", try await measureExport(prores, crop: crop1080, config: ExportConfiguration(container: .mov, codec: .proRes), name: "b13.mov"))
        report("1080p ProRes MOV → MKV ProRes", try await measureExport(prores, crop: crop1080, config: ExportConfiguration(container: .mkv, codec: .proRes), name: "b14.mkv"))
        var av1Out = ExportConfiguration(container: .mkv, codec: .av1)
        av1Out.performance = .fastest
        report("1080p H.264 → AV1 (SVT-AV1, Fastest)", try await measureExport(h264_1080, crop: crop1080, config: av1Out, name: "b15.mkv"))
    }

    /// Compares the Metal crop kernel with the Core Image path on 4K frames.
    func testCropProcessorBenchmark() throws {
        try requireBenchmarks()
        let format = FrameFormat.nv12
        let source = try PixelBufferPool(size: PixelSize(width: 3840, height: 2160), format: format).makeBuffer()
        let destinationPool = try PixelBufferPool(size: PixelSize(width: 1920, height: 1080), format: format, minimumBufferCount: 8)
        let operation = CropOperation(crop: PixelRect(x: 960, y: 540, width: 1920, height: 1080), orientation: .identity,
                                      storedSize: PixelSize(width: 3840, height: 2160))
        for processor in [try MetalCropProcessor() as CropProcessor, CoreImageCropProcessor()] {
            let iterations = 300
            let start = Date()
            for _ in 0..<iterations {
                let dest = try destinationPool.makeBuffer()
                let done = DispatchSemaphore(value: 0)
                try processor.process(source, into: dest, operation: operation) { _ in done.signal() }
                done.wait()
            }
            let ms = Date().timeIntervalSince(start) / Double(iterations) * 1000
            print(String(format: "BENCH crop 4K→1080p %-10@ %.3f ms/frame", processor.name as NSString, ms))
        }
    }
}
