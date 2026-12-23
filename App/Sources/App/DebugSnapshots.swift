#if DEBUG
import AppKit
import MaclovingOnboarding
import ReframeCore
import SwiftUI

/// Debug-only screenshot runs. Launch the Debug app hidden (`open -g -j … --args …`) with:
///   -ReframeOnboardingSnapshots <dir>   every onboarding page, light and dark, as <n>-light.png / <n>-dark.png
///   -ReframeListingSnapshots <dir>      the main window with the videos in -ReframeSampleVideos
///   -ReframeSampleVideos <a,b,…>        comma-separated video paths the app can read (its container)
///   -ReframeWindowSnapshots <dir>       the main window (empty, one video, several, minimum and large sizes, panes
///                                       hidden), both export sheets and every Settings page
/// Everything renders in offscreen windows; the app never activates or takes focus. Then it quits.
@MainActor
enum DebugSnapshots {
    static var isActive: Bool {
        let defaults = UserDefaults.standard
        return defaults.string(forKey: "ReframeOnboardingSnapshots") != nil
            || defaults.string(forKey: "ReframeListingSnapshots") != nil
            || defaults.string(forKey: "ReframeWindowSnapshots") != nil
    }

    /// A still frame shown in place of the live video layer, which offscreen renders can't capture.
    static var stillFrameLayer: CALayer?

    static func runIfRequested() {
        guard isActive else { return }
        let defaults = UserDefaults.standard
        // Close (not just hide) the real window: a second live MainWindowView would answer the
        // offscreen one's undo checkpoint notifications in an endless loop.
        for window in NSApp.windows { window.close() }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            if let path = defaults.string(forKey: "ReframeOnboardingSnapshots") {
                await renderOnboarding(to: URL(fileURLWithPath: path))
            }
            if let path = defaults.string(forKey: "ReframeWindowSnapshots") {
                let videos = (defaults.string(forKey: "ReframeSampleVideos") ?? "")
                    .split(separator: ",").map { URL(fileURLWithPath: String($0)) }
                await renderWindows(videos: videos, to: URL(fileURLWithPath: path))
            }
            if let path = defaults.string(forKey: "ReframeListingSnapshots") {
                let videos = (defaults.string(forKey: "ReframeSampleVideos") ?? "")
                    .split(separator: ",").map { URL(fileURLWithPath: String($0)) }
                await renderListing(videos: videos, to: URL(fileURLWithPath: path))
            }
            NSApp.terminate(nil)
        }
    }

    // MARK: Onboarding

    static func renderOnboarding(to directory: URL) async {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let pages = reframeOnboardingPages()
        for index in pages.indices {
            for (label, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let window = KeyLookingWindow(
                    contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: CGSize(width: 600, height: 500)),
                    styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
                window.isReleasedWhenClosed = false
                window.standardWindowButton(.miniaturizeButton)?.isHidden = true
                window.standardWindowButton(.zoomButton)?.isHidden = true
                window.appearance = NSAppearance(named: appearance)
                let flow = OnboardingFlow(pages: pages, startAt: index)
                window.contentView = NSHostingView(rootView: MaclovingOnboardingView(flow: flow))
                window.orderFrontRegardless()
                // Long enough for the live illustration to finish its entrance.
                try? await Task.sleep(for: .milliseconds(1800))
                capture(window, to: directory.appendingPathComponent("\(index + 1)-\(label).png"))
                close(window)
            }
        }
    }

    // MARK: Listing

    static func renderListing(videos: [URL], to directory: URL) async {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let workspace = Workspace.shared
        workspace.importFiles(videos)
        for _ in 0..<100 where workspace.items.contains(where: { $0.state == .loading }) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let first = workspace.items.first, first.state == .ready else { return }
        let size = CGSize(width: 1440, height: 900)
        let editor = workspace.editor

        // 1. One video, a 9:16 crop for a phone, Edit view.
        workspace.selectedID = first.id
        try? await Task.sleep(for: .milliseconds(500))
        editor.setAspect(.ratio(9, 16))
        if let geometry = editor.geometry {
            var rect = editor.crop
            rect.x = min(max(0, Int(Double(geometry.bounds.width) * 0.56) - rect.width / 2), geometry.bounds.width - rect.width) & ~1
            editor.setCrop(rect)
        }
        editor.viewMode = .edit
        await renderMain("1-crop-portrait", item: first, size: size, to: directory)

        // 2. A second video with a square crop. (Result view isn't rendered: its clipped video
        // layer doesn't draw offscreen.)
        if workspace.items.count > 1, let second = workspace.items.dropFirst().first {
            workspace.selectedID = second.id
            try? await Task.sleep(for: .milliseconds(500))
            editor.setAspect(.ratio(1, 1))
            editor.viewMode = .edit
            await renderMain("2-crop-square", item: second, size: size, to: directory)
        }
    }

    private static func renderMain(_ name: String, item: MediaItem, size: CGSize, to directory: URL) async {
        if let info = item.info, let image = try? FrameGrabber.image(media: info, at: min(2, info.duration / 2), maxDimension: 3840) {
            let layer = CALayer()
            layer.contents = image
            layer.contentsGravity = .resize
            stillFrameLayer = layer
        }
        await render(name, size: size, to: directory, settle: 2000) { AnyView(MainWindowView().environment(Workspace.shared)) }
        stillFrameLayer = nil
    }

    // MARK: Whole window and Settings

    static func renderWindows(videos: [URL], to directory: URL) async {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let workspace = Workspace.shared, editor = workspace.editor, defaults = UserDefaults.standard
        let standard = CGSize(width: 1360, height: 880), minimum = CGSize(width: 1000, height: 680)
        let main = { AnyView(MainWindowView().environment(workspace)) }
        // Put the pane settings back afterwards: the Debug app shares them with the installed one.
        let panes = [Preferences.inspectorVisible, Preferences.sidebarVisible, Preferences.timelineVisible]
        let saved = panes.map { defaults.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[$0] }
        panes.forEach { defaults.removeObject(forKey: $0) }
        defer { for (key, value) in zip(panes, saved) { defaults.set(value, forKey: key) } }

        await render("1-empty", size: standard, to: directory, view: main)

        workspace.importFiles(Array(videos.prefix(1)))
        await waitForVideos()
        guard let first = workspace.items.first, first.state == .ready else { return }
        editor.setAspect(.ratio(9, 16))
        setStillFrame(for: first)
        await render("2-one-video", size: standard, to: directory, view: main)

        workspace.importFiles(videos)
        await waitForVideos()
        for (index, item) in workspace.items.enumerated().dropFirst() {
            workspace.selectedID = item.id
            editor.setAspect(index == 1 ? .ratio(1, 1) : .ratio(2.39, 1))
        }
        workspace.selectedID = first.id
        editor.playback.isLooping = true
        try? await Task.sleep(for: .milliseconds(600))
        editor.playback.seek(to: editor.playback.durationSeconds * 0.4, accurate: true)
        await render("3-several", size: standard, to: directory, view: main)
        await render("4-minimum", size: minimum, to: directory, view: main)
        await render("5-large", size: CGSize(width: 2200, height: 1300), to: directory, view: main)
        editor.setAspect(.freeform)
        await render("6-freeform", size: standard, to: directory, view: main)
        defaults.set(false, forKey: Preferences.inspectorVisible)
        defaults.set(false, forKey: Preferences.sidebarVisible)
        await render("7-panes-hidden", size: minimum, to: directory, view: main)
        await render("8-export", size: CGSize(width: 560, height: 640), to: directory) { AnyView(ExportSheetView(item: first)) }
        await render("9-batch", size: CGSize(width: 600, height: 620), to: directory) { AnyView(BatchExportSheet(workspace: workspace)) }
        stillFrameLayer = nil

        for category in SettingsCategory.allCases {
            await render("settings-\(category.rawValue)", size: CGSize(width: 720, height: 500), to: directory) {
                AnyView(SettingsView(category: category).environment(workspace))
            }
        }
    }

    /// Waits for imports and their timeline frames.
    private static func waitForVideos() async {
        for _ in 0..<150 where Workspace.shared.items.contains(where: { $0.state == .loading || $0.filmstrip.count < Thumbnailer.filmstripCount }) {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private static func setStillFrame(for item: MediaItem) {
        guard let info = item.info, let image = try? FrameGrabber.image(media: info, at: min(2, info.duration / 2), maxDimension: 3840) else { return }
        let layer = CALayer()
        layer.contents = image
        layer.contentsGravity = .resize
        stillFrameLayer = layer
    }

    /// Renders a view in a titled, full-size-content window with real traffic lights.
    private static func render(_ name: String, size: CGSize, to directory: URL, settle: Int = 700, view: () -> AnyView) async {
        let window = KeyLookingWindow(
            contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view().frame(width: size.width, height: size.height))
        window.orderFrontRegardless()
        try? await Task.sleep(for: .milliseconds(settle))
        capture(window, to: directory.appendingPathComponent("\(name).png"))
        close(window)
    }

    // MARK: Helpers

    /// Draws its controls as if it were key, so offscreen renders show real accent colours without
    /// activating the app.
    private final class KeyLookingWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
    }

    private static func capture(_ window: NSWindow, to url: URL) {
        guard let frame = window.contentView?.superview else { return }
        frame.layoutSubtreeIfNeeded()
        guard let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return }
        frame.cacheDisplay(in: frame.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    private static func close(_ window: NSWindow) {
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }
}
#endif
