internal import CFFmpeg
import Foundation
import CoreVideo

/// Copies software-decoded `AVFrame`s into IOSurface-backed bi-planar pixel buffers.
///
/// Common layouts (planar/semi-planar Y′CbCr at matching subsampling) are converted
/// with direct row loops; anything else (RGB, palettised, 4:1:0, mismatched
/// subsampling, alpha formats) is first normalised with libswscale.
final class FrameConverter {
    let target: FrameFormat
    let color: ColorDescription
    private var pool: PixelBufferPool?
    private var swsContext: UnsafeMutablePointer<SwsContext>?
    private var swsKey: (Int32, Int32, Int32) = (0, 0, -1)
    private let intermediate = FFFrame()

    init(target: FrameFormat, color: ColorDescription) {
        self.target = target
        self.color = color
    }

    deinit {
        if let swsContext { sws_freeContext(swsContext) }
    }

    func convert(_ frame: UnsafeMutablePointer<AVFrame>) throws -> CVPixelBuffer {
        let width = Int(frame.pointee.width), height = Int(frame.pointee.height)
        let size = PixelSize(width: width, height: height)
        if pool?.size != size {
            pool = try PixelBufferPool(size: size, format: target, minimumBufferCount: 4)
        }
        guard let pool else { throw MediaEngineError.resourceAllocation("pixel buffer pool") }
        let buffer = try pool.makeBuffer()

        var source = frame
        let format = AVPixelFormat(rawValue: frame.pointee.format)
        if !canCopyDirectly(format) {
            source = try normalize(frame)
        }
        try copy(source, into: buffer)
        ColorAttachments.apply(color, to: buffer)
        return buffer
    }

    // MARK: Layout analysis

    private struct Layout {
        var semiPlanar: Bool
        var depth: Int        // significant bits per sample
        var bytesPerSample: Int
        var chromaShift: (Int, Int)
        var msbAligned: Bool  // samples stored in the high bits (P010-style)
    }

    private func layout(_ format: AVPixelFormat) -> Layout? {
        guard let desc = av_pix_fmt_desc_get(format) else { return nil }
        let d = desc.pointee
        let flags = d.flags
        if flags & UInt64(AV_PIX_FMT_FLAG_RGB) != 0 || flags & UInt64(AV_PIX_FMT_FLAG_PAL) != 0 { return nil }
        if flags & UInt64(AV_PIX_FMT_FLAG_BE) != 0 || flags & UInt64(AV_PIX_FMT_FLAG_FLOAT) != 0 { return nil }
        if flags & UInt64(AV_PIX_FMT_FLAG_HWACCEL) != 0 || flags & UInt64(AV_PIX_FMT_FLAG_BITSTREAM) != 0 { return nil }
        guard d.nb_components >= 3, flags & UInt64(AV_PIX_FMT_FLAG_PLANAR) != 0 else { return nil }
        let y = d.comp.0, cb = d.comp.1, cr = d.comp.2
        let semi = cb.plane == 1 && cr.plane == 1
        let planar = cb.plane == 1 && cr.plane == 2
        guard y.plane == 0, semi || planar else { return nil }
        // Cr-first semi-planar layouts (NV21) need reordering; let swscale handle them.
        if semi && cb.offset > cr.offset { return nil }
        let bytes = Int(y.step)
        guard bytes == 1 || bytes == 2 else { return nil }
        return Layout(semiPlanar: semi, depth: Int(y.depth), bytesPerSample: bytes,
                      chromaShift: (Int(d.log2_chroma_w), Int(d.log2_chroma_h)), msbAligned: y.shift > 0)
    }

    private func canCopyDirectly(_ format: AVPixelFormat) -> Bool {
        guard let l = layout(format) else { return false }
        let wanted: (Int, Int) = target.chroma == .yuv420 ? (1, 1) : (target.chroma == .yuv422 ? (1, 0) : (0, 0))
        return l.chromaShift == wanted
    }

    /// Converts unusual formats to a planar format matching the target subsampling/depth.
    private func normalize(_ frame: UnsafeMutablePointer<AVFrame>) throws -> UnsafeMutablePointer<AVFrame> {
        let dstFormat: AVPixelFormat
        switch (target.chroma, target.isHighBitDepth) {
        case (.yuv420, false): dstFormat = AV_PIX_FMT_YUV420P
        case (.yuv420, true): dstFormat = AV_PIX_FMT_YUV420P10LE
        case (.yuv422, false): dstFormat = AV_PIX_FMT_YUV422P
        case (.yuv422, true): dstFormat = AV_PIX_FMT_YUV422P10LE
        case (_, false): dstFormat = AV_PIX_FMT_YUV444P
        case (_, true): dstFormat = AV_PIX_FMT_YUV444P10LE
        }
        let w = frame.pointee.width, h = frame.pointee.height
        let key = (w, h, frame.pointee.format)
        if swsContext == nil || key != swsKey {
            if let swsContext { sws_freeContext(swsContext) }
            let flags = Int32(SWS_BICUBIC.rawValue | SWS_ACCURATE_RND.rawValue | SWS_FULL_CHR_H_INT.rawValue)
            swsContext = sws_getContext(w, h, AVPixelFormat(rawValue: frame.pointee.format), w, h, dstFormat, flags, nil, nil, nil)
            swsKey = key
            guard swsContext != nil else { throw MediaEngineError.processingFailed("No converter for this pixel format") }
            // Keep the Y′CbCr matrix and range consistent with the source.
            let srcFull: Int32 = frame.pointee.color_range == AVCOL_RANGE_JPEG ? 1 : 0
            let dstFull: Int32 = target.fullRange ? 1 : 0
            let coefficients = sws_getCoefficients(color.matrix == 9 || color.matrix == 10 ? SWS_CS_BT2020 : (color.matrix == 1 ? SWS_CS_ITU709 : SWS_CS_DEFAULT))
            _ = sws_setColorspaceDetails(swsContext, coefficients, srcFull, coefficients, dstFull, 0, 1 << 16, 1 << 16)
        }
        let out = intermediate.pointer
        if out.pointee.width != w || out.pointee.height != h || out.pointee.format != dstFormat.rawValue {
            av_frame_unref(out)
            out.pointee.width = w
            out.pointee.height = h
            out.pointee.format = dstFormat.rawValue
            try ffCheck(av_frame_get_buffer(out, 0), "Allocating conversion frame")
        }
        try ffCheck(av_frame_make_writable(out), "Preparing conversion frame")
        let status = withUnsafePointer(to: frame.pointee.data) { srcData in
            withUnsafePointer(to: frame.pointee.linesize) { srcLines in
                withUnsafePointer(to: out.pointee.data) { dstData in
                    withUnsafePointer(to: out.pointee.linesize) { dstLines in
                        sws_scale(swsContext,
                                  UnsafeRawPointer(srcData).assumingMemoryBound(to: UnsafePointer<UInt8>?.self),
                                  UnsafeRawPointer(srcLines).assumingMemoryBound(to: Int32.self),
                                  0, h,
                                  UnsafeRawPointer(dstData).assumingMemoryBound(to: UnsafeMutablePointer<UInt8>?.self),
                                  UnsafeRawPointer(dstLines).assumingMemoryBound(to: Int32.self))
                    }
                }
            }
        }
        try ffCheck(status, "Converting pixel format")
        return out
    }

    // MARK: Copy

    private func copy(_ frame: UnsafeMutablePointer<AVFrame>, into buffer: CVPixelBuffer) throws {
        guard let l = layout(AVPixelFormat(rawValue: frame.pointee.format)) else {
            throw MediaEngineError.processingFailed("Unsupported pixel layout")
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let width = Int(frame.pointee.width), height = Int(frame.pointee.height)
        let dst16 = target.isHighBitDepth

        // Luma.
        guard let dstY = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
              let srcY = rf_frame_data(frame, 0) else { throw MediaEngineError.processingFailed("Missing luma plane") }
        let dstYStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let srcYStride = Int(rf_frame_linesize(frame, 0))
        copyPlane(src: srcY, srcStride: srcYStride, dst: dstY, dstStride: dstYStride, width: width, height: height, layout: l, dst16: dst16)

        // Chroma (interleaved CbCr in the destination).
        let cw = (width + (1 << l.chromaShift.0) - 1) >> l.chromaShift.0
        let ch = (height + (1 << l.chromaShift.1) - 1) >> l.chromaShift.1
        let dstPlaneW = CVPixelBufferGetWidthOfPlane(buffer, 1), dstPlaneH = CVPixelBufferGetHeightOfPlane(buffer, 1)
        guard let dstC = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { throw MediaEngineError.processingFailed("Missing chroma plane") }
        let dstCStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        let rows = min(ch, dstPlaneH), cols = min(cw, dstPlaneW)
        if l.semiPlanar {
            guard let srcC = rf_frame_data(frame, 1) else { throw MediaEngineError.processingFailed("Missing chroma plane") }
            copyPlane(src: srcC, srcStride: Int(rf_frame_linesize(frame, 1)), dst: dstC, dstStride: dstCStride,
                      width: cols * 2, height: rows, layout: l, dst16: dst16)
        } else {
            guard let srcU = rf_frame_data(frame, 1), let srcV = rf_frame_data(frame, 2) else {
                throw MediaEngineError.processingFailed("Missing chroma planes")
            }
            interleave(u: srcU, v: srcV, uStride: Int(rf_frame_linesize(frame, 1)), vStride: Int(rf_frame_linesize(frame, 2)),
                       dst: dstC, dstStride: dstCStride, width: cols, height: rows, layout: l, dst16: dst16)
        }
    }

    /// Converts one sample from the source representation to the destination one.
    @inline(__always)
    private static func convertSample(_ v: UInt16, depth: Int, msbAligned: Bool, dst16: Bool) -> UInt16 {
        let value = msbAligned ? v >> (16 - depth) : v
        if dst16 {
            return depth >= 16 ? value : value << (16 - depth)
        }
        if depth <= 8 { return value }
        let shift = depth - 8
        // In 32 bits: a white 16-bit sample plus the rounding step doesn't fit in 16.
        return UInt16(min(255, (UInt32(value) + (1 << (shift - 1))) >> shift))
    }

    private func copyPlane(src: UnsafeMutablePointer<UInt8>, srcStride: Int, dst: UnsafeMutableRawPointer, dstStride: Int,
                           width: Int, height: Int, layout l: Layout, dst16: Bool) {
        if l.bytesPerSample == 1 && !dst16 {
            for row in 0..<height {
                (dst + row * dstStride).copyMemory(from: src + row * srcStride, byteCount: width)
            }
            return
        }
        if l.bytesPerSample == 2 && dst16 && l.msbAligned && l.depth == 10 {
            for row in 0..<height {
                (dst + row * dstStride).copyMemory(from: src + row * srcStride, byteCount: width * 2)
            }
            return
        }
        for row in 0..<height {
            let s = src + row * srcStride
            let d = dst + row * dstStride
            if l.bytesPerSample == 1 {
                let out = d.assumingMemoryBound(to: UInt16.self)
                for x in 0..<width { out[x] = UInt16(s[x]) << 8 }
            } else {
                let input = UnsafeRawPointer(s).assumingMemoryBound(to: UInt16.self)
                if dst16 {
                    let out = d.assumingMemoryBound(to: UInt16.self)
                    for x in 0..<width { out[x] = Self.convertSample(input[x], depth: l.depth, msbAligned: l.msbAligned, dst16: true) }
                } else {
                    let out = d.assumingMemoryBound(to: UInt8.self)
                    for x in 0..<width { out[x] = UInt8(Self.convertSample(input[x], depth: l.depth, msbAligned: l.msbAligned, dst16: false)) }
                }
            }
        }
    }

    private func interleave(u: UnsafeMutablePointer<UInt8>, v: UnsafeMutablePointer<UInt8>, uStride: Int, vStride: Int,
                            dst: UnsafeMutableRawPointer, dstStride: Int, width: Int, height: Int, layout l: Layout, dst16: Bool) {
        for row in 0..<height {
            let su = u + row * uStride, sv = v + row * vStride
            let d = dst + row * dstStride
            switch (l.bytesPerSample, dst16) {
            case (1, false):
                let out = d.assumingMemoryBound(to: UInt8.self)
                for x in 0..<width {
                    out[2 * x] = su[x]
                    out[2 * x + 1] = sv[x]
                }
            case (1, true):
                let out = d.assumingMemoryBound(to: UInt16.self)
                for x in 0..<width {
                    out[2 * x] = UInt16(su[x]) << 8
                    out[2 * x + 1] = UInt16(sv[x]) << 8
                }
            default:
                let iu = UnsafeRawPointer(su).assumingMemoryBound(to: UInt16.self)
                let iv = UnsafeRawPointer(sv).assumingMemoryBound(to: UInt16.self)
                if dst16 {
                    let out = d.assumingMemoryBound(to: UInt16.self)
                    for x in 0..<width {
                        out[2 * x] = Self.convertSample(iu[x], depth: l.depth, msbAligned: l.msbAligned, dst16: true)
                        out[2 * x + 1] = Self.convertSample(iv[x], depth: l.depth, msbAligned: l.msbAligned, dst16: true)
                    }
                } else {
                    let out = d.assumingMemoryBound(to: UInt8.self)
                    for x in 0..<width {
                        out[2 * x] = UInt8(Self.convertSample(iu[x], depth: l.depth, msbAligned: l.msbAligned, dst16: false))
                        out[2 * x + 1] = UInt8(Self.convertSample(iv[x], depth: l.depth, msbAligned: l.msbAligned, dst16: false))
                    }
                }
            }
        }
    }
}
