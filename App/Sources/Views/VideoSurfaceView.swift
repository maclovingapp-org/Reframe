import AppKit
import QuartzCore
import ReframeCore
import SwiftUI

/// Hosts the playback engine's video layer and positions it from a `CanvasLayout`.
/// Result view is pure Core Animation compositing: the full frame is placed so that the
/// crop fills a clipping container — no re-encoding and no CPU copies.
final class VideoSurfaceView: NSView {
    private let clipLayer = CALayer()
    private var videoLayer: CALayer?

    var layout: CanvasLayout = .zero { didSet { if layout != oldValue { applyLayout() } } }
    var orientation: VideoOrientation = .identity { didSet { applyLayout() } }
    var appliesOrientation = true { didSet { applyLayout() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let root = CALayer()
        root.isGeometryFlipped = true
        layer = root
        wantsLayer = true
        clipLayer.masksToBounds = true
        clipLayer.isGeometryFlipped = false
        root.addSublayer(clipLayer)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    func setVideoLayer(_ newLayer: CALayer?) {
        guard newLayer !== videoLayer else { return }
        videoLayer?.removeFromSuperlayer()
        videoLayer = newLayer
        if let newLayer {
            newLayer.removeAllAnimations()
            clipLayer.addSublayer(newLayer)
        }
        applyLayout()
    }

    private func applyLayout() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        clipLayer.frame = layout.clipRect
        guard let videoLayer else { return }
        // Video rect in the clip layer's coordinate space.
        let rect = layout.videoRect.offsetBy(dx: -layout.clipRect.minX, dy: -layout.clipRect.minY)
        videoLayer.setAffineTransform(.identity)
        if appliesOrientation || orientation.isIdentity {
            videoLayer.frame = rect
            return
        }
        // Present stored frames upright: mirror first, then rotate (display = R · M · stored).
        let swaps = orientation.rotation.swapsDimensions
        videoLayer.bounds = CGRect(x: 0, y: 0, width: swaps ? rect.height : rect.width, height: swaps ? rect.width : rect.height)
        videoLayer.position = CGPoint(x: rect.midX, y: rect.midY)
        let angle = CGFloat(orientation.rotation.rawValue) * .pi / 180
        var transform = CGAffineTransform(rotationAngle: angle)
        if orientation.mirrored { transform = transform.scaledBy(x: -1, y: 1) }
        videoLayer.setAffineTransform(transform)
    }
}

struct VideoSurface: NSViewRepresentable {
    var videoLayer: CALayer?
    var layout: CanvasLayout
    var orientation: VideoOrientation
    var appliesOrientation: Bool

    func makeNSView(context: Context) -> VideoSurfaceView { VideoSurfaceView(frame: .zero) }

    func updateNSView(_ view: VideoSurfaceView, context: Context) {
        #if DEBUG
        if let still = DebugSnapshots.stillFrameLayer {
            view.setVideoLayer(still)
            view.appliesOrientation = true
            view.orientation = orientation
            view.layout = layout
            return
        }
        #endif
        view.setVideoLayer(videoLayer)
        view.appliesOrientation = appliesOrientation
        view.orientation = orientation
        view.layout = layout
    }
}
