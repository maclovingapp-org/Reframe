internal import CFFmpeg
import AVFoundation
import CoreMedia

/// Produces decoded frames in presentation order.
protocol VideoFrameSource: AnyObject {
    var backend: DecodeBackend { get }
    func nextFrame() throws -> DecodedFrame?
}

/// Routes packets from one demuxer to several consumers (video decoder, audio tracks),
/// so a file is read once even when several of its streams are processed.
final class FFmpegPacketHub {
    let demuxer: FFmpegDemuxer
    private var queues: [Int: [FFPacket?]] = [:]
    private var heads: [Int: Int] = [:]
    private(set) var reachedEnd = false
    private(set) var queuedBytes = 0
    /// How much of the other streams `prefetch` may hold while it looks for a packet. A subtitle can be an hour away;
    /// without a limit the whole video would be read into memory to find it. nil = no limit (the video is finished).
    var readAheadLimit: Int? = 64 << 20

    init(demuxer: FFmpegDemuxer, streams: Set<Int>) {
        self.demuxer = demuxer
        demuxer.select(streams: streams)
        for s in streams {
            queues[s] = []
            heads[s] = 0
        }
    }

    /// The next packet for `stream`, reading ahead (and buffering other streams) as needed.
    func next(for stream: Int) throws -> FFPacket? {
        if let packet = dequeue(stream) { return packet }
        while !reachedEnd {
            guard let packet = try demuxer.readPacket() else {
                reachedEnd = true
                break
            }
            if packet.streamIndex == stream { return packet }
            enqueue(packet)
        }
        return nil
    }

    private func enqueue(_ packet: FFPacket) {
        guard queues[packet.streamIndex] != nil else { return }
        queues[packet.streamIndex]!.append(packet)
        queuedBytes += packet.size
    }

    /// Whether `next` and `peek` can answer for `stream` now. False means its next packet is further away than
    /// `readAheadLimit` allows: ask again after more of the other streams has been used.
    func prefetch(_ stream: Int) throws -> Bool {
        while !hasQueued(stream), !reachedEnd {
            if let readAheadLimit, queuedBytes >= readAheadLimit { return false }
            guard let packet = try demuxer.readPacket() else {
                reachedEnd = true
                break
            }
            enqueue(packet)
        }
        return true
    }

    private func hasQueued(_ stream: Int) -> Bool { (heads[stream] ?? 0) < (queues[stream]?.count ?? 0) }

    /// Peeks at the next packet for `stream` without consuming it.
    func peek(for stream: Int) throws -> FFPacket? {
        if let q = queues[stream], let h = heads[stream], h < q.count { return q[h] }
        guard let packet = try next(for: stream) else { return nil }
        // Put it back at the head.
        let h = heads[stream] ?? 0
        if h > 0 {
            heads[stream] = h - 1
            queues[stream]![h - 1] = packet
        } else {
            queues[stream]!.insert(packet, at: 0)
        }
        queuedBytes += packet.size
        return packet
    }

    private func dequeue(_ stream: Int) -> FFPacket? {
        guard var h = heads[stream], h < queues[stream]?.count ?? 0, let packet = queues[stream]![h] else { return nil }
        queues[stream]![h] = nil // let go of the data now, not when the queue is compacted
        queuedBytes -= packet.size
        h += 1
        if h > 64 && h * 2 > queues[stream]!.count {
            queues[stream]!.removeFirst(h)
            h = 0
        }
        heads[stream] = h
        return packet
    }

    /// Clears buffered packets (after a seek).
    func reset() {
        for key in queues.keys {
            queues[key] = []
            heads[key] = 0
        }
        queuedBytes = 0
        reachedEnd = false
    }
}

/// Decodes one video stream from a packet hub, preferring VideoToolbox and falling back
/// to software decoding transparently if the hardware path fails.
final class FFmpegVideoFrameSource: VideoFrameSource {
    let hub: FFmpegPacketHub
    let streamIndex: Int
    private let outputFormat: FrameFormat
    private let color: ColorDescription
    private let frameRate: Double
    private var decoder: VideoDecoding
    private var ready: [DecodedFrame] = []
    private var readyHead = 0
    private var primingPackets: [FFPacket] = []
    private var primed = false
    private var finished = false
    private var waitingForKeyframe = false

    var backend: DecodeBackend { decoder.backend }

    init(hub: FFmpegPacketHub, streamIndex: Int, outputFormat: FrameFormat, color: ColorDescription,
         frameRate: Double, preferHardware: Bool) throws {
        self.hub = hub
        self.streamIndex = streamIndex
        self.outputFormat = outputFormat
        self.color = color
        self.frameRate = frameRate
        guard let par = hub.demuxer.codecParameters(streamIndex) else {
            throw MediaEngineError.decoderFailed("Missing video stream")
        }
        let tb = hub.demuxer.timeBase(streamIndex)
        var chosen: VideoDecoding?
        if preferHardware, VideoToolboxDecoder.supports(codecID: Int32(bitPattern: par.pointee.codec_id.rawValue)) {
            chosen = try? VideoToolboxDecoder(parameters: par, timeBase: tb, outputFormat: outputFormat, color: color)
        }
        if let chosen {
            decoder = chosen
        } else {
            decoder = try FFmpegSoftwareDecoder(parameters: par, timeBase: tb, outputFormat: outputFormat, color: color, frameRate: frameRate)
            primed = true
        }
    }

    private func makeSoftwareDecoder() throws -> VideoDecoding {
        guard let par = hub.demuxer.codecParameters(streamIndex) else { throw MediaEngineError.decoderFailed("Missing video stream") }
        return try FFmpegSoftwareDecoder(parameters: par, timeBase: hub.demuxer.timeBase(streamIndex),
                                         outputFormat: outputFormat, color: color, frameRate: frameRate)
    }

    func nextFrame() throws -> DecodedFrame? {
        while readyHead >= ready.count {
            ready.removeAll(keepingCapacity: true)
            readyHead = 0
            if finished { return nil }
            guard let packet = try hub.next(for: streamIndex) else {
                ready = try decoder.drain()
                finished = true
                continue
            }
            if waitingForKeyframe {
                guard packet.isKeyframe else { continue }
                waitingForKeyframe = false
            }
            do {
                if !primed { primingPackets.append(packet) }
                ready = try decoder.decode(packet)
                if !primed && !ready.isEmpty {
                    primed = true
                    primingPackets.removeAll()
                }
            } catch where decoder.backend == .ffmpegVideoToolbox {
                // Hardware decoding failed: continue in software without losing frames.
                decoder = try makeSoftwareDecoder()
                if !primed {
                    primed = true
                    var recovered: [DecodedFrame] = []
                    for p in primingPackets { recovered += try decoder.decode(p) }
                    primingPackets.removeAll()
                    ready = recovered
                } else {
                    waitingForKeyframe = true
                }
            }
        }
        defer { readyHead += 1 }
        return ready[readyHead]
    }

    /// Repositions decoding at the keyframe before `time` (frames before `time` will
    /// still be produced; callers discard them for accurate seeks).
    func seek(to time: CMTime) throws {
        try hub.demuxer.seek(streamIndex: streamIndex, to: time)
        hub.reset()
        decoder.reset()
        ready.removeAll()
        readyHead = 0
        finished = false
        primingPackets.removeAll()
    }
}

/// Native decoding with `AVAssetReader` (VideoToolbox under the hood).
final class NativeVideoFrameSource: VideoFrameSource {
    let backend = DecodeBackend.avFoundation
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput

    init(reader: AVAssetReader, output: AVAssetReaderTrackOutput) {
        self.reader = reader
        self.output = output
    }

    func nextFrame() throws -> DecodedFrame? {
        while true {
            guard let sample = output.copyNextSampleBuffer() else {
                if reader.status == .failed {
                    throw MediaEngineError.decoderFailed(reader.error?.localizedDescription ?? "AVAssetReader failed")
                }
                return nil
            }
            guard let image = CMSampleBufferGetImageBuffer(sample) else { continue }
            return DecodedFrame(pixelBuffer: image, pts: CMSampleBufferGetPresentationTimeStamp(sample))
        }
    }
}
