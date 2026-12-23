import AppKit
import ReframeCore
import SwiftUI

enum ScaleOption: String, CaseIterable, Identifiable {
    case native, threeQuarters, half, quarter, custom
    var id: String { rawValue }
    var factor: Double? {
        switch self {
        case .native: 1
        case .threeQuarters: 0.75
        case .half: 0.5
        case .quarter: 0.25
        case .custom: nil
        }
    }
}

/// State for exporting one video.
@Observable
final class ExportModel {
    enum Phase {
        case configuring
        case exporting(ExportProgress)
        case finished(ExportResult)
        case failed(String)
    }

    let item: MediaItem
    var config: ExportConfiguration { didSet { if config.container != oldValue.container { reconcileCodec() } } }
    var fileName: String
    var destination: URL
    var scale: ScaleOption = .native
    var customWidth: Int
    var frameRateChoice: Double = 0
    var useCustomBitrate = false
    var bitrate: Double = 20
    var phase: Phase = .configuring
    var confirmReplace = false
    private var coordinator: ExportCoordinator?
    private var task: Task<Void, Never>?

    init(item: MediaItem) {
        self.item = item
        var config = Preferences.defaultExportConfiguration()
        config.videoStreamIndex = item.videoStreamIndex
        // Prefer an HDR-capable codec for HDR sources rather than silently reducing them.
        if item.stream?.isHDR == true && config.codec == .h264 && config.container.supportedCodecs.contains(.hevc) {
            config.codec = .hevc
        }
        self.config = config
        fileName = "\(item.baseName) (Cropped)"
        destination = Preferences.rememberedDestination()
        customWidth = item.crop.width
    }

    var capabilities: HardwareCapabilities { .current }

    var availableCodecs: [VideoCodec] {
        config.container.supportedCodecs.filter { capabilities.canEncode($0) }
    }

    func encoderDetail(_ codec: VideoCodec) -> String {
        guard let e = capabilities.encoders[codec] else { return "" }
        if e.hardware && config.hardwareEncoding == .automatic { return "Hardware" }
        return "Software"
    }

    private func reconcileCodec() {
        config.reconcile(capabilities: capabilities)
    }

    var outputSize: PixelSize {
        let crop = item.crop
        let width: Double
        if let factor = scale.factor { width = Double(crop.width) * factor } else { width = Double(max(16, customWidth)) }
        let height = width * Double(crop.height) / Double(crop.width)
        func even(_ v: Double) -> Int { max(16, Int(v.rounded()) / 2 * 2) }
        return PixelSize(width: even(width), height: even(height))
    }

    var outputURL: URL {
        let name = fileName.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        return destination.appendingPathComponent(name.isEmpty ? "Untitled" : name).appendingPathExtension(config.container.fileExtension)
    }

    var request: ExportRequest? {
        guard let info = item.info else { return nil }
        var c = config
        c.outputSize = scale == .native ? nil : outputSize
        c.frameRate = frameRateChoice > 0 ? frameRateChoice : nil
        c.bitrateMbps = useCustomBitrate ? bitrate : nil
        return ExportRequest(media: info, crop: item.crop, configuration: c, destination: outputURL)
    }

    var plan: Result<ExportPlan, Error> {
        guard let request else { return .failure(MediaEngineError.decoderFailed("No video")) }
        return Result { try ExportPipelineSelector.plan(for: request) }
    }

    var isExporting: Bool { if case .exporting = phase { true } else { false } }

    func chooseDestination() {
        let panel = NSOpenPanel()
        panel.title = "Choose Export Folder"
        panel.prompt = "Choose"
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

    func requestStart() {
        if FileManager.default.fileExists(atPath: outputURL.path) {
            confirmReplace = true
        } else {
            start()
        }
    }

    func start() {
        guard let request else { return }
        Workspace.shared.editor.playback.pause()
        let coordinator = ExportCoordinator()
        self.coordinator = coordinator
        phase = .exporting(ExportProgress(fraction: 0, framesProcessed: 0, framesPerSecond: 0, elapsed: 0, estimatedRemaining: nil, phase: "Preparing"))
        let destination = destination
        let exportID = UUID()
        Workspace.shared.registerExport(exportID) { coordinator.cancel() }
        task = Task { [weak self] in
            let accessing = destination.startAccessingSecurityScopedResource()
            defer {
                if accessing { destination.stopAccessingSecurityScopedResource() }
                Workspace.shared.unregisterExport(exportID)
            }
            do {
                let result = try await coordinator.export(request) { progress in
                    Task { @MainActor in
                        guard let self, case .exporting = self.phase else { return }
                        self.phase = .exporting(progress)
                    }
                }
                self?.phase = .finished(result)
            } catch MediaEngineError.cancelled {
                self?.phase = .configuring
            } catch {
                self?.phase = .failed(error.localizedDescription)
            }
        }
    }

    func cancel() {
        coordinator?.cancel()
        task?.cancel()
    }
}
