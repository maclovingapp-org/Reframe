import AppKit
import ReframeCore
import SwiftUI
import UniformTypeIdentifiers

/// One imported video and its crop.
@Observable
final class MediaItem: Identifiable {
    enum LoadState: Equatable {
        case loading
        case ready
        case failed(String)
    }

    let id = UUID()
    let url: URL
    var info: MediaInfo?
    var state: LoadState = .loading
    var crop = PixelRect(x: 0, y: 0, width: 16, height: 16)
    var aspect: AspectRatioPreset = .freeform
    var videoStreamIndex: Int?
    var thumbnail: CGImage?
    /// Evenly spaced frames for the timeline, filled in one at a time after the video opens.
    var filmstrip: [CGImage] = []
    /// Keeps a video's colour when other videos are closed.
    var colorIndex = 0
    var batchState: BatchExportManager.JobState?
    private let accessingSecurityScope: Bool

    init(url: URL) {
        self.url = url
        accessingSecurityScope = url.startAccessingSecurityScopedResource()
    }

    func releaseAccess() {
        if accessingSecurityScope { url.stopAccessingSecurityScopedResource() }
    }

    var name: String { url.lastPathComponent }
    var baseName: String { url.deletingPathExtension().lastPathComponent }

    var stream: VideoStreamInfo? {
        guard let info else { return nil }
        return videoStreamIndex.flatMap { info.videoStream(index: $0) } ?? info.primaryVideoStream
    }

    var geometry: CropGeometry? {
        guard let stream else { return nil }
        return CropGeometry(bounds: stream.displaySize, pixelAspect: stream.pixelAspect)
    }

    /// Displayed aspect of the selected preset, or nil for freeform.
    var aspectValue: Double? {
        guard let geometry else { return nil }
        return aspect.value(originalDisplayAspect: geometry.displayAspect)
    }
}

/// The document-like state of the single Reframe window: imported videos, the
/// selection, and app-level presentation state.
@Observable
final class Workspace {
    static let shared = Workspace()

    var items: [MediaItem] = []
    var selectedID: UUID? {
        didSet { if oldValue != selectedID { editor.load(selected) } }
    }
    var editor = EditorModel()
    var isExportPresented = false
    var isBatchExportPresented = false
    var alert: AlertMessage?
    var isAlertPresented: Bool {
        get { alert != nil }
        set { if !newValue { alert = nil } }
    }

    struct AlertMessage: Identifiable {
        let id = UUID()
        var title: String
        var message: String
    }

    var selected: MediaItem? { items.first { $0.id == selectedID } }
    var readyItems: [MediaItem] { items.filter { $0.state == .ready } }
    var isBatch: Bool { items.count > 1 }
    var hasReadySelection: Bool { selected?.state == .ready }

    // MARK: Window actions

    func presentExport() {
        if hasReadySelection { isExportPresented = true }
    }

    func presentBatchExport() {
        if readyItems.count > 1 { isBatchExportPresented = true }
    }

    func closeSelected() {
        if let selected { remove(selected) }
    }

    func revealSelected() {
        if let selected { NSWorkspace.shared.activateFileViewerSelecting([selected.url]) }
    }

    static let videoTypes: [UTType] = {
        var types: [UTType] = [.movie, .video, .mpeg4Movie, .quickTimeMovie, .avi, .mpeg, .mpeg2Video, .mpeg2TransportStream]
        for ext in ["mkv", "webm", "flv", "wmv", "ogv", "vob", "mxf", "m2ts", "mts", "ts", "3gp", "m4v", "asf", "mk3d"] {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        return types
    }()

    // MARK: Import

    func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.title = "Open Video"
        panel.prompt = "Open"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        // Content is validated after selection by probing, not by extension.
        panel.allowedContentTypes = Self.videoTypes + [.data]
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            MainActor.assumeIsolated { self?.importFiles(panel.urls) }
        }
    }

    func importFiles(_ urls: [URL]) {
        var files: [URL] = []
        for url in urls {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                let contents = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                files += contents.filter { Self.looksLikeVideo($0) }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            } else {
                files.append(url)
            }
        }
        let fresh = files.filter { url in !items.contains { $0.url.standardizedFileURL == url.standardizedFileURL } }
        guard !fresh.isEmpty else {
            if let existing = items.first(where: { $0.url.standardizedFileURL == files.first?.standardizedFileURL }) { selectedID = existing.id }
            return
        }
        let newItems = fresh.map { url in
            let item = MediaItem(url: url)
            item.colorIndex = nextColorIndex
            nextColorIndex += 1
            return item
        }
        items.append(contentsOf: newItems)
        if selected == nil || items.count == newItems.count { selectedID = newItems.first?.id }
        for item in newItems { Task { await load(item) } }
    }

    static func looksLikeVideo(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return videoTypes.contains { type.conforms(to: $0) }
    }

    private var failedImports: [String] = []
    private var nextColorIndex = 0

    /// Selects the video above or below the current one. Returns false when there is nothing to select.
    func moveSelection(by delta: Int) -> Bool {
        guard !items.isEmpty else { return false }
        let index = items.firstIndex { $0.id == selectedID } ?? 0
        selectedID = items[min(max(index + delta, 0), items.count - 1)].id
        return true
    }

    private func load(_ item: MediaItem) async {
        do {
            let info = try await MediaProbe.probe(url: item.url)
            item.info = info
            item.videoStreamIndex = info.primaryVideoStream?.index
            applyDefaultCrop(to: item)
            item.state = .ready
            if selectedID == item.id { editor.load(item) }
            #if DEBUG
            applyDebugLaunchState(to: item)
            #endif
            item.thumbnail = await Thumbnailer.thumbnail(for: info)
            for index in 0..<Thumbnailer.filmstripCount {
                // Stop if the video was closed in the meantime.
                guard items.contains(where: { $0.id == item.id }) else { return }
                // Repeat the previous frame if one can't be read, so the rest keep their places.
                guard let frame = await Thumbnailer.filmstripFrame(index, of: info) ?? item.filmstrip.last ?? item.thumbnail else { continue }
                item.filmstrip.append(frame)
            }
        } catch {
            // Closed while it was opening: nothing to report.
            guard items.contains(where: { $0.id == item.id }) else { return }
            item.state = .failed(error.localizedDescription)
            failedImports.append("\(item.name): \(error.localizedDescription)")
            remove(item)
            reportFailures()
        }
    }

    private func reportFailures() {
        guard !failedImports.isEmpty else { return }
        let count = failedImports.count
        alert = AlertMessage(title: count == 1 ? "The file couldn’t be opened" : "\(count) files couldn’t be opened",
                             message: failedImports.joined(separator: "\n"))
        failedImports.removeAll()
    }

    func applyDefaultCrop(to item: MediaItem) {
        guard let geometry = item.geometry else { return }
        let preset = DefaultAspect(rawValue: UserDefaults.standard.string(forKey: Preferences.defaultAspect) ?? "")?.preset ?? .freeform
        item.aspect = preset
        if let aspect = preset.value(originalDisplayAspect: geometry.displayAspect), !preset.isFreeform, preset != .original {
            item.crop = geometry.fitted(aspect: aspect)
        } else {
            item.crop = geometry.fullRect
        }
    }

    func remove(_ item: MediaItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        if selectedID == item.id { editor.cancelGesture() }
        items.remove(at: index)
        editor.forgetUndo(for: item)
        item.releaseAccess()
        if selectedID == item.id {
            selectedID = items.isEmpty ? nil : items[min(index, items.count - 1)].id
        }
    }

    func removeAll() {
        editor.cancelGesture()
        for item in items {
            editor.forgetUndo(for: item)
            item.releaseAccess()
        }
        items.removeAll()
        selectedID = nil
    }

    // MARK: Batch

    enum CropTransfer: String, CaseIterable, Identifiable {
        case aspect, relative, pixels
        var id: String { rawValue }
        var title: String {
            switch self {
            case .aspect: "Same Aspect Ratio, Centered"
            case .relative: "Same Relative Region"
            case .pixels: "Same Pixel Rectangle"
            }
        }
    }

    /// Applies the selected video's crop to every other video, adapting to each size.
    func applyCropToAll(_ mode: CropTransfer) {
        guard let source = selected, let sourceGeometry = source.geometry else { return }
        for item in readyItems where item.id != source.id {
            guard let geometry = item.geometry else { continue }
            switch mode {
            case .aspect:
                item.aspect = source.aspect.isFreeform ? .custom(sourceGeometry.displayAspect(of: source.crop), 1) : source.aspect
                item.crop = geometry.fitted(aspect: item.aspectValue ?? sourceGeometry.displayAspect(of: source.crop))
            case .relative:
                let sx = Double(geometry.bounds.width) / Double(sourceGeometry.bounds.width)
                let sy = Double(geometry.bounds.height) / Double(sourceGeometry.bounds.height)
                item.aspect = source.aspect == .original ? .original : .freeform
                item.crop = geometry.normalized(PixelRect(x: Int((Double(source.crop.x) * sx).rounded()), y: Int((Double(source.crop.y) * sy).rounded()),
                                                          width: Int((Double(source.crop.width) * sx).rounded()),
                                                          height: Int((Double(source.crop.height) * sy).rounded())))
            case .pixels:
                item.aspect = .freeform
                item.crop = geometry.normalized(source.crop)
            }
        }
    }

    #if DEBUG
    /// Development-only hook for visual verification without UI automation:
    /// `-debugCrop x,y,w,h -debugMode result -debugAspect 9:16`.
    private func applyDebugLaunchState(to item: MediaItem) {
        let defaults = UserDefaults.standard
        if let aspect = defaults.string(forKey: "debugAspect").flatMap(AspectRatioPreset.parse) { editor.setAspect(aspect) }
        if let values = defaults.string(forKey: "debugCrop")?.split(separator: ",").compactMap({ Int($0) }), values.count == 4 {
            editor.setCrop(PixelRect(x: values[0], y: values[1], width: values[2], height: values[3]))
        }
        if defaults.string(forKey: "debugMode") == "result" { editor.viewMode = .result }
        if defaults.bool(forKey: "debugExport") { isExportPresented = true }
    }
    #endif

    // MARK: Running exports

    private var runningExports: [UUID: () -> Void] = [:]
    var hasRunningExports: Bool { !runningExports.isEmpty }

    func registerExport(_ id: UUID, cancel: @escaping () -> Void) { runningExports[id] = cancel }
    func unregisterExport(_ id: UUID) { runningExports[id] = nil }
    func cancelAllExports() { runningExports.values.forEach { $0() } }

    func prepareForTermination() {
        editor.playback.detach()
    }
}

/// Small poster frames for the batch queue.
enum Thumbnailer {
    static let filmstripCount = 8

    static func filmstripFrame(_ index: Int, of info: MediaInfo) async -> CGImage? {
        let time = info.duration * (Double(index) + 0.5) / Double(filmstripCount)
        return await Task.detached(priority: .utility) {
            try? FrameGrabber.image(media: info, at: time, maxDimension: 160)
        }.value
    }

    static func thumbnail(for info: MediaInfo) async -> CGImage? {
        await Task.detached(priority: .utility) {
            try? FrameGrabber.image(media: info, at: min(1, info.duration / 3), maxDimension: 160)
        }.value
    }
}
