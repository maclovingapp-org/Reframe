import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ReframeCore

/// Generates deterministic test media with the development-only FFmpeg CLI (built in
/// Vendor/, never bundled) and verifies exported files independently of Reframe's engine.
enum TestMedia {
    static let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let ffmpeg = repoRoot.appendingPathComponent("Vendor/ffmpeg/bin/ffmpeg").path
    static let ffprobe = repoRoot.appendingPathComponent("Vendor/ffmpeg/bin/ffprobe").path
    static let directory: URL = {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ReframeTestMedia-v4", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    static let outputDirectory: URL = {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ReframeTestOutput", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// 16 well-separated colours for a 4×4 block pattern.
    static let palette: [(UInt8, UInt8, UInt8)] = [
        (230, 25, 75), (60, 180, 75), (255, 225, 25), (0, 130, 200),
        (245, 130, 48), (145, 30, 180), (70, 240, 240), (240, 50, 230),
        (210, 245, 60), (250, 190, 212), (0, 128, 128), (220, 190, 255),
        (170, 110, 40), (255, 250, 200), (128, 0, 0), (40, 40, 40),
    ]

    /// Writes a PNG of a 4×4 colour grid.
    static func patternPNG(width: Int, height: Int) throws -> URL {
        let url = directory.appendingPathComponent("pattern-\(width)x\(height).png")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw XCTSkip("CGContext") }
        let bw = Double(width) / 4, bh = Double(height) / 4
        for row in 0..<4 {
            for col in 0..<4 {
                let c = palette[row * 4 + col]
                ctx.setFillColor(red: CGFloat(c.0) / 255, green: CGFloat(c.1) / 255, blue: CGFloat(c.2) / 255, alpha: 1)
                // CG origin is bottom-left; row 0 is the top of the image.
                ctx.fill(CGRect(x: Double(col) * bw, y: Double(height) - Double(row + 1) * bh, width: bw, height: bh))
            }
        }
        let image = ctx.makeImage()!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
        return url
    }

    @discardableResult
    static func run(_ tool: String, _ args: [String]) throws -> (status: Int32, output: Data, error: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, data, String(decoding: errData, as: UTF8.self))
    }

    /// Generates (once) a test clip: `pattern` video plus optional audio.
    static func make(_ name: String, width: Int = 640, height: Int = 360, seconds: Double = 2, rate: String = "30",
                     video: [String], audio: [String]? = ["-c:a", "aac", "-b:a", "128k"], extraInput: [String] = [],
                     extraOutput: [String] = [], audioChannels: Int = 2) throws -> URL {
        let url = directory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let png = try patternPNG(width: width, height: height)
        var args = ["-hide_banner", "-y"] + extraInput + ["-loop", "1", "-framerate", rate, "-i", png.path]
        // Filter-graph sources stand in for libavdevice's lavfi input (not built).
        if audio != nil {
            args += ["-filter_complex", "sine=frequency=440:sample_rate=48000:duration=\(seconds)[tone]"]
        }
        args += ["-t", String(seconds), "-map", "0:v"]
        if let audio {
            args += ["-map", "[tone]"] + audio + ["-ac", String(audioChannels)]
        }
        args += video + extraOutput + [url.path]
        let result = try run(ffmpeg, args)
        guard result.status == 0, FileManager.default.fileExists(atPath: url.path) else {
            try? FileManager.default.removeItem(at: url) // never cache a partial file
            throw NSError(domain: "TestMedia", code: Int(result.status), userInfo: [NSLocalizedDescriptionKey: "ffmpeg failed for \(name): \(result.error.suffix(800))"])
        }
        return url
    }

    // MARK: Verification

    struct Probe {
        let json: [String: Any]
        var streams: [[String: Any]] { json["streams"] as? [[String: Any]] ?? [] }
        var video: [String: Any]? { streams.first { $0["codec_type"] as? String == "video" } }
        var audio: [[String: Any]] { streams.filter { $0["codec_type"] as? String == "audio" } }
        var subtitles: [[String: Any]] { streams.filter { $0["codec_type"] as? String == "subtitle" } }
        var width: Int { video?["width"] as? Int ?? 0 }
        var height: Int { video?["height"] as? Int ?? 0 }
        var videoCodec: String { video?["codec_name"] as? String ?? "" }
        var pixelFormat: String { video?["pix_fmt"] as? String ?? "" }
        var duration: Double { Double((json["format"] as? [String: Any])?["duration"] as? String ?? "0") ?? 0 }
        var chapters: Int { (json["chapters"] as? [Any])?.count ?? 0 }
    }

    static func probe(_ url: URL) throws -> Probe {
        let r = try run(ffprobe, ["-v", "error", "-print_format", "json", "-show_streams", "-show_format", "-show_chapters", url.path])
        let json = try JSONSerialization.jsonObject(with: r.output) as? [String: Any] ?? [:]
        return Probe(json: json)
    }

    static func frameCount(_ url: URL) throws -> Int {
        let r = try run(ffprobe, ["-v", "error", "-select_streams", "v:0", "-count_frames", "-show_entries", "stream=nb_read_frames",
                                  "-of", "csv=p=0", url.path])
        return Int(String(decoding: r.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    /// An RGB frame decoded by the FFmpeg CLI (which applies display rotation).
    struct RGBFrame {
        let width: Int
        let height: Int
        let pixels: [UInt8]

        func pixel(_ x: Int, _ y: Int) -> (Int, Int, Int) {
            let i = (y * width + x) * 3
            return (Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2]))
        }

        func cropped(_ r: PixelRect) -> RGBFrame {
            var out = [UInt8](repeating: 0, count: r.width * r.height * 3)
            for y in 0..<r.height {
                let src = ((r.y + y) * width + r.x) * 3
                out.replaceSubrange((y * r.width * 3)..<((y + 1) * r.width * 3), with: pixels[src..<(src + r.width * 3)])
            }
            return RGBFrame(width: r.width, height: r.height, pixels: out)
        }

        /// Mean absolute difference per channel sample, ignoring a border where chroma
        /// subsampling and compression blur edges.
        func meanDifference(to other: RGBFrame, border: Int = 4) -> Double {
            guard width == other.width, height == other.height else { return .infinity }
            var total = 0, count = 0
            for y in border..<(height - border) {
                for x in border..<(width - border) {
                    let i = (y * width + x) * 3
                    total += abs(Int(pixels[i]) - Int(other.pixels[i])) + abs(Int(pixels[i + 1]) - Int(other.pixels[i + 1]))
                        + abs(Int(pixels[i + 2]) - Int(other.pixels[i + 2]))
                    count += 3
                }
            }
            return count > 0 ? Double(total) / Double(count) : .infinity
        }
    }

    /// Decodes one frame. The default `yuv444p` compares stored Y′CbCr values directly, so
    /// results don't depend on how a tool interprets colour tags; use `rgb24` for colour checks.
    static func frame(_ url: URL, at seconds: Double = 0.5, pixelFormat: String = "yuv444p") throws -> RGBFrame {
        let p = try probe(url)
        // Display size after rotation as the CLI renders it.
        var w = p.width, h = p.height
        if let sideData = p.video?["side_data_list"] as? [[String: Any]],
           let rotation = sideData.compactMap({ $0["rotation"] as? Int }).first, abs(rotation) % 180 == 90 {
            swap(&w, &h)
        }
        let r = try run(ffmpeg, ["-v", "error", "-ss", String(seconds), "-i", url.path, "-frames:v", "1",
                                 "-f", "rawvideo", "-pix_fmt", pixelFormat, "-"])
        guard r.status == 0, r.output.count == w * h * 3 else {
            throw NSError(domain: "TestMedia", code: 2, userInfo: [NSLocalizedDescriptionKey: "Frame extraction failed (\(r.output.count) bytes, expected \(w * h * 3)): \(r.error)"])
        }
        var pixels = [UInt8](r.output)
        if pixelFormat == "yuv444p" {
            // Planar → interleaved so samples are indexed like RGB triples.
            let n = w * h
            var packed = [UInt8](repeating: 0, count: n * 3)
            for i in 0..<n {
                packed[3 * i] = pixels[i]
                packed[3 * i + 1] = pixels[n + i]
                packed[3 * i + 2] = pixels[2 * n + i]
            }
            pixels = packed
        }
        return RGBFrame(width: w, height: h, pixels: pixels)
    }

    static func output(_ name: String) -> URL {
        let url = outputDirectory.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
        return url
    }
}

extension XCTestCase {
    /// Probes, exports, and verifies the crop region pixel-for-pixel against the source.
    @discardableResult
    func exportAndVerify(source: URL, crop: PixelRect, config: ExportConfiguration, name: String,
                         tolerance: Double = 7, sampleTime: Double = 0.5,
                         file: StaticString = #filePath, line: UInt = #line) async throws -> (ExportResult, TestMedia.Probe) {
        let media = try await MediaProbe.probe(url: source)
        let destination = TestMedia.output(name)
        let request = ExportRequest(media: media, crop: crop, configuration: config, destination: destination)
        let result = try await ExportCoordinator().export(request) { _ in }
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path), "Output missing", file: file, line: line)
        let probe = try TestMedia.probe(destination)
        let expectedSize = config.outputSize ?? crop.size
        XCTAssertEqual(probe.width, expectedSize.width, "width", file: file, line: line)
        XCTAssertEqual(probe.height, expectedSize.height, "height", file: file, line: line)
        if config.outputSize == nil {
            let sourceFrame = try TestMedia.frame(source, at: sampleTime)
            let outputFrame = try TestMedia.frame(destination, at: sampleTime)
            let expected = sourceFrame.cropped(crop)
            let diff = outputFrame.meanDifference(to: expected)
            XCTAssertLessThan(diff, tolerance, "Cropped pixels differ from the source region (mean diff \(diff))", file: file, line: line)
        }
        return (result, probe)
    }
}
