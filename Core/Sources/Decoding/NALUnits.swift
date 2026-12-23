import Foundation

/// Helpers for H.264/HEVC bitstream framing.
///
/// MP4, MOV and Matroska store NAL units length-prefixed with an avcC/hvcC configuration
/// record; MPEG-TS, MPEG-PS, raw elementary streams (and some AVI/FLV muxers) use Annex B
/// start codes. VideoToolbox only accepts the length-prefixed form.
enum NALUnits {
    /// Splits an Annex B byte stream into NAL unit payloads (without start codes).
    static func splitAnnexB(_ bytes: UnsafeBufferPointer<UInt8>) -> [Range<Int>] {
        var units: [Range<Int>] = []
        let n = bytes.count
        var i = 0
        var start = -1
        while i + 2 < n {
            if bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 1 {
                if start >= 0 {
                    // Trim trailing zero bytes that belong to a 4-byte start code.
                    var end = i
                    while end > start, bytes[end - 1] == 0 { end -= 1 }
                    if end > start { units.append(start..<end) }
                }
                i += 3
                start = i
            } else {
                i += 1
            }
        }
        if start >= 0, start < n {
            units.append(start..<n)
        }
        return units
    }

    /// True when the data begins with an Annex B start code.
    static func isAnnexB(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        guard bytes.count >= 4 else { return false }
        if bytes[0] == 0, bytes[1] == 0, bytes[2] == 1 { return true }
        if bytes[0] == 0, bytes[1] == 0, bytes[2] == 0, bytes[3] == 1 { return true }
        return false
    }

    /// True when the data parses exactly as a sequence of `lengthSize`-byte length-prefixed
    /// NAL units. (A 4-byte length of 256–511 begins with `00 00 01`, so sniffing for start
    /// codes alone misclassifies length-prefixed data.)
    static func isLengthPrefixed(_ bytes: UnsafeBufferPointer<UInt8>, lengthSize: Int) -> Bool {
        guard (1...4).contains(lengthSize), bytes.count > lengthSize else { return false }
        var offset = 0
        while offset < bytes.count {
            guard offset + lengthSize <= bytes.count else { return false }
            var length = 0
            for i in 0..<lengthSize { length = (length << 8) | Int(bytes[offset + i]) }
            offset += lengthSize
            guard length > 0, offset + length <= bytes.count else { return false }
            offset += length
        }
        return offset == bytes.count
    }

    /// Converts an Annex B access unit to 4-byte length-prefixed NAL units.
    static func annexBToLengthPrefixed(_ bytes: UnsafeBufferPointer<UInt8>) -> Data {
        let units = splitAnnexB(bytes)
        var out = Data(capacity: bytes.count + units.count * 4)
        for unit in units {
            let length = UInt32(unit.count)
            out.append(UInt8(length >> 24))
            out.append(UInt8((length >> 16) & 0xFF))
            out.append(UInt8((length >> 8) & 0xFF))
            out.append(UInt8(length & 0xFF))
            out.append(contentsOf: UnsafeBufferPointer(rebasing: bytes[unit]))
        }
        return out
    }

    static func h264Type(_ firstByte: UInt8) -> UInt8 { firstByte & 0x1F }
    static func hevcType(_ firstByte: UInt8) -> UInt8 { (firstByte >> 1) & 0x3F }

    /// Collects parameter sets from Annex B data (extradata or a keyframe).
    static func parameterSets(annexB bytes: UnsafeBufferPointer<UInt8>, hevc: Bool) -> [Data] {
        var vps: [Data] = [], sps: [Data] = [], pps: [Data] = []
        for unit in splitAnnexB(bytes) where !unit.isEmpty {
            let data = Data(UnsafeBufferPointer(rebasing: bytes[unit]))
            if hevc {
                switch hevcType(bytes[unit.lowerBound]) {
                case 32: if !vps.contains(data) { vps.append(data) }
                case 33: if !sps.contains(data) { sps.append(data) }
                case 34: if !pps.contains(data) { pps.append(data) }
                default: break
                }
            } else {
                switch h264Type(bytes[unit.lowerBound]) {
                case 7: if !sps.contains(data) { sps.append(data) }
                case 8: if !pps.contains(data) { pps.append(data) }
                default: break
                }
            }
        }
        if hevc {
            return vps.isEmpty || sps.isEmpty || pps.isEmpty ? [] : vps + sps + pps
        }
        return sps.isEmpty || pps.isEmpty ? [] : sps + pps
    }

    /// Builds a VP9 codec configuration record ("vpcC" box payload, version 1).
    static func vpcC(profile: Int, level: Int, bitDepth: Int, chromaSubsampling: Int, fullRange: Bool,
                     primaries: Int, transfer: Int, matrix: Int) -> Data {
        var d = Data([1, 0, 0, 0]) // version 1, flags 0
        d.append(UInt8(clamping: max(profile, 0)))
        d.append(UInt8(clamping: level > 0 ? level : 10))
        d.append(UInt8((bitDepth & 0xF) << 4) | UInt8((chromaSubsampling & 0x7) << 1) | (fullRange ? 1 : 0))
        d.append(UInt8(clamping: primaries))
        d.append(UInt8(clamping: transfer))
        d.append(UInt8(clamping: matrix))
        d.append(contentsOf: [0, 0]) // codecInitializationDataSize
        return d
    }
}
