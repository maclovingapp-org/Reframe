import XCTest
@testable import ReframeCore

final class CropGeometryTests: XCTestCase {
    let geometry = CropGeometry(bounds: PixelSize(width: 1920, height: 1080))

    func testFullRectCoversFrame() {
        XCTAssertEqual(geometry.fullRect, PixelRect(x: 0, y: 0, width: 1920, height: 1080))
    }

    func testFittedAspectRatiosAreExactAndCentered() {
        let square = geometry.fitted(aspect: 1)
        XCTAssertEqual(square, PixelRect(x: 420, y: 0, width: 1080, height: 1080))
        let portrait = geometry.fitted(aspect: 9.0 / 16.0)
        XCTAssertEqual(portrait.height, 1080)
        XCTAssertEqual(portrait.width, 608) // 607.5 rounded to an even width
        XCTAssertEqual(portrait.x + portrait.width / 2, 960, accuracy: 1)
        let cinema = geometry.fitted(aspect: 2.39)
        XCTAssertEqual(cinema.width, 1920)
        XCTAssertEqual(Double(cinema.width) / Double(cinema.height), 2.39, accuracy: 0.01)
    }

    func testAllPresetsProduceValidRects() {
        for preset in AspectRatioPreset.fixedPresets {
            guard let aspect = preset.value(originalDisplayAspect: geometry.displayAspect) else { continue }
            let rect = geometry.fitted(aspect: aspect)
            XCTAssertTrue(geometry.fullRect.contains(rect), "\(preset.title) \(rect)")
            XCTAssertEqual(rect.width % 2, 0)
            XCTAssertEqual(rect.height % 2, 0)
            XCTAssertEqual(geometry.displayAspect(of: rect), aspect, accuracy: 0.02, preset.title)
        }
    }

    func testFreeformResizeEachHandle() {
        let start = PixelRect(x: 400, y: 200, width: 800, height: 600)
        var r = geometry.resized(start, handle: .bottomRight, dx: 100, dy: 50, aspect: nil, fromCenter: false)
        XCTAssertEqual(r, PixelRect(x: 400, y: 200, width: 900, height: 650))
        r = geometry.resized(start, handle: .topLeft, dx: -100, dy: -50, aspect: nil, fromCenter: false)
        XCTAssertEqual(r, PixelRect(x: 300, y: 150, width: 900, height: 650))
        r = geometry.resized(start, handle: .left, dx: 40, dy: 999, aspect: nil, fromCenter: false)
        XCTAssertEqual(r, PixelRect(x: 440, y: 200, width: 760, height: 600))
        r = geometry.resized(start, handle: .top, dx: 999, dy: 20, aspect: nil, fromCenter: false)
        XCTAssertEqual(r, PixelRect(x: 400, y: 220, width: 800, height: 580))
        r = geometry.resized(start, handle: .right, dx: 10, dy: 0, aspect: nil, fromCenter: false)
        XCTAssertEqual(r, PixelRect(x: 400, y: 200, width: 810, height: 600))
        r = geometry.resized(start, handle: .bottom, dx: 0, dy: -100, aspect: nil, fromCenter: false)
        XCTAssertEqual(r, PixelRect(x: 400, y: 200, width: 800, height: 500))
        r = geometry.resized(start, handle: .topRight, dx: 50, dy: -50, aspect: nil, fromCenter: false)
        XCTAssertEqual(r, PixelRect(x: 400, y: 150, width: 850, height: 650))
        r = geometry.resized(start, handle: .bottomLeft, dx: -50, dy: 50, aspect: nil, fromCenter: false)
        XCTAssertEqual(r, PixelRect(x: 350, y: 200, width: 850, height: 650))
    }

    func testResizeFromCenterIsSymmetric() {
        let start = PixelRect(x: 400, y: 200, width: 800, height: 600)
        let r = geometry.resized(start, handle: .right, dx: 50, dy: 0, aspect: nil, fromCenter: true)
        XCTAssertEqual(r, PixelRect(x: 350, y: 200, width: 900, height: 600))
    }

    func testAspectLockedResizeKeepsRatioAndBounds() {
        let start = geometry.fitted(aspect: 16.0 / 9.0, maxSize: (960, 540))
        for handle in CropHandle.allCases where handle != .interior {
            for delta in [-300.0, -20, 15, 700] {
                let r = geometry.resized(start, handle: handle, dx: delta, dy: delta * 0.7, aspect: 16.0 / 9.0, fromCenter: false)
                XCTAssertTrue(geometry.fullRect.contains(r), "\(handle) \(delta) \(r)")
                XCTAssertEqual(Double(r.width) / Double(r.height), 16.0 / 9.0, accuracy: 0.03, "\(handle) \(delta) \(r)")
            }
        }
    }

    func testCropNeverLeavesFrame() {
        let start = PixelRect(x: 1500, y: 800, width: 400, height: 200)
        let moved = geometry.moved(start, dx: 1000, dy: 1000)
        XCTAssertEqual(moved, PixelRect(x: 1520, y: 880, width: 400, height: 200))
        let grown = geometry.resized(start, handle: .bottomRight, dx: 5000, dy: 5000, aspect: nil, fromCenter: false)
        XCTAssertEqual(grown.maxX, 1920)
        XCTAssertEqual(grown.maxY, 1080)
        let shrunk = geometry.resized(start, handle: .bottomRight, dx: -5000, dy: -5000, aspect: nil, fromCenter: false)
        XCTAssertEqual(shrunk.width, geometry.minimumSize)
        XCTAssertEqual(shrunk.height, geometry.minimumSize)
    }

    func testOddDimensionsAreAligned() {
        let odd = CropGeometry(bounds: PixelSize(width: 641, height: 359))
        XCTAssertEqual(odd.fullRect, PixelRect(x: 0, y: 0, width: 640, height: 358))
        let n = odd.normalized(PixelRect(x: 3, y: 5, width: 101, height: 77))
        XCTAssertEqual(n.width % 2, 0)
        XCTAssertEqual(n.height % 2, 0)
        XCTAssertEqual(n.x, 3, "Position keeps single-pixel precision")
    }

    func testAnamorphicAspect() {
        // 1440×1080 stored with 4:3 pixels displays as 16:9.
        let g = CropGeometry(bounds: PixelSize(width: 1440, height: 1080), pixelAspect: 4.0 / 3.0)
        XCTAssertEqual(g.displayAspect, 16.0 / 9.0, accuracy: 0.001)
        let square = g.fitted(aspect: 1)
        XCTAssertEqual(g.displayAspect(of: square), 1, accuracy: 0.01)
        XCTAssertEqual(square.height, 1080)
        XCTAssertEqual(square.width, 810)
    }

    func testCustomRatioParsing() {
        XCTAssertEqual(AspectRatioPreset.parse("7:5"), .custom(7, 5))
        XCTAssertEqual(AspectRatioPreset.parse("10x16"), .custom(10, 16))
        XCTAssertEqual(AspectRatioPreset.parse("2.35:1"), .custom(2.35, 1))
        XCTAssertEqual(AspectRatioPreset.parse("1.85"), .custom(1.85, 1))
        XCTAssertNil(AspectRatioPreset.parse("abc"))
        XCTAssertNil(AspectRatioPreset.parse("0:1"))
        XCTAssertEqual(AspectRatioPreset.custom(2.35, 1).title, "2.35:1")
    }

    // MARK: Orientation

    func testOrientationRectMapping() {
        let stored = PixelSize(width: 1920, height: 1080)
        let crop = PixelRect(x: 100, y: 200, width: 300, height: 400) // display coordinates
        // 90° clockwise: display is 1080×1920.
        let r90 = VideoOrientation(rotation: .clockwise90).storedRect(forDisplay: crop, storedSize: stored)
        XCTAssertEqual(r90, PixelRect(x: 200, y: 1080 - 100 - 300, width: 400, height: 300))
        let r180 = VideoOrientation(rotation: .clockwise180).storedRect(forDisplay: crop, storedSize: stored)
        XCTAssertEqual(r180, PixelRect(x: 1920 - 400, y: 1080 - 600, width: 300, height: 400))
        let r270 = VideoOrientation(rotation: .clockwise270).storedRect(forDisplay: crop, storedSize: stored)
        XCTAssertEqual(r270, PixelRect(x: 1920 - 200 - 400, y: 100, width: 400, height: 300))
        let mirrored = VideoOrientation(rotation: .none, mirrored: true).storedRect(forDisplay: crop, storedSize: stored)
        XCTAssertEqual(mirrored, PixelRect(x: 1920 - 400, y: 200, width: 300, height: 400))
    }

    func testOutputTransformAgreesWithRectMapping() {
        let stored = PixelSize(width: 640, height: 360)
        let crop = PixelRect(x: 40, y: 60, width: 100, height: 80)
        for rotation in VideoRotation.allCases {
            for mirrored in [false, true] {
                let o = VideoOrientation(rotation: rotation, mirrored: mirrored)
                let display = o.displaySize(forStored: stored)
                let c = PixelRect(x: crop.x, y: crop.y, width: min(crop.width, display.width - crop.x), height: min(crop.height, display.height - crop.y))
                let map = o.outputToStoredTransform(crop: c, storedSize: stored)
                let rect = o.storedRect(forDisplay: c, storedSize: stored)
                // The images of the output corners must span exactly the stored rect.
                let corners = [(0.0, 0.0), (Double(c.width), 0), (0, Double(c.height)), (Double(c.width), Double(c.height))].map { map.apply($0.0, $0.1) }
                XCTAssertEqual(corners.map(\.0).min()!, Double(rect.x), accuracy: 1e-9, "\(o)")
                XCTAssertEqual(corners.map(\.0).max()!, Double(rect.maxX), accuracy: 1e-9, "\(o)")
                XCTAssertEqual(corners.map(\.1).min()!, Double(rect.y), accuracy: 1e-9, "\(o)")
                XCTAssertEqual(corners.map(\.1).max()!, Double(rect.maxY), accuracy: 1e-9, "\(o)")
            }
        }
    }

    func testDisplayMatrixParsing() {
        func matrix(_ degreesClockwise: Double, mirror: Bool = false) -> [Int32] {
            let r = degreesClockwise * .pi / 180
            var a = cos(r), b = sin(r)
            let c = -sin(r), d = cos(r)
            if mirror { a = -a; b = -b }
            return [Int32(a * 65536), Int32(b * 65536), 0, Int32(c * 65536), Int32(d * 65536), 0, 0, 0, 1 << 30]
        }
        for (degrees, expected) in [(0.0, VideoRotation.none), (90, .clockwise90), (180, .clockwise180), (270, .clockwise270), (-90, .clockwise270)] {
            let m = matrix(degrees)
            let o = m.withUnsafeBufferPointer { MediaProbe.orientationFromDisplayMatrix($0.baseAddress!) }
            XCTAssertEqual(o.rotation, expected, "\(degrees)")
            XCTAssertFalse(o.mirrored)
        }
        let flipped = matrix(0, mirror: true).withUnsafeBufferPointer { MediaProbe.orientationFromDisplayMatrix($0.baseAddress!) }
        XCTAssertTrue(flipped.mirrored)
        XCTAssertEqual(flipped.rotation, .none)
    }

    // MARK: Bitstream helpers

    func testAnnexBConversion() {
        let annexB: [UInt8] = [0, 0, 0, 1, 0x67, 1, 2, 3, 0, 0, 1, 0x68, 4, 5, 0, 0, 0, 1, 0x65, 9]
        let converted = annexB.withUnsafeBufferPointer { NALUnits.annexBToLengthPrefixed($0) }
        XCTAssertEqual([UInt8](converted), [0, 0, 0, 4, 0x67, 1, 2, 3, 0, 0, 0, 3, 0x68, 4, 5, 0, 0, 0, 2, 0x65, 9])
        let sets = annexB.withUnsafeBufferPointer { NALUnits.parameterSets(annexB: $0, hevc: false) }
        XCTAssertEqual(sets.map { [UInt8]($0) }, [[0x67, 1, 2, 3], [0x68, 4, 5]])
    }

    func testHDRMetadataSerialization() {
        let hdr = HDRMetadata(displayPrimaries: [13250, 34500, 7500, 3000, 34000, 16000], whitePoint: [15635, 16450],
                              maxLuminance: 10_000_000, minLuminance: 50, maxContentLightLevel: 1000, maxFrameAverageLightLevel: 400,
                              hasMasteringDisplay: true, hasContentLightLevel: true)
        XCTAssertEqual(hdr.masteringDisplayData?.count, 24)
        XCTAssertEqual(hdr.contentLightLevelData.map { [UInt8]($0) }, [0x03, 0xE8, 0x01, 0x90])
    }
}

/// The canvas mapping shared by the video layer and the crop overlay.
final class CanvasLayoutTests: XCTestCase {
    let insets = EdgeInsetsValue(top: 20, leading: 20, bottom: 80, trailing: 20)
    let frame = PixelSize(width: 1920, height: 1080)
    let crop = PixelRect(x: 480, y: 270, width: 960, height: 540)

    func testEditModeFitsAndMapsCrop() {
        let l = CanvasLayout(viewSize: CGSize(width: 1000, height: 700), insets: insets, frame: frame, pixelAspect: 1, crop: crop, mode: .edit)
        XCTAssertEqual(l.videoRect.width / l.videoRect.height, 16.0 / 9.0, accuracy: 0.01)
        XCTAssertLessThanOrEqual(l.videoRect.maxX, 980)
        let r = l.viewRect(for: crop)
        XCTAssertEqual(r.midX, l.videoRect.midX, accuracy: 1)
        XCTAssertEqual(r.width, l.videoRect.width / 2, accuracy: 1)
    }

    func testResultModeShowsExactlyTheCrop() {
        let l = CanvasLayout(viewSize: CGSize(width: 1000, height: 700), insets: insets, frame: frame, pixelAspect: 1, crop: crop, mode: .result)
        let r = l.viewRect(for: crop)
        XCTAssertEqual(r.minX, l.clipRect.minX, accuracy: 0.5)
        XCTAssertEqual(r.minY, l.clipRect.minY, accuracy: 0.5)
        XCTAssertEqual(r.width, l.clipRect.width, accuracy: 0.5)
        XCTAssertEqual(r.height, l.clipRect.height, accuracy: 0.5)
    }

    func testLayoutChangesNeverAlterCrop() {
        // The crop lives in pixels; any window size maps the same pixels back.
        for size in [CGSize(width: 400, height: 300), CGSize(width: 2400, height: 900), CGSize(width: 900, height: 1600)] {
            let l = CanvasLayout(viewSize: size, insets: insets, frame: frame, pixelAspect: 1, crop: crop, mode: .edit)
            let r = l.viewRect(for: crop)
            let (x, y) = l.pixels(CGSize(width: r.minX - l.videoRect.minX, height: r.minY - l.videoRect.minY))
            XCTAssertEqual(x, Double(crop.x), accuracy: 0.01)
            XCTAssertEqual(y, Double(crop.y), accuracy: 0.01)
        }
    }

    func testAnamorphicDisplayWidth() {
        let l = CanvasLayout(viewSize: CGSize(width: 2000, height: 2000), insets: EdgeInsetsValue(top: 0, leading: 0, bottom: 0, trailing: 0),
                             frame: PixelSize(width: 1440, height: 1080), pixelAspect: 4.0 / 3.0, crop: crop, mode: .edit)
        XCTAssertEqual(l.videoRect.width / l.videoRect.height, 16.0 / 9.0, accuracy: 0.01)
    }
}

final class AspectCanonicalTests: XCTestCase {
    func testCustomMatchingPresetIsCanonical() {
        XCTAssertEqual(AspectRatioPreset.custom(9, 16).canonical, .ratio(9, 16))
        XCTAssertEqual(AspectRatioPreset.custom(18, 32).canonical, .ratio(9, 16))
        XCTAssertEqual(AspectRatioPreset.custom(7, 5).canonical, .custom(7, 5))
    }

    /// A lone number follows the same limits as "w:h"; an extreme one used to crash the crop maths.
    func testExtremeRatiosAreRefused() {
        for text in ["1e305", "1e-305", "0.01", "50"] { XCTAssertNil(AspectRatioPreset.parse(text), text) }
        XCTAssertEqual(AspectRatioPreset.parse("1.85"), .custom(1.85, 1))
    }
}
