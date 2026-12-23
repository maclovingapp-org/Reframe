import Foundation

public enum MediaEngineError: Error, LocalizedError, Sendable {
    case resourceAllocation(String)
    case unsupportedCodec(String)
    case decoderFailed(String)
    case encoderUnavailable(String)
    case encoderFailed(String)
    case muxerFailed(String)
    case processingFailed(String)
    case invalidCrop(String)
    case audioFailed(String)
    case cancelled
    case destinationUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case let .resourceAllocation(what): "Reframe ran out of resources while allocating \(what)."
        case let .unsupportedCodec(codec): "The \(codec) codec isn’t supported for this operation."
        case let .decoderFailed(detail): "The video couldn’t be decoded. \(detail)"
        case let .encoderUnavailable(codec): "No \(codec) encoder is available on this Mac."
        case let .encoderFailed(detail): "Encoding failed. \(detail)"
        case let .muxerFailed(detail): "Writing the output file failed. \(detail)"
        case let .processingFailed(detail): "Frame processing failed. \(detail)"
        case let .invalidCrop(detail): "The crop isn’t valid. \(detail)"
        case let .audioFailed(detail): "Audio processing failed. \(detail)"
        case .cancelled: "The export was cancelled."
        case let .destinationUnavailable(detail): "The destination can’t be written. \(detail)"
        }
    }
}

/// A minimal lock-protected value box for state shared with framework callbacks.
final class Locked<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()

    init(_ value: Value) { self.value = value }

    func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }

    var current: Value { withLock { $0 } }
}
