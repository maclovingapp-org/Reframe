internal import CFFmpeg
import AVFoundation
import CoreMedia
import Foundation

/// Runs one export: decode → GPU crop (→ scale) → encode → mux, streaming frame by frame
/// with bounded memory. Every frame is decoded once and encoded once.
public final class ExportCoordinator: @unchecked Sendable {
    private let cancelled = Locked(false)

    public init() {}

    /// Deletes temporary files of exports that never finished, from earlier runs.
    public static func removeAbandonedFiles() { ExportJob.removeAbandonedFiles() }

    /// Requests cancellation; the export stops at the next frame and removes partial output.
    public func cancel() { cancelled.withLock { $0 = true } }

    public func export(_ request: ExportRequest,
                       progress: @escaping @Sendable (ExportProgress) -> Void) async throws -> ExportResult {
        let plan = try ExportPipelineSelector.plan(for: request)
        let assets = try await NativeAssets.loadIfNeeded(request: request, plan: plan)
        let job = ExportJob(request: request, plan: plan, assets: assets, cancelled: cancelled, progress: progress)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // A dedicated queue keeps the long-running, partly blocking frame loop off
                // Swift's cooperative thread pool.
                DispatchQueue(label: "com.macloving.Reframe.export", qos: .userInitiated).async {
                    do {
                        continuation.resume(returning: try job.run())
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            self.cancel()
        }
    }
}

/// AVFoundation objects loaded asynchronously before the synchronous frame loop.
struct NativeAssets: @unchecked Sendable {
    var asset: AVURLAsset
    var videoTrack: AVAssetTrack?
    var audioTracks: [Int: AVAssetTrack]
    var audioFormats: [Int: CMFormatDescription]

    static func loadIfNeeded(request: ExportRequest, plan: ExportPlan) async throws -> NativeAssets? {
        guard plan.decodeBackend == .avFoundation, let stream = request.videoStream else { return nil }
        let asset = AVURLAsset(url: request.media.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        var audioByIndex: [Int: AVAssetTrack] = [:]
        var formats: [Int: CMFormatDescription] = [:]
        for info in request.media.audioStreams {
            guard let track = audioTracks.first(where: { Int($0.trackID) == info.trackID }) else { continue }
            audioByIndex[info.index] = track
            if let format = try await track.load(.formatDescriptions).first { formats[info.index] = format }
        }
        return NativeAssets(asset: asset, videoTrack: videoTracks.first { Int($0.trackID) == stream.trackID },
                            audioTracks: audioByIndex, audioFormats: formats)
    }
}

/// The synchronous export state machine (confined to the export queue).
final class ExportJob: @unchecked Sendable {
    private let request: ExportRequest
    private let plan: ExportPlan
    private let assets: NativeAssets?
    private let cancelled: Locked<Bool>
    private let progressHandler: @Sendable (ExportProgress) -> Void

    // Pipeline components.
    private var videoSource: VideoFrameSource!
    private var encoder: VideoEncoding!
    private var nativeMuxer: NativeMediaMuxer?
    private var ffmpegMuxer: FFmpegMuxer?
    private var processor: CropProcessor!
    private var scaler: PixelScaler?
    private var cropPool: PixelBufferPool?
    private var outputPool: PixelBufferPool?
    private var exporters: [TrackExporter] = []
    private var operation: CropOperation!
    private var packetHub: FFmpegPacketHub?
    /// One colour description for frame tags, encoder and container. Matching tags stop
    /// encoders from colour-converting (which shifts gamma) and keep output faithful.
    private var exportColor = ColorDescription.unspecified

    private struct InFlight {
        var buffer: CVPixelBuffer
        var done: DispatchSemaphore
        var succeeded: Locked<Bool>
        var times: [CMTime]
        var duration: CMTime
    }
    private var inFlight: [InFlight] = []
    private var framesEncoded = 0
    private var startDate = Date()
    private var lastProgress = Date.distantPast

    init(request: ExportRequest, plan: ExportPlan, assets: NativeAssets?, cancelled: Locked<Bool>,
         progress: @escaping @Sendable (ExportProgress) -> Void) {
        self.request = request
        self.plan = plan
        self.assets = assets
        self.cancelled = cancelled
        progressHandler = progress
    }

    private var isCancelled: Bool { cancelled.current }

    func run() throws -> ExportResult {
        let sourceURL = request.media.url
        let accessing = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessing { sourceURL.stopAccessingSecurityScopedResource() } }
        let destinationDirectory = request.destination.deletingLastPathComponent()
        let accessingDestination = destinationDirectory.startAccessingSecurityScopedResource()
        defer { if accessingDestination { destinationDirectory.stopAccessingSecurityScopedResource() } }

        guard let stream = request.videoStream else { throw MediaEngineError.decoderFailed("No video stream") }
        operation = CropOperation(crop: request.crop, orientation: stream.orientation, storedSize: stream.storedSize)
        try operation.validate()
        exportColor = stream.color.resolved(height: stream.storedSize.height)

        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("Reframe-\(UUID().uuidString)")
            .appendingPathExtension(request.configuration.container.fileExtension)
        startDate = Date()
        report(fraction: 0, phase: "Preparing")
        do {
            let result = try process(stream: stream, output: temp)
            try Self.place(temp, at: request.destination)
            return result
        } catch {
            nativeMuxer?.cancel()
            ffmpegMuxer?.cancel()
            try? FileManager.default.removeItem(at: temp)
            if isCancelled { throw MediaEngineError.cancelled }
            throw error
        }
    }

    // MARK: - Pipeline

    private func process(stream: VideoStreamInfo, output: URL) throws -> ExportResult {
        let config = request.configuration
        let media = request.media
        var videoHub: FFmpegPacketHub?
        var auxHub: FFmpegPacketHub?
        var nativeReader: AVAssetReader?
        var nativeAudioOutputs: [Int: AVAssetReaderTrackOutput] = [:]
        let audioViaFFmpeg = !(plan.usesNativeMuxer && plan.decodeBackend == .avFoundation)
        let ffmpegAudioStreams = audioViaFFmpeg ? Set(plan.audio.map(\.sourceIndex)) : []

        // Decoding.
        if plan.decodeBackend == .avFoundation {
            guard let assets, let track = assets.videoTrack else { throw MediaEngineError.decoderFailed("Video track unavailable") }
            let reader: AVAssetReader
            do { reader = try AVAssetReader(asset: assets.asset) } catch { throw MediaEngineError.decoderFailed(error.localizedDescription) }
            let videoOutput = AVAssetReaderTrackOutput(track: track, outputSettings: plan.frameFormat.pixelBufferAttributes)
            videoOutput.alwaysCopiesSampleData = false
            reader.add(videoOutput)
            if !audioViaFFmpeg {
                for audio in plan.audio {
                    guard let track = assets.audioTracks[audio.sourceIndex],
                          let info = media.audioStreams.first(where: { $0.index == audio.sourceIndex }) else { continue }
                    let settings: [String: Any]? = audio.action == .copy ? nil : Self.pcmReaderSettings(channels: Self.outputChannels(info))
                    let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
                    output.alwaysCopiesSampleData = false
                    if reader.canAdd(output) {
                        reader.add(output)
                        nativeAudioOutputs[audio.sourceIndex] = output
                    }
                }
            }
            guard reader.startReading() else {
                throw MediaEngineError.decoderFailed(reader.error?.localizedDescription ?? "Couldn’t start reading")
            }
            nativeReader = reader
            videoSource = NativeVideoFrameSource(reader: reader, output: videoOutput)
        } else {
            let demuxer = try FFmpegDemuxer(url: media.url)
            let streams = Set([stream.index]).union(ffmpegAudioStreams).union(plan.subtitleStreams)
            let hub = FFmpegPacketHub(demuxer: demuxer, streams: streams)
            videoHub = hub
            videoSource = try FFmpegVideoFrameSource(hub: hub, streamIndex: stream.index, outputFormat: plan.frameFormat,
                                                     color: exportColor, frameRate: stream.frameRate,
                                                     preferHardware: config.preferHardwareDecoding)
        }
        if videoHub == nil && (!ffmpegAudioStreams.isEmpty || (config.container == .mkv && (!plan.subtitleStreams.isEmpty || media.chapterCount > 0))) {
            let demuxer = try FFmpegDemuxer(url: media.url)
            auxHub = FFmpegPacketHub(demuxer: demuxer, streams: ffmpegAudioStreams.union(plan.subtitleStreams))
        }
        let streamHub = videoHub ?? auxHub
        packetHub = streamHub

        // Encoding.
        let settings = VideoEncoderSettings(
            codec: config.codec, size: plan.outputSize, inputFormat: plan.frameFormat, quality: config.quality,
            performance: config.performance, hardwarePolicy: config.hardwareEncoding, bitrateMbps: config.bitrateMbps,
            frameRate: config.frameRate ?? stream.frameRate, color: exportColor,
            hdr: config.preserveHDR ? stream.hdr : nil, pixelAspect: stream.pixelAspect)
        encoder = plan.encoderIsLibavcodec ? try LibavcodecVideoEncoder(settings: settings) : try VideoToolboxEncoder(settings: settings)

        // Muxing.
        if plan.usesNativeMuxer {
            nativeMuxer = try NativeMediaMuxer(url: output, container: config.container)
        } else {
            ffmpegMuxer = try FFmpegMuxer(url: output, container: config.container, video: .init(
                color: exportColor, hdr: config.preserveHDR ? stream.hdr : nil,
                pixelAspect: stream.pixelAspect, frameRate: config.frameRate ?? stream.frameRate))
        }

        // Frame processing.
        do {
            processor = try MetalCropProcessor()
        } catch {
            processor = CoreImageCropProcessor()
        }
        if plan.isScaling {
            scaler = try PixelScaler()
            cropPool = try PixelBufferPool(size: plan.cropSize, format: plan.frameFormat, minimumBufferCount: 4)
        }
        if encoder.pixelBufferPool == nil {
            outputPool = try PixelBufferPool(size: plan.outputSize, format: plan.frameFormat, minimumBufferCount: 4)
        }

        // The first frame anchors the output timeline at zero; audio keeps its offset to it.
        guard let first = try videoSource.nextFrame() else { throw MediaEngineError.decoderFailed("The video contains no decodable frames.") }
        let offset = first.pts.isValid ? first.pts : .zero

        // Audio and subtitle tracks (must be configured before the first video sample).
        for audio in plan.audio {
            guard let info = media.audioStreams.first(where: { $0.index == audio.sourceIndex }) else { continue }
            if let muxer = nativeMuxer {
                if let output = nativeAudioOutputs[audio.sourceIndex] {
                    let mode: NativeMediaMuxer.AudioMode
                    switch audio.action {
                    case .copy:
                        guard let format = assets?.audioFormats[audio.sourceIndex] else { continue }
                        mode = .passthrough(format)
                    case .alac:
                        mode = .alac(channels: Self.outputChannels(info), sampleRate: Double(info.sampleRate))
                    default:
                        mode = .aac(channels: Self.outputChannels(info), sampleRate: Double(info.sampleRate), sourceHint: nil)
                    }
                    let index = try muxer.addAudioTrack(mode, language: info.language)
                    exporters.append(NativeAudioTrackExporter(output: output, reader: nativeReader, muxer: muxer, track: index, offset: offset))
                } else if let hub = streamHub, let par = hub.demuxer.codecParameters(audio.sourceIndex) {
                    if audio.action == .copy, let format = FFmpegAACPassthroughExporter.passthroughFormat(for: par),
                       let index = try? muxer.addAudioTrack(.passthrough(format), language: info.language) {
                        exporters.append(FFmpegAACPassthroughExporter(hub: hub, streamIndex: audio.sourceIndex, format: format,
                                                                      muxer: muxer, track: index, offset: offset))
                    } else {
                        let channels = Self.outputChannels(info)
                        let rate = Int(NativeMediaMuxer.aacSampleRate(Double(info.sampleRate)))
                        let decoder = try FFmpegAudioDecoder(parameters: par, timeBase: hub.demuxer.timeBase(audio.sourceIndex),
                                                             channels: channels, sampleRate: rate, planar: false)
                        let mode: NativeMediaMuxer.AudioMode = audio.action == .alac
                            ? .alac(channels: channels, sampleRate: Double(rate))
                            : .aac(channels: channels, sampleRate: Double(rate), sourceHint: nil)
                        let index = try muxer.addAudioTrack(mode, language: info.language)
                        exporters.append(FFmpegToNativeAudioExporter(hub: hub, streamIndex: audio.sourceIndex, decoder: decoder,
                                                                     muxer: muxer, track: index, offset: offset))
                    }
                }
            } else if let muxer = ffmpegMuxer, let hub = streamHub, let source = hub.demuxer.stream(audio.sourceIndex) {
                if audio.action == .copy {
                    let out = try muxer.addCopiedStream(from: source)
                    exporters.append(FFmpegStreamCopyExporter(hub: hub, streamIndex: audio.sourceIndex, muxer: muxer, outputStream: out, offset: offset,
                                                              containerKeepsTimes: config.container == .mkv))
                } else {
                    exporters.append(try FFmpegAudioTranscodeExporter(hub: hub, streamIndex: audio.sourceIndex, muxer: muxer,
                                                                      language: info.language, offset: offset))
                }
            }
        }
        if let muxer = ffmpegMuxer, let hub = streamHub {
            for index in plan.subtitleStreams {
                guard let source = hub.demuxer.stream(index) else { continue }
                let out = try muxer.addCopiedStream(from: source)
                exporters.append(FFmpegStreamCopyExporter(hub: hub, streamIndex: index, muxer: muxer, outputStream: out, offset: offset))
            }
            if let ctx = hub.demuxer.context { muxer.copyChapters(from: ctx) }
        }

        try runLoop(first: first, offset: offset, stream: stream)

        report(fraction: 1, phase: "Finishing")
        if let nativeMuxer { try nativeMuxer.finish() }
        if let ffmpegMuxer { try ffmpegMuxer.finish() }

        return ExportResult(
            url: request.destination, outputSize: plan.outputSize, framesWritten: framesEncoded,
            duration: Date().timeIntervalSince(startDate), decodeBackend: videoSource.backend,
            encoderDescription: encoder.encoderDescription, usedHardwareEncoder: encoder.usesHardware,
            processorName: processor.name, audioTracksWritten: exporters.count - plan.subtitleStreams.count)
    }

    /// Interleaves video frames with audio/subtitle units in timestamp order.
    private func runLoop(first: DecodedFrame, offset: CMTime, stream: VideoStreamInfo) throws {
        let duration = request.media.duration
        // Constant-rate codecs (Theora) get the source's nominal rate when none is chosen,
        // so variable-rate input is retimed by sample-and-hold instead of colliding.
        let fixedRate = request.configuration.frameRate
            ?? (request.configuration.codec.requiresConstantFrameRate ? (stream.frameRate > 0 ? stream.frameRate : 30) : nil)
        let tick = fixedRate.map { CMTime(seconds: 1 / $0, preferredTimescale: 90_000) }
        let nominalDuration = tick ?? stream.frameDuration
        var nextTickIndex: Int64 = 0
        var held: (frame: DecodedFrame, time: CMTime)?
        var pending: DecodedFrame? = first
        var videoDone = false

        func relative(_ frame: DecodedFrame) -> CMTime { CMTimeSubtract(frame.pts, offset) }

        /// Output times at which `frame` (shown from `start` until `end`) should appear.
        func ticks(until end: CMTime) -> [CMTime] {
            guard let fixedRate else { return [] }
            var times: [CMTime] = []
            while true {
                let time = CMTime(seconds: Double(nextTickIndex) / fixedRate, preferredTimescale: 90_000)
                guard time < end else { break }
                times.append(time)
                nextTickIndex += 1
            }
            return times
        }

        while true {
            if isCancelled { throw MediaEngineError.cancelled }
            let videoTime = pending.map(relative) ?? .positiveInfinity

            // Write any audio/subtitle unit that is due before the next video frame.
            var earliest: (TrackExporter, CMTime)?
            for exporter in exporters {
                guard let t = try exporter.peekTime() else {
                    try exporter.finish()
                    continue
                }
                if earliest == nil || t < earliest!.1 { earliest = (exporter, t) }
            }
            if let (exporter, time) = earliest, time <= videoTime || videoDone {
                try exporter.writeNext()
                continue
            }
            if videoDone { break }

            guard let frame = pending else {
                // End of video: flush the frame-rate converter, GPU work and the encoder.
                if let held {
                    let end = CMTimeAdd(held.time, stream.frameDuration)
                    let times = ticks(until: end)
                    if !times.isEmpty { try submit(held.frame, times: times, duration: nominalDuration) }
                }
                while !inFlight.isEmpty { try completeOldest() }
                try encoder.finish()
                try writeEncodedVideo()
                try nativeMuxer?.finishVideo()
                videoDone = true
                packetHub?.readAheadLimit = nil // nothing left to interleave with
                continue
            }

            let time = relative(frame)
            if tick != nil {
                if let held {
                    let times = ticks(until: time)
                    if !times.isEmpty { try submit(held.frame, times: times, duration: nominalDuration) }
                }
                held = (frame, time)
            } else {
                try submit(frame, times: [time], duration: nominalDuration)
            }
            report(time: time, duration: duration)
            pending = try videoSource.nextFrame()
        }
        for exporter in exporters { try exporter.finish() }
    }

    // MARK: - Frame submission

    private func makeOutputBuffer() throws -> CVPixelBuffer {
        if let pool = encoder.pixelBufferPool {
            var buffer: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
            if status == kCVReturnSuccess, let buffer { return buffer }
        }
        if outputPool == nil {
            outputPool = try PixelBufferPool(size: plan.outputSize, format: plan.frameFormat, minimumBufferCount: 4)
        }
        return try outputPool!.makeBuffer()
    }

    /// Crops `frame` on the GPU; encoding happens once the GPU has finished, keeping a
    /// couple of frames in flight so decode, GPU and encoder work overlap.
    private func submit(_ frame: DecodedFrame, times: [CMTime], duration: CMTime) throws {
        let destination = try scaler == nil ? makeOutputBuffer() : cropPool!.makeBuffer()
        CVBufferPropagateAttachments(frame.pixelBuffer, destination)
        ColorAttachments.apply(exportColor, to: destination)
        let done = DispatchSemaphore(value: 0)
        let succeeded = Locked(true)
        try processor.process(frame.pixelBuffer, into: destination, operation: operation) { ok in
            succeeded.withLock { $0 = ok }
            done.signal()
        }
        inFlight.append(InFlight(buffer: destination, done: done, succeeded: succeeded, times: times, duration: duration))
        while inFlight.count > 2 { try completeOldest() }
    }

    private func completeOldest() throws {
        let item = inFlight.removeFirst()
        item.done.wait()
        guard item.succeeded.current else { throw MediaEngineError.processingFailed("The GPU crop failed.") }
        var buffer = item.buffer
        if let scaler {
            let scaled = try makeOutputBuffer()
            CVBufferPropagateAttachments(buffer, scaled)
            try scaler.scale(buffer, into: scaled)
            buffer = scaled
        }
        // One held frame can stand for hours after a timestamp jump: stay cancellable and pass the output on.
        for (index, time) in item.times.enumerated() {
            if index % 32 == 31 {
                if isCancelled { throw MediaEngineError.cancelled }
                try writeEncodedVideo()
            }
            try encoder.encode(buffer, pts: time, duration: item.duration)
            framesEncoded += 1
        }
        try writeEncodedVideo()
    }

    private func writeEncodedVideo() throws {
        for sample in try encoder.takeOutput() {
            if let nativeMuxer {
                try nativeMuxer.writeVideo(sample)
            } else if let ffmpegMuxer {
                try ffmpegMuxer.writeVideo(sample, libavcodecEncoder: encoder as? LibavcodecVideoEncoder)
            }
        }
    }

    // MARK: - Helpers

    static func outputChannels(_ info: AudioStreamInfo) -> Int {
        FFmpegAudioDecoder.preferredChannels(for: info.channels)
    }

    static func pcmReaderSettings(channels: Int) -> [String: Any] {
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = channels == 1 ? kAudioChannelLayoutTag_Mono
            : (channels == 6 ? kAudioChannelLayoutTag_MPEG_5_1_A : kAudioChannelLayoutTag_Stereo)
        return [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
            AVNumberOfChannelsKey: channels,
            AVChannelLayoutKey: Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size),
        ]
    }

    private func report(time: CMTime, duration: Double) {
        let now = Date()
        guard now.timeIntervalSince(lastProgress) > 0.1 else { return }
        let fraction = duration > 0 ? min(max(time.seconds / duration, 0), 1) : -1
        report(fraction: fraction, phase: "Exporting")
    }

    private func report(fraction: Double, phase: String) {
        let now = Date()
        lastProgress = now
        let elapsed = now.timeIntervalSince(startDate)
        let fps = elapsed > 0 ? Double(framesEncoded) / elapsed : 0
        let remaining: TimeInterval? = fraction > 0.02 && fraction < 1 ? elapsed * (1 - fraction) / fraction : nil
        progressHandler(ExportProgress(fraction: fraction, framesProcessed: framesEncoded, framesPerSecond: fps,
                                       elapsed: elapsed, estimatedRemaining: remaining, phase: phase))
    }

    /// Moves the finished file into place, replacing an existing file the user chose to overwrite. Whatever goes wrong,
    /// the file that was there before stays or comes back.
    static func place(_ temp: URL, at destination: URL) throws {
        let fm = FileManager.default
        do {
            if fm.fileExists(atPath: destination.path) {
                _ = try fm.replaceItemAt(destination, withItemAt: temp)
            } else {
                try fm.moveItem(at: temp, to: destination)
            }
            return
        } catch {
            // Replacing across disks can fail: copy next to the destination first, then swap.
        }
        let folder = destination.deletingLastPathComponent()
        let staged = folder.appendingPathComponent(".\(UUID().uuidString).reframe-partial")
        let backup = folder.appendingPathComponent(".\(UUID().uuidString).reframe-previous")
        do {
            try fm.copyItem(at: temp, to: staged)
            let replacing = fm.fileExists(atPath: destination.path)
            if replacing { try fm.moveItem(at: destination, to: backup) }
            do {
                try fm.moveItem(at: staged, to: destination)
            } catch {
                if replacing { try? fm.moveItem(at: backup, to: destination) }
                throw error
            }
            try? fm.removeItem(at: backup)
            try? fm.removeItem(at: temp)
        } catch {
            try? fm.removeItem(at: staged)
            throw MediaEngineError.destinationUnavailable(error.localizedDescription)
        }
    }

    /// Finished-file leftovers of exports that were cut short by a crash or a power cut (they can be many gigabytes).
    static func removeAbandonedFiles(in folder: URL = FileManager.default.temporaryDirectory, olderThan age: TimeInterval = 86_400) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for file in files where file.lastPathComponent.wholeMatch(of: /Reframe-[0-9A-F-]{36}\.(mp4|mov|mkv).*/) != nil {
            let changed = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .now
            if Date().timeIntervalSince(changed) > age { try? fm.removeItem(at: file) }
        }
    }
}
