import Foundation
@testable import ReframeCore

/// Test clips covering the required containers and codecs. Each is generated once.
enum Fixtures {
    static func mp4H264() throws -> URL {
        try TestMedia.make("h264_aac.mp4", video: ["-c:v", "h264_videotoolbox", "-b:v", "6M", "-pix_fmt", "yuv420p"])
    }
    static func movHEVC() throws -> URL {
        try TestMedia.make("hevc_aac.mov", video: ["-c:v", "hevc_videotoolbox", "-b:v", "6M", "-tag:v", "hvc1", "-pix_fmt", "yuv420p"])
    }
    static func m4v() throws -> URL {
        try TestMedia.make("h264.m4v", video: ["-c:v", "h264_videotoolbox", "-b:v", "6M", "-pix_fmt", "yuv420p"], extraOutput: ["-f", "ipod"])
    }
    static func mkvH264AAC() throws -> URL {
        try TestMedia.make("h264_aac.mkv", video: ["-c:v", "h264_videotoolbox", "-b:v", "6M", "-pix_fmt", "yuv420p"])
    }
    static func mkvHEVCAC3() throws -> URL {
        try TestMedia.make("hevc_ac3.mkv", video: ["-c:v", "hevc_videotoolbox", "-b:v", "6M", "-pix_fmt", "yuv420p"],
                           audio: ["-c:a", "ac3", "-b:a", "192k"])
    }
    static func mkvAV1Opus() throws -> URL {
        try TestMedia.make("av1_opus.mkv", video: ["-c:v", "libsvtav1", "-preset", "10", "-crf", "30", "-pix_fmt", "yuv420p"],
                           audio: ["-c:a", "opus", "-strict", "-2", "-b:a", "128k"])
    }
    static func mkvVP9Opus() throws -> URL {
        try TestMedia.make("vp9_opus.mkv", video: ["-c:v", "libvpx-vp9", "-deadline", "realtime", "-cpu-used", "8", "-crf", "30", "-b:v", "0", "-pix_fmt", "yuv420p"],
                           audio: ["-c:a", "opus", "-strict", "-2", "-b:a", "128k"])
    }
    static func mkvH264FLAC() throws -> URL {
        try TestMedia.make("h264_flac.mkv", video: ["-c:v", "h264_videotoolbox", "-b:v", "6M", "-pix_fmt", "yuv420p"],
                           audio: ["-c:a", "flac"])
    }
    static func mkvMPEG2AC3() throws -> URL {
        try TestMedia.make("mpeg2_ac3.mkv", video: ["-c:v", "mpeg2video", "-q:v", "2"], audio: ["-c:a", "ac3", "-b:a", "192k"])
    }
    static func webmVP9() throws -> URL {
        try TestMedia.make("vp9_opus.webm", video: ["-c:v", "libvpx-vp9", "-deadline", "realtime", "-cpu-used", "8", "-crf", "30", "-b:v", "0", "-pix_fmt", "yuv420p"],
                           audio: ["-c:a", "opus", "-strict", "-2", "-b:a", "96k"])
    }
    /// VP9 profile 1 (4:4:4): VideoToolbox can't decode it, so software decoding is used.
    static func webmVP9Profile1() throws -> URL {
        try TestMedia.make("vp9_444.webm", video: ["-c:v", "libvpx-vp9", "-deadline", "realtime", "-cpu-used", "8", "-crf", "30", "-b:v", "0", "-pix_fmt", "yuv444p"],
                           audio: ["-c:a", "opus", "-strict", "-2", "-b:a", "96k"])
    }
    static func webmVP8() throws -> URL {
        try TestMedia.make("vp8_vorbis.webm", video: ["-c:v", "libvpx", "-deadline", "realtime", "-cpu-used", "8", "-b:v", "4M", "-pix_fmt", "yuv420p"],
                           audio: ["-c:a", "vorbis", "-strict", "-2", "-ac", "2"])
    }
    static func aviMPEG4() throws -> URL {
        try TestMedia.make("mpeg4_mp2.avi", video: ["-c:v", "mpeg4", "-q:v", "2"], audio: ["-c:a", "mp2", "-b:a", "192k"])
    }
    static func aviMJPEG() throws -> URL {
        try TestMedia.make("mjpeg_pcm.avi", video: ["-c:v", "mjpeg", "-q:v", "2", "-pix_fmt", "yuvj420p"], audio: ["-c:a", "pcm_s16le"])
    }
    static func mpegPS() throws -> URL {
        try TestMedia.make("mpeg2.mpg", video: ["-c:v", "mpeg2video", "-q:v", "2"], audio: ["-c:a", "mp2", "-b:a", "192k"])
    }
    static func mpegTS() throws -> URL {
        try TestMedia.make("h264_aac.ts", video: ["-c:v", "h264_videotoolbox", "-b:v", "6M", "-pix_fmt", "yuv420p"])
    }
    static func m2ts() throws -> URL {
        try TestMedia.make("h264_ac3.m2ts", video: ["-c:v", "h264_videotoolbox", "-b:v", "6M", "-pix_fmt", "yuv420p"],
                           audio: ["-c:a", "ac3", "-b:a", "192k"], extraOutput: ["-mpegts_m2ts_mode", "1"])
    }
    static func mts() throws -> URL {
        try TestMedia.make("hevc.mts", video: ["-c:v", "hevc_videotoolbox", "-b:v", "6M", "-pix_fmt", "yuv420p"],
                           extraOutput: ["-f", "mpegts", "-mpegts_m2ts_mode", "1"])
    }
    static func flv() throws -> URL {
        try TestMedia.make("flv1_mp3.flv", video: ["-c:v", "flv", "-q:v", "3"], audio: ["-c:a", "aac", "-b:a", "128k"])
    }
    static func wmv() throws -> URL {
        try TestMedia.make("wmv2_wma.wmv", video: ["-c:v", "wmv2", "-q:v", "3"], audio: ["-c:a", "wmav2", "-b:a", "128k"])
    }
    static func threeGP() throws -> URL {
        try TestMedia.make("mpeg4_aac.3gp", width: 352, height: 288, video: ["-c:v", "mpeg4", "-q:v", "3"],
                           audio: ["-c:a", "aac", "-b:a", "64k", "-ar", "48000"], audioChannels: 1)
    }
    static func ogv() throws -> URL {
        try TestMedia.make("vp8_vorbis.ogv", video: ["-c:v", "libvpx", "-deadline", "realtime", "-b:v", "4M", "-pix_fmt", "yuv420p"],
                           audio: ["-c:a", "vorbis", "-strict", "-2"], extraOutput: ["-f", "ogg"])
    }
    static func vob() throws -> URL {
        try TestMedia.make("mpeg2_ac3.vob", width: 720, height: 480, video: ["-c:v", "mpeg2video", "-q:v", "2"],
                           audio: ["-c:a", "ac3", "-b:a", "192k"], extraOutput: ["-f", "vob"])
    }
    static func mxf() throws -> URL {
        try TestMedia.make("mpeg2.mxf", width: 1920, height: 1080, rate: "25", video: ["-c:v", "mpeg2video", "-b:v", "30M", "-pix_fmt", "yuv422p"],
                           audio: ["-c:a", "pcm_s16le", "-ar", "48000"], extraOutput: ["-f", "mxf"], audioChannels: 1)
    }
    static func movProRes() throws -> URL {
        try TestMedia.make("prores.mov", video: ["-c:v", "prores_ks", "-profile:v", "2", "-pix_fmt", "yuv422p10le"],
                           audio: ["-c:a", "pcm_s16le"])
    }
    static func mkvProRes() throws -> URL {
        try TestMedia.make("prores.mkv", video: ["-c:v", "prores_ks", "-profile:v", "3", "-pix_fmt", "yuv422p10le"],
                           audio: ["-c:a", "pcm_s16le"])
    }
    static func movDNxHR() throws -> URL {
        try TestMedia.make("dnxhr.mov", video: ["-c:v", "dnxhd", "-profile:v", "dnxhr_sq", "-pix_fmt", "yuv422p"],
                           audio: ["-c:a", "pcm_s16le"])
    }
    static func ogvTheora() throws -> URL {
        try TestMedia.make("theora_vorbis.ogv", video: ["-c:v", "libtheora", "-q:v", "8", "-pix_fmt", "yuv420p"],
                           audio: ["-c:a", "vorbis", "-strict", "-2"], extraOutput: ["-f", "ogg"])
    }
    static func mkvTheora() throws -> URL {
        try TestMedia.make("theora_vorbis.mkv", video: ["-c:v", "libtheora", "-q:v", "8", "-pix_fmt", "yuv420p"],
                           audio: ["-c:a", "vorbis", "-strict", "-2"])
    }
    /// Remuxes a clip with a display matrix (stream copy keeps it; re-encoding a still
    /// image would apply it to the pixels instead).
    static func remux(_ base: URL, to name: String, rotationCCW: Int) throws -> URL {
        let url = TestMedia.directory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let r = try TestMedia.run(TestMedia.ffmpeg, ["-hide_banner", "-y", "-display_rotation", String(rotationCCW), "-i", base.path,
                                                     "-c", "copy", url.path])
        guard r.status == 0 else { throw NSError(domain: "Fixtures", code: 1, userInfo: [NSLocalizedDescriptionKey: r.error]) }
        return url
    }
    static func rotatedMP4() throws -> URL {
        // display_rotation is counter-clockwise: 90 CCW == 270 CW.
        try remux(try mp4H264(), to: "rotated90.mp4", rotationCCW: 90)
    }
    static func rotatedMKV() throws -> URL {
        try remux(try mkvHEVCAC3(), to: "rotated270.mkv", rotationCCW: -90)
    }
    /// HDR10 mastering display + content light level values used by the HDR tests.
    static let hdr10Metadata = HDRMetadata(displayPrimaries: [13250, 34500, 7500, 3000, 34000, 16000], whitePoint: [15635, 16450],
                                           maxLuminance: 10_000_000, minLuminance: 50, maxContentLightLevel: 1000,
                                           maxFrameAverageLightLevel: 400, hasMasteringDisplay: true, hasContentLightLevel: true)

    static func hdr10MKV() throws -> URL {
        try TestMedia.make("hevc_hdr10.mkv", video: [
            "-c:v", "hevc_videotoolbox", "-profile:v", "main10", "-pix_fmt", "p010le", "-b:v", "8M",
            "-vf", "setparams=color_primaries=bt2020:color_trc=smpte2084:colorspace=bt2020nc:range=tv",
            "-color_primaries", "bt2020", "-color_trc", "smpte2084", "-colorspace", "bt2020nc",
        ], audio: ["-c:a", "aac"])
    }
    static func multiAudioWithSubtitlesMKV() throws -> URL {
        let url = TestMedia.directory.appendingPathComponent("multi_audio_subs.mkv")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let base = try mkvH264AAC()
        let srt = TestMedia.directory.appendingPathComponent("subs.srt")
        try "1\n00:00:00,000 --> 00:00:01,000\nHello\n\n2\n00:00:01,000 --> 00:00:02,000\nWorld\n".write(to: srt, atomically: true, encoding: .utf8)
        let chapters = TestMedia.directory.appendingPathComponent("chapters.txt")
        try ";FFMETADATA1\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=0\nEND=1000\ntitle=One\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=1000\nEND=2000\ntitle=Two\n"
            .write(to: chapters, atomically: true, encoding: .utf8)
        let r = try TestMedia.run(TestMedia.ffmpeg, [
            "-hide_banner", "-y", "-i", base.path, "-i", srt.path, "-i", chapters.path,
            "-filter_complex", "sine=frequency=880:sample_rate=48000:duration=2[tone]",
            "-map", "0:v", "-map", "0:a", "-map", "[tone]", "-map", "1:s", "-map_chapters", "2",
            "-c:v", "copy", "-c:a:0", "copy", "-c:a:1", "ac3", "-c:s", "srt",
            "-metadata:s:a:0", "language=eng", "-metadata:s:a:1", "language=fra", url.path,
        ])
        guard r.status == 0 else { throw NSError(domain: "Fixtures", code: 1, userInfo: [NSLocalizedDescriptionKey: r.error]) }
        return url
    }
    static func vfrMKV() throws -> URL {
        let url = TestMedia.directory.appendingPathComponent("vfr.mkv")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let base = try mkvH264AAC()
        // Drop every third frame to create genuinely variable frame timing.
        let r = try TestMedia.run(TestMedia.ffmpeg, [
            "-hide_banner", "-y", "-i", base.path, "-vf", "select='not(eq(mod(n\\,3)\\,2))'", "-fps_mode", "vfr",
            "-c:v", "h264_videotoolbox", "-b:v", "6M", "-c:a", "copy", url.path,
        ])
        guard r.status == 0 else { throw NSError(domain: "Fixtures", code: 1, userInfo: [NSLocalizedDescriptionKey: r.error]) }
        return url
    }
    /// Deterministic moving content (testsrc2) so every frame differs, as in real video.
    static func motionMP4() throws -> URL {
        let url = TestMedia.directory.appendingPathComponent("motion_h264_aac.mp4")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let r = try TestMedia.run(TestMedia.ffmpeg, [
            "-hide_banner", "-y", "-filter_complex",
            "testsrc2=size=640x360:rate=30:duration=2[v];sine=frequency=440:sample_rate=48000:duration=2[a]",
            "-map", "[v]", "-map", "[a]", "-c:v", "h264_videotoolbox", "-b:v", "8M", "-pix_fmt", "yuv420p", "-c:a", "aac", url.path,
        ])
        guard r.status == 0 else { throw NSError(domain: "Fixtures", code: 1, userInfo: [NSLocalizedDescriptionKey: r.error]) }
        return url
    }
    static func motionVFRMKV() throws -> URL {
        let url = TestMedia.directory.appendingPathComponent("motion_vfr.mkv")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let r = try TestMedia.run(TestMedia.ffmpeg, [
            "-hide_banner", "-y", "-i", try motionMP4().path, "-vf", "select='not(eq(mod(n\\,3)\\,2))'", "-fps_mode", "vfr",
            "-c:v", "h264_videotoolbox", "-b:v", "8M", "-c:a", "copy", url.path,
        ])
        guard r.status == 0 else { throw NSError(domain: "Fixtures", code: 1, userInfo: [NSLocalizedDescriptionKey: r.error]) }
        return url
    }
    static func longMP4() throws -> URL {
        try TestMedia.make("long_1080p.mp4", width: 1920, height: 1080, seconds: 20, video: ["-c:v", "h264_videotoolbox", "-b:v", "10M", "-pix_fmt", "yuv420p"])
    }
}
