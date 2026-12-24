import AppKit
import ReframeCore
import SwiftUI

enum ViewMode: String, CaseIterable, Identifiable {
    case edit, result
    var id: String { rawValue }
    var title: String { self == .edit ? "Edit" : "Result" }
    var symbol: String { self == .edit ? "crop" : "eye" }
}

/// Crop editing for the selected video: gestures, numeric edits, aspect ratios,
/// nudging and undo/redo through the window's `UndoManager`.
@Observable
final class EditorModel {
    private(set) var item: MediaItem?
    var playback = PlaybackController()
    var viewMode: ViewMode = .edit
    var grid: GridStyle = GridStyle(rawValue: UserDefaults.standard.string(forKey: Preferences.defaultGrid) ?? "") ?? .thirds
    var isInteracting = false
    private var lastGrid = GridStyle.thirds
    weak var undoManager: UndoManager?

    private var gestureStart: CropState?
    private var gestureHandle: CropHandle = .interior

    struct CropState: Equatable {
        var rect: PixelRect
        var aspect: AspectRatioPreset
    }

    func load(_ item: MediaItem?) {
        // A drag still in progress belongs to the previous video.
        endGesture()
        self.item = item
        viewMode = .edit
        guard let item, item.state == .ready, let info = item.info, let index = item.videoStreamIndex else {
            playback.detach()
            return
        }
        playback.load(media: info, streamIndex: index)
    }

    func selectVideoStream(_ index: Int) {
        guard let item, item.videoStreamIndex != index else { return }
        item.videoStreamIndex = index
        Workspace.shared.applyDefaultCrop(to: item)
        undoManager?.removeAllActions(withTarget: item)
        load(item)
    }

    var geometry: CropGeometry? { item?.geometry }
    var crop: PixelRect { item?.crop ?? PixelRect(x: 0, y: 0, width: 0, height: 0) }

    // MARK: Undoable changes

    private func apply(_ state: CropState, to item: MediaItem, actionName: String) {
        let previous = CropState(rect: item.crop, aspect: item.aspect)
        guard previous != state else { return }
        item.crop = state.rect
        item.aspect = state.aspect
        undoManager?.registerUndo(withTarget: item) { [weak self] target in
            MainActor.assumeIsolated { self?.apply(previous, to: target, actionName: actionName) }
        }
        undoManager?.setActionName(actionName)
    }

    func setCrop(_ rect: PixelRect, actionName: String = "Change Crop") {
        guard let item, let geometry else { return }
        apply(CropState(rect: geometry.normalized(rect), aspect: item.aspect), to: item, actionName: actionName)
    }

    func setAspect(_ preset: AspectRatioPreset) {
        guard let item, let geometry else { return }
        let preset = preset.canonical
        var rect = item.crop
        if let aspect = preset.value(originalDisplayAspect: geometry.displayAspect) {
            rect = preset == .original ? geometry.fitted(aspect: aspect) : geometry.applying(aspect: aspect, to: rect)
        }
        apply(CropState(rect: rect, aspect: preset), to: item, actionName: "Change Aspect Ratio")
    }

    /// Swaps a fixed ratio between landscape and portrait (e.g. 16:9 ↔ 9:16).
    func flipAspect() {
        guard let item else { return }
        switch item.aspect {
        case let .ratio(w, h): setAspect(.ratio(h, w))
        case let .custom(w, h): setAspect(.custom(h, w))
        case .original:
            if let g = geometry { setAspect(.custom(1, g.displayAspect)) }
        case .freeform:
            break
        }
    }

    func resetCrop() {
        guard let item, let geometry else { return }
        apply(CropState(rect: geometry.fullRect, aspect: .freeform), to: item, actionName: "Reset Crop")
    }

    func nudge(dx: Int, dy: Int) {
        guard let geometry else { return }
        setCrop(geometry.moved(crop, dx: dx, dy: dy), actionName: "Move Crop")
    }

    /// Sets one numeric field, honouring the aspect ratio when locked.
    func setField(x: Int? = nil, y: Int? = nil, width: Int? = nil, height: Int? = nil) {
        guard let item, let geometry else { return }
        // Any number can be typed; the frame limits it below, but the maths in between must not overflow.
        let limit = { (v: Int) in min(max(v, -1_000_000), 1_000_000) }
        let (x, y, width, height) = (x.map(limit), y.map(limit), width.map(limit), height.map(limit))
        var r = item.crop
        if let x { r.x = x }
        if let y { r.y = y }
        if let aspect = item.aspectValue {
            let ratio = aspect / geometry.pixelAspect
            if let width {
                r.width = width
                r.height = Int((Double(width) / ratio).rounded())
            } else if let height {
                r.height = height
                r.width = Int((Double(height) * ratio).rounded())
            }
            // Keep within the frame while preserving the ratio.
            let scale = min(1, Double(geometry.bounds.width) / Double(max(r.width, 1)), Double(geometry.bounds.height) / Double(max(r.height, 1)))
            if scale < 1 {
                r.width = Int(Double(r.width) * scale)
                r.height = Int(Double(r.height) * scale)
            }
        } else {
            if let width { r.width = width }
            if let height { r.height = height }
        }
        setCrop(r, actionName: width != nil || height != nil ? "Resize Crop" : "Move Crop")
    }

    // MARK: Gestures (one undo step per drag)

    func beginGesture(handle: CropHandle) {
        guard let item else { return }
        gestureStart = CropState(rect: item.crop, aspect: item.aspect)
        gestureHandle = handle
        isInteracting = true
    }

    func updateGesture(dx: Double, dy: Double, lockAspect: Bool, fromCenter: Bool) {
        guard let item, let geometry, let start = gestureStart else { return }
        var aspect = item.aspectValue
        if aspect == nil && lockAspect { aspect = geometry.displayAspect(of: start.rect) }
        item.crop = geometry.resized(start.rect, handle: gestureHandle, dx: dx, dy: dy, aspect: aspect, fromCenter: fromCenter)
    }

    func endGesture() {
        guard let item, let start = gestureStart else { return }
        isInteracting = false
        gestureStart = nil
        let final = CropState(rect: item.crop, aspect: item.aspect)
        guard final != start else { return }
        item.crop = start.rect
        item.aspect = start.aspect
        apply(final, to: item, actionName: gestureHandle == .interior ? "Move Crop" : "Resize Crop")
    }

    func cancelGesture() {
        guard let item, let start = gestureStart else { return }
        item.crop = start.rect
        gestureStart = nil
        isInteracting = false
    }

    // MARK: Number fields

    var cropX: Int { get { crop.x } set { setField(x: newValue) } }
    var cropY: Int { get { crop.y } set { setField(y: newValue) } }
    var cropWidth: Int { get { crop.width } set { setField(width: newValue) } }
    var cropHeight: Int { get { crop.height } set { setField(height: newValue) } }

    // MARK: Grid

    /// Turns the overlay off, or back on with the last style used.
    func toggleGrid() {
        if grid == .none {
            grid = lastGrid
        } else {
            lastGrid = grid
            grid = .none
        }
    }

    // MARK: Other videos

    /// Gives every other video this crop, as one undo step.
    func applyToOthers(_ mode: Workspace.CropTransfer, in workspace: Workspace) {
        let others = workspace.readyItems.filter { $0.id != item?.id }
        let before = others.map { CropState(rect: $0.crop, aspect: $0.aspect) }
        workspace.applyCropToAll(mode)
        let after = others.map { CropState(rect: $0.crop, aspect: $0.aspect) }
        // An empty group would leave an Undo step that does nothing.
        guard before != after else { return }
        undoManager?.beginUndoGrouping()
        for (index, other) in others.enumerated() {
            // Step back, then apply through the undoable path.
            other.crop = before[index].rect
            other.aspect = before[index].aspect
            apply(after[index], to: other, actionName: "Apply Crop to All Videos")
        }
        undoManager?.endUndoGrouping()
    }

    /// Forgets undo steps for a video that has been closed.
    func forgetUndo(for item: MediaItem) {
        undoManager?.removeAllActions(withTarget: item)
    }
}
