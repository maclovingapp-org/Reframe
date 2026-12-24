import AVFoundation
import CoreMedia

/// MP4/MOV writing with `AVAssetWriter` in passthrough mode for video (already encoded
/// by VideoToolbox) and either passthrough or AAC encoding for audio.
final class NativeMediaMuxer {
    private let writer: AVAssetWriter
    private var videoInput: AVAssetWriterInput?
    private var audioInputs: [AVAssetWriterInput] = []
    private var pending: [ObjectIdentifier: [CMSampleBuffer]] = [:]
    private var started = false
    private var videoFinished = false
    /// Audio inputs that get no more samples, and those already closed.
    private var ended: Set<ObjectIdentifier> = []
    private var closed: Set<ObjectIdentifier> = []
    private let sessionStart: CMTime
    private let pixelAspect: Double

    enum AudioMode {
        case passthrough(CMFormatDescription)
        case aac(channels: Int, sampleRate: Double, sourceHint: CMFormatDescription?)
        case alac(channels: Int, sampleRate: Double)
    }

    init(url: URL, container: OutputContainer, sessionStart: CMTime = .zero, pixelAspect: Double = 1) throws {
        let type: AVFileType = container == .mov ? .mov : .mp4
        do {
            writer = try AVAssetWriter(outputURL: url, fileType: type)
        } catch {
            throw MediaEngineError.muxerFailed(error.localizedDescription)
        }
        writer.shouldOptimizeForNetworkUse = container == .mp4
        self.sessionStart = sessionStart
        self.pixelAspect = pixelAspect
    }

    /// Adds an audio track; must be called before the first video sample is written.
    func addAudioTrack(_ mode: AudioMode, language: String?) throws -> Int {
        let input: AVAssetWriterInput
        switch mode {
        case let .passthrough(format):
            input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
        case let .aac(channels, sampleRate, hint):
            var settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: channels,
                AVSampleRateKey: Self.aacSampleRate(sampleRate),
                AVEncoderBitRateKey: channels >= 6 ? 384_000 : (channels == 1 ? 128_000 : 256_000),
            ]
            if channels == 6 {
                var layout = AudioChannelLayout()
                layout.mChannelLayoutTag = kAudioChannelLayoutTag_MPEG_5_1_A
                settings[AVChannelLayoutKey] = Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
            }
            input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings, sourceFormatHint: hint)
        case let .alac(channels, sampleRate):
            var settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatAppleLossless,
                AVNumberOfChannelsKey: channels,
                AVSampleRateKey: min(max(sampleRate, 8000), 192_000), // outside this AVFoundation raises an exception
                AVEncoderBitDepthHintKey: 24,
            ]
            if channels == 6 {
                var layout = AudioChannelLayout()
                layout.mChannelLayoutTag = kAudioChannelLayoutTag_MPEG_5_1_A
                settings[AVChannelLayoutKey] = Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
            }
            input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        }
        input.expectsMediaDataInRealTime = false
        // Three-letter codes only; files can hold anything, and AVFoundation doesn't take "English".
        if let language, language.utf8.count == 3, language.utf8.allSatisfy({ (97...122).contains($0) }) { input.languageCode = language }
        guard writer.canAdd(input) else {
            throw MediaEngineError.muxerFailed("This audio format can’t be written to the selected container.")
        }
        writer.add(input)
        audioInputs.append(input)
        return audioInputs.count - 1
    }

    static func aacSampleRate(_ rate: Double) -> Double {
        let supported: [Double] = [8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000]
        if supported.contains(rate) { return rate }
        return rate > 48000 ? 48000 : (supported.first { $0 >= rate } ?? 48000)
    }

    func writeVideo(_ sample: EncodedVideoSample) throws {
        guard let buffer = sample.sampleBuffer else { throw MediaEngineError.muxerFailed("Unexpected sample type") }
        if videoInput == nil {
            guard let format = CMSampleBufferGetFormatDescription(buffer) else { throw MediaEngineError.muxerFailed("Missing video format") }
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { throw MediaEngineError.muxerFailed("The video track can’t be added.") }
            writer.add(input)
            videoInput = input
            try startIfNeeded()
        }
        try enqueue(buffer, to: videoInput!)
    }

    func writeAudio(track: Int, _ buffer: CMSampleBuffer) throws {
        guard track < audioInputs.count else { return }
        try enqueue(buffer, to: audioInputs[track])
    }

    /// The track has no more sound. Closing its input as soon as its samples are written matters: AVAssetWriter otherwise
    /// waits for it and refuses video, so a clip whose sound ends early could never be exported.
    func finishAudio(track: Int) throws {
        guard track < audioInputs.count else { return }
        ended.insert(ObjectIdentifier(audioInputs[track]))
        if started { try pump(waitingFor: nil) }
    }

    private func close(_ input: AVAssetWriterInput) {
        if closed.insert(ObjectIdentifier(input)).inserted { input.markAsFinished() }
    }

    private func startIfNeeded() throws {
        guard !started else { return }
        guard writer.startWriting() else {
            throw MediaEngineError.muxerFailed(writer.error?.localizedDescription ?? "Couldn’t start writing")
        }
        writer.startSession(atSourceTime: sessionStart)
        started = true
    }

    private func enqueue(_ buffer: CMSampleBuffer, to input: AVAssetWriterInput) throws {
        pending[ObjectIdentifier(input), default: []].append(buffer)
        guard started else { return }
        try pump(waitingFor: input)
    }

    /// Appends queued samples while inputs accept them. Waits only if this input's queue
    /// grows large — AVAssetWriter interleaves tracks and becomes ready once it has
    /// matching data on the other tracks, which the caller supplies in time order.
    private func pump(waitingFor input: AVAssetWriterInput?) throws {
        let deadline = Date().addingTimeInterval(60)
        while true {
            var progressed = false
            for candidate in [videoInput].compactMap({ $0 }) + audioInputs {
                let key = ObjectIdentifier(candidate)
                while var queue = pending[key], !queue.isEmpty, candidate.isReadyForMoreMediaData {
                    let next = queue.removeFirst()
                    pending[key] = queue
                    if !candidate.append(next) {
                        throw MediaEngineError.muxerFailed(writer.error?.localizedDescription ?? "Couldn’t append sample")
                    }
                    progressed = true
                }
                if ended.contains(key), !closed.contains(key), pending[key]?.isEmpty ?? true {
                    close(candidate)
                    progressed = true
                }
            }
            if writer.status == .failed {
                throw MediaEngineError.muxerFailed(writer.error?.localizedDescription ?? "Writer failed")
            }
            guard let input, (pending[ObjectIdentifier(input)]?.count ?? 0) > 90 else { return }
            if !progressed {
                if Date() > deadline { throw MediaEngineError.muxerFailed("The writer stopped accepting data.") }
                Thread.sleep(forTimeInterval: 0.002)
            }
        }
    }

    func finishVideo() throws {
        guard started, let videoInput, !videoFinished else { return }
        try drain(videoInput)
        videoInput.markAsFinished()
        videoFinished = true
    }

    func finish() throws {
        if !started {
            throw MediaEngineError.muxerFailed("No video frames were produced.")
        }
        try finishVideo()
        for input in audioInputs {
            try drain(input)
            close(input)
        }
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        if writer.status != .completed {
            throw MediaEngineError.muxerFailed(writer.error?.localizedDescription ?? "Couldn’t finish the file")
        }
    }

    private func drain(_ input: AVAssetWriterInput) throws {
        let key = ObjectIdentifier(input)
        let deadline = Date().addingTimeInterval(60)
        while let queue = pending[key], !queue.isEmpty {
            try pump(waitingFor: nil)
            if pending[key]?.isEmpty ?? true { break }
            if Date() > deadline { throw MediaEngineError.muxerFailed("The writer stopped accepting data.") }
            Thread.sleep(forTimeInterval: 0.002)
        }
    }

    func cancel() {
        if started { writer.cancelWriting() }
    }
}
