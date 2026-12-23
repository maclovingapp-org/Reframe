import CoreImage
import CoreMedia
import Foundation

/// Decodes a single upright frame as a `CGImage` (thumbnails), for any supported format.
public enum FrameGrabber {
    public static func image(media: MediaInfo, at seconds: Double, maxDimension: Int) throws -> CGImage? {
        guard let stream = media.primaryVideoStream else { return nil }
        let accessing = media.url.startAccessingSecurityScopedResource()
        defer { if accessing { media.url.stopAccessingSecurityScopedResource() } }
        let demuxer = try FFmpegDemuxer(url: media.url)
        let hub = FFmpegPacketHub(demuxer: demuxer, streams: [stream.index])
        let source = try FFmpegVideoFrameSource(hub: hub, streamIndex: stream.index, outputFormat: .nv12,
                                                color: stream.color.resolved(height: stream.storedSize.height),
                                                frameRate: stream.frameRate, preferHardware: true)
        let target = CMTimeAdd(demuxer.startTime(stream.index), CMTime(seconds: max(0, seconds), preferredTimescale: 600))
        if seconds > 0 { try? source.seek(to: target) }
        var chosen: DecodedFrame?
        var decoded = 0
        while decoded < 300, let frame = try source.nextFrame() {
            decoded += 1
            chosen = frame
            if CMTimeCompare(frame.pts, target) >= 0 { break }
        }
        guard let frame = chosen else { return nil }
        var image = CIImage(cvPixelBuffer: frame.pixelBuffer)
            .oriented(CoreImageCropProcessor.exifOrientation(stream.orientation))
        let extent = image.extent
        let displayWidth = extent.width * stream.pixelAspect
        let scale = Double(maxDimension) / max(displayWidth, extent.height)
        image = image.transformed(by: CGAffineTransform(scaleX: scale * stream.pixelAspect, y: scale))
        let context = CIContext(options: [.cacheIntermediates: false])
        return context.createCGImage(image, from: image.extent.integral)
    }
}
