import AppKit
import ReframeCore
import SwiftUI

/// Batch export settings and progress.
@Observable
final class BatchExportModel {
    let workspace: Workspace
    var config: ExportConfiguration { didSet { if config.container != oldValue.container { config.reconcile(capabilities: .current) } } }
    var destination: URL
    var suffix = " (Cropped)"
    var isRunning = false
    var isFinished = false
    private var manager: BatchExportManager?
    private var task: Task<Void, Never>?

    init(workspace: Workspace) {
        self.workspace = workspace
        config = Preferences.defaultExportConfiguration()
        destination = Preferences.rememberedDestination()
    }

    var items: [MediaItem] { workspace.readyItems }
    var concurrency: Int { max(1, UserDefaults.standard.integer(forKey: Preferences.batchConcurrency)) }

    var summary: (done: Int, failed: Int, total: Int) {
        var done = 0, failed = 0
        for item in items {
            if case .finished? = item.batchState { done += 1 }
            if case .failed? = item.batchState { failed += 1 }
        }
        return (done, failed, items.count)
    }

    func chooseDestination() {
        let panel = NSOpenPanel()
        panel.title = "Choose Export Folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = destination
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated {
                self?.destination = url
                Preferences.remember(destination: url)
            }
        }
    }

    /// Output URL that never overwrites an existing file.
    private func uniqueURL(for item: MediaItem, taken: inout Set<String>) -> URL {
        let ext = config.container.fileExtension
        var name = item.baseName + suffix
        var n = 2
        while taken.contains(name.lowercased()) || FileManager.default.fileExists(atPath: destination.appendingPathComponent(name).appendingPathExtension(ext).path) {
            name = "\(item.baseName)\(suffix) \(n)"
            n += 1
        }
        // Most Mac disks treat "Clip" and "clip" as the same file.
        taken.insert(name.lowercased())
        return destination.appendingPathComponent(name).appendingPathExtension(ext)
    }

    func start() {
        var taken = Set<String>()
        var jobs: [BatchExportManager.Job] = []
        for item in items {
            guard let info = item.info else { continue }
            var c = config
            c.videoStreamIndex = item.videoStreamIndex
            jobs.append(.init(id: item.id, request: ExportRequest(media: info, crop: item.crop, configuration: c,
                                                                  destination: uniqueURL(for: item, taken: &taken))))
        }
        workspace.editor.playback.pause()
        let manager = BatchExportManager(concurrency: concurrency)
        self.manager = manager
        isRunning = true
        isFinished = false
        let destination = destination
        let exportID = UUID()
        Workspace.shared.registerExport(exportID) { manager.cancelAll() }
        task = Task { [weak self] in
            let accessing = destination.startAccessingSecurityScopedResource()
            defer {
                if accessing { destination.stopAccessingSecurityScopedResource() }
                Workspace.shared.unregisterExport(exportID)
            }
            await manager.run(jobs) { id, state in
                Task { @MainActor in Workspace.shared.items.first { $0.id == id }?.batchState = state }
            }
            try? await Task.sleep(for: .milliseconds(50)) // let the last state updates land
            self?.isRunning = false
            self?.isFinished = true
        }
    }

    func cancel() {
        manager?.cancelAll()
    }
}
