internal import CFFmpeg
import Foundation
import CoreMedia

/// An error reported by an FFmpeg library call.
public struct FFmpegError: Error, LocalizedError, Sendable {
    public let code: Int32
    public let operation: String

    init(_ code: Int32, _ operation: String) {
        self.code = code
        self.operation = operation
    }

    public var message: String {
        var buffer = [CChar](repeating: 0, count: 256)
        rf_error_string(code, &buffer, buffer.count)
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    public var errorDescription: String? { "\(operation) failed: \(message)" }

    static let eagain = rf_error_eagain()
    static let eof = rf_error_eof()

    var isEOF: Bool { code == FFmpegError.eof }
    var isAgain: Bool { code == FFmpegError.eagain }
}

@discardableResult
func ffCheck(_ code: Int32, _ operation: @autoclosure () -> String) throws -> Int32 {
    if code < 0 { throw FFmpegError(code, operation()) }
    return code
}

let AV_NOPTS = rf_nopts_value()

enum FFmpegRuntime {
    /// Configure global FFmpeg state once (quiet logging — errors surface through return codes).
    static let configure: Void = {
        av_log_set_level(AV_LOG_QUIET)
    }()
}

extension AVRational {
    var double: Double { den == 0 ? 0 : Double(num) / Double(den) }
    var isValid: Bool { num != 0 && den != 0 }
}

/// Converts a timestamp in a stream time base to CMTime without losing precision for
/// the common `1/N` time bases.
func cmTime(_ value: Int64, _ timeBase: AVRational) -> CMTime {
    guard value != AV_NOPTS, timeBase.den != 0 else { return .invalid }
    if timeBase.num == 1 {
        return CMTime(value: value, timescale: timeBase.den)
    }
    // Rescale to a microsecond-ish timescale that fits Int32.
    let scaled = av_rescale_q(value, timeBase, AVRational(num: 1, den: 90_000))
    return CMTime(value: scaled, timescale: 90_000)
}

func ffTimestamp(_ time: CMTime, _ timeBase: AVRational) -> Int64 {
    guard time.isValid, time.isNumeric else { return AV_NOPTS }
    return av_rescale_q(time.value, AVRational(num: 1, den: time.timescale), timeBase)
}

func ffString(_ cString: UnsafePointer<CChar>?) -> String? {
    guard let cString else { return nil }
    let s = String(cString: cString)
    return s.isEmpty ? nil : s
}

func ffMetadata(_ dict: OpaquePointer?, _ key: String) -> String? {
    guard let dict, let entry = av_dict_get(dict, key, nil, 0) else { return nil }
    return ffString(entry.pointee.value)
}

/// Owns an `AVPacket`.
final class FFPacket {
    let pointer: UnsafeMutablePointer<AVPacket>

    init() {
        pointer = av_packet_alloc()
    }

    deinit {
        var p: UnsafeMutablePointer<AVPacket>? = pointer
        av_packet_free(&p)
    }

    /// Takes ownership of the data referenced by `other` (which is left blank).
    init(moving other: UnsafeMutablePointer<AVPacket>) {
        pointer = av_packet_alloc()
        av_packet_move_ref(pointer, other)
    }

    func clone() -> FFPacket? {
        let p = FFPacket()
        guard av_packet_ref(p.pointer, pointer) >= 0 else { return nil }
        return p
    }

    var streamIndex: Int { Int(pointer.pointee.stream_index) }
    var pts: Int64 { pointer.pointee.pts }
    var dts: Int64 { pointer.pointee.dts }
    var duration: Int64 { pointer.pointee.duration }
    var isKeyframe: Bool { pointer.pointee.flags & AV_PKT_FLAG_KEY != 0 }
    var size: Int { Int(pointer.pointee.size) }
    var data: UnsafeMutablePointer<UInt8>? { pointer.pointee.data }

    /// Best timestamp for ordering: pts, else dts.
    var orderingTimestamp: Int64 { pts != AV_NOPTS ? pts : dts }
}

/// Owns an `AVFrame`.
final class FFFrame {
    let pointer: UnsafeMutablePointer<AVFrame>

    init() {
        pointer = av_frame_alloc()
    }

    deinit {
        var p: UnsafeMutablePointer<AVFrame>? = pointer
        av_frame_free(&p)
    }

    func unref() { av_frame_unref(pointer) }
}
