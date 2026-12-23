import AppKit
import ReframeCore
import SwiftUI

/// The interactive crop frame drawn over the video in Edit mode.
struct CropOverlayView: View {
    @Bindable var editor: EditorModel
    let layout: CanvasLayout
    let canvasSize: CGSize

    @State private var activeHandle: CropHandle?
    @State private var hoverHandle: CropHandle?

    private var cropRect: CGRect { layout.viewRect(for: editor.crop) }

    var body: some View {
        ZStack {
            Canvas { context, size in
                draw(in: &context, size: size)
            }
            .allowsHitTesting(false)
            handles
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .gesture(dragGesture)
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case let .active(location):
                let handle = hitTest(location)
                if hoverHandle != handle { hoverHandle = handle }
                Self.cursor(for: activeHandle ?? handle).set()
            case .ended:
                hoverHandle = nil
                if activeHandle == nil { NSCursor.arrow.set() }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Crop area")
        .accessibilityValue("Position \(editor.crop.x), \(editor.crop.y). Size \(editor.crop.width) by \(editor.crop.height) pixels")
        .accessibilityHint("Use the actions to move or resize the crop, or the inspector for exact values.")
        .accessibilityAction(named: "Move Left") { editor.nudge(dx: -10, dy: 0) }
        .accessibilityAction(named: "Move Right") { editor.nudge(dx: 10, dy: 0) }
        .accessibilityAction(named: "Move Up") { editor.nudge(dx: 0, dy: -10) }
        .accessibilityAction(named: "Move Down") { editor.nudge(dx: 0, dy: 10) }
        .accessibilityAction(named: "Make Larger") { resizeByKeyboard(24) }
        .accessibilityAction(named: "Make Smaller") { resizeByKeyboard(-24) }
        .accessibilityAction(named: "Reset Crop") { editor.resetCrop() }
    }

    private func resizeByKeyboard(_ amount: Double) {
        editor.beginGesture(handle: .bottomRight)
        editor.updateGesture(dx: amount, dy: amount, lockAspect: false, fromCenter: true)
        editor.endGesture()
    }

    // MARK: Drawing

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let rect = cropRect
        let video = layout.videoRect
        // Dim outside the crop (only over the video).
        var dim = Path(video)
        dim.addRect(rect)
        context.fill(dim, with: .color(.black.opacity(0.58)), style: FillStyle(eoFill: true))

        // Grid, clipped to the crop.
        let gridOpacity = editor.isInteracting ? 0.6 : 0.32
        var gridPath = Path()
        switch editor.grid {
        case .none:
            break
        case .thirds:
            for f in [1.0 / 3, 2.0 / 3] {
                gridPath.addVLine(rect, x: rect.minX + rect.width * f)
                gridPath.addHLine(rect, y: rect.minY + rect.height * f)
            }
        case .golden:
            let phi = 0.381966
            for f in [phi, 1 - phi] {
                gridPath.addVLine(rect, x: rect.minX + rect.width * f)
                gridPath.addHLine(rect, y: rect.minY + rect.height * f)
            }
        case .crosshair:
            let arm = min(rect.width, rect.height) * 0.08
            gridPath.move(to: CGPoint(x: rect.midX - arm, y: rect.midY))
            gridPath.addLine(to: CGPoint(x: rect.midX + arm, y: rect.midY))
            gridPath.move(to: CGPoint(x: rect.midX, y: rect.midY - arm))
            gridPath.addLine(to: CGPoint(x: rect.midX, y: rect.midY + arm))
        }
        if !gridPath.isEmpty {
            // A faint dark shadow line keeps the grid legible over bright video.
            context.stroke(gridPath, with: .color(.black.opacity(gridOpacity * 0.5)), lineWidth: 1.5)
            context.stroke(gridPath, with: .color(.white.opacity(gridOpacity)), lineWidth: 0.75)
        }

        // Crisp border with a hairline dark outline for contrast on white video.
        let border = Path(rect.insetBy(dx: 0.5, dy: 0.5))
        context.stroke(Path(rect.insetBy(dx: -0.5, dy: -0.5)), with: .color(.black.opacity(0.35)), lineWidth: 1)
        context.stroke(border, with: .color(.white.opacity(0.95)), lineWidth: 1)
    }

    /// Corner brackets and edge bars, drawn as shapes so they animate on hover.
    private var handles: some View {
        let rect = cropRect
        let thickness: CGFloat = 3
        let corner = min(22, max(10, min(rect.width, rect.height) / 4))
        let edge = min(28, max(12, min(rect.width, rect.height) / 3))
        return ZStack {
            ForEach(CropHandle.allCases.filter { $0 != .interior }, id: \.self) { handle in
                HandleShape(handle: handle, corner: corner, edge: edge, thickness: thickness)
                    .fill(.white)
                    .shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5)
                    .frame(width: rect.width + thickness * 2, height: rect.height + thickness * 2)
                    .position(x: rect.midX, y: rect.midY)
                    .opacity(hoverHandle == handle || activeHandle == handle ? 1 : 0.9)
            }
        }
    }

    // MARK: Interaction

    /// Hit areas are generous (Fitts's law) but corners win over edges.
    private func hitTest(_ p: CGPoint) -> CropHandle? {
        let r = cropRect
        let tolerance: CGFloat = 12
        let near = { (a: CGFloat, b: CGFloat) in abs(a - b) <= tolerance }
        let inX = p.x >= r.minX - tolerance && p.x <= r.maxX + tolerance
        let inY = p.y >= r.minY - tolerance && p.y <= r.maxY + tolerance
        guard inX && inY else { return nil }
        let left = near(p.x, r.minX), right = near(p.x, r.maxX), top = near(p.y, r.minY), bottom = near(p.y, r.maxY)
        switch (left, right, top, bottom) {
        case (true, _, true, _): return .topLeft
        case (_, true, true, _): return .topRight
        case (true, _, _, true): return .bottomLeft
        case (_, true, _, true): return .bottomRight
        case (true, _, _, _): return .left
        case (_, true, _, _): return .right
        case (_, _, true, _): return .top
        case (_, _, _, true): return .bottom
        default: return r.contains(p) ? .interior : nil
        }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                if activeHandle == nil {
                    guard let handle = hitTest(value.startLocation) else { return }
                    activeHandle = handle
                    editor.beginGesture(handle: handle)
                    if handle == .interior { NSCursor.closedHand.set() }
                }
                let flags = NSEvent.modifierFlags
                let (dx, dy) = layout.pixels(value.translation)
                editor.updateGesture(dx: dx, dy: dy, lockAspect: flags.contains(.shift), fromCenter: flags.contains(.option))
            }
            .onEnded { _ in
                guard activeHandle != nil else { return }
                editor.endGesture()
                activeHandle = nil
                Self.cursor(for: hoverHandle).set()
            }
    }

    static func cursor(for handle: CropHandle?) -> NSCursor {
        switch handle {
        case .topLeft: .frameResize(position: .topLeft, directions: .all)
        case .topRight: .frameResize(position: .topRight, directions: .all)
        case .bottomLeft: .frameResize(position: .bottomLeft, directions: .all)
        case .bottomRight: .frameResize(position: .bottomRight, directions: .all)
        case .top: .frameResize(position: .top, directions: .all)
        case .bottom: .frameResize(position: .bottom, directions: .all)
        case .left: .frameResize(position: .left, directions: .all)
        case .right: .frameResize(position: .right, directions: .all)
        case .interior: .openHand
        case nil: .arrow
        }
    }
}

private extension Path {
    mutating func addVLine(_ r: CGRect, x: CGFloat) {
        move(to: CGPoint(x: x, y: r.minY))
        addLine(to: CGPoint(x: x, y: r.maxY))
    }
    mutating func addHLine(_ r: CGRect, y: CGFloat) {
        move(to: CGPoint(x: r.minX, y: y))
        addLine(to: CGPoint(x: r.maxX, y: y))
    }
}

/// One crop handle: an L-shaped bracket for corners, a short bar for edges. Drawn in a
/// frame that extends the crop by `thickness` on each side so brackets sit outside it.
nonisolated struct HandleShape: Shape {
    var handle: CropHandle
    var corner: CGFloat
    var edge: CGFloat
    var thickness: CGFloat

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let t = thickness
        let r = rect
        switch handle {
        case .topLeft:
            p.addRect(CGRect(x: r.minX, y: r.minY, width: corner, height: t))
            p.addRect(CGRect(x: r.minX, y: r.minY, width: t, height: corner))
        case .topRight:
            p.addRect(CGRect(x: r.maxX - corner, y: r.minY, width: corner, height: t))
            p.addRect(CGRect(x: r.maxX - t, y: r.minY, width: t, height: corner))
        case .bottomLeft:
            p.addRect(CGRect(x: r.minX, y: r.maxY - t, width: corner, height: t))
            p.addRect(CGRect(x: r.minX, y: r.maxY - corner, width: t, height: corner))
        case .bottomRight:
            p.addRect(CGRect(x: r.maxX - corner, y: r.maxY - t, width: corner, height: t))
            p.addRect(CGRect(x: r.maxX - t, y: r.maxY - corner, width: t, height: corner))
        case .top:
            p.addRect(CGRect(x: r.midX - edge / 2, y: r.minY, width: edge, height: t))
        case .bottom:
            p.addRect(CGRect(x: r.midX - edge / 2, y: r.maxY - t, width: edge, height: t))
        case .left:
            p.addRect(CGRect(x: r.minX, y: r.midY - edge / 2, width: t, height: edge))
        case .right:
            p.addRect(CGRect(x: r.maxX - t, y: r.midY - edge / 2, width: t, height: edge))
        case .interior:
            break
        }
        return p
    }
}
