import AppKit
import ReframeCore
import SwiftUI

/// User defaults keys and typed accessors. Views use `@AppStorage` with these keys.
enum Preferences {
    static let defaultAspect = "defaultAspect"
    static let defaultGrid = "defaultGrid"
    static let rememberDestination = "rememberDestination"
    static let destinationBookmark = "destinationBookmark"
    static let defaultContainer = "defaultContainer"
    static let defaultCodec = "defaultCodec"
    static let defaultQuality = "defaultQuality"
    static let defaultPerformance = "defaultPerformance"
    static let preserveAudio = "preserveAudio"
    static let hardwareDecoding = "hardwareDecoding"
    static let hardwareEncoding = "hardwareEncoding"
    static let batchConcurrency = "batchConcurrency"
    static let inspectorVisible = "inspectorVisible"
    static let sidebarVisible = "sidebarVisible"
    static let timelineVisible = "timelineVisible"

    static func register() {
        UserDefaults.standard.register(defaults: [
            defaultAspect: DefaultAspect.freeform.rawValue,
            defaultGrid: GridStyle.thirds.rawValue,
            rememberDestination: true,
            defaultContainer: OutputContainer.mp4.rawValue,
            defaultCodec: VideoCodec.h264.rawValue,
            defaultQuality: ExportQuality.high.rawValue,
            defaultPerformance: PerformanceMode.auto.rawValue,
            preserveAudio: true,
            hardwareDecoding: true,
            hardwareEncoding: true,
            batchConcurrency: 1,
            inspectorVisible: true,
            sidebarVisible: true,
            timelineVisible: true,
        ])
    }

    static var defaults: UserDefaults { .standard }

    /// Export settings seeded from Settings › Export.
    static func defaultExportConfiguration() -> ExportConfiguration {
        var config = ExportConfiguration(
            container: OutputContainer(rawValue: defaults.string(forKey: defaultContainer) ?? "") ?? .mp4,
            codec: VideoCodec(rawValue: defaults.string(forKey: defaultCodec) ?? "") ?? .h264,
            quality: ExportQuality(rawValue: defaults.string(forKey: defaultQuality) ?? "") ?? .high,
            performance: PerformanceMode(rawValue: defaults.string(forKey: defaultPerformance) ?? "") ?? .auto)
        config.audio = defaults.bool(forKey: preserveAudio) ? .allTracks : .none
        config.hardwareEncoding = defaults.bool(forKey: hardwareEncoding) ? .automatic : .softwareOnly
        config.preferHardwareDecoding = defaults.bool(forKey: hardwareDecoding)
        config.reconcile(capabilities: .current)
        return config
    }

    /// The real ~/Movies folder (the sandbox entitlement grants access to it).
    static var moviesFolder: URL {
        if let pw = getpwuid(getuid()), let home = pw.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: home)).appendingPathComponent("Movies", isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies", isDirectory: true)
    }

    /// The remembered export folder (security-scoped bookmark), or ~/Movies.
    static func rememberedDestination() -> URL {
        guard defaults.bool(forKey: rememberDestination), let data = defaults.data(forKey: destinationBookmark) else { return moviesFolder }
        var stale = false
        if let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale) {
            if stale { remember(destination: url) }
            return url
        }
        return moviesFolder
    }

    static func remember(destination url: URL) {
        guard defaults.bool(forKey: rememberDestination) else { return }
        if let data = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            defaults.set(data, forKey: destinationBookmark)
        }
    }
}

enum GridStyle: String, CaseIterable, Identifiable {
    case none, thirds, golden, crosshair
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: "No Grid"
        case .thirds: "Rule of Thirds"
        case .golden: "Golden Ratio"
        case .crosshair: "Center Crosshair"
        }
    }
    var symbol: String {
        switch self {
        case .none: "square"
        case .thirds: "squareshape.split.3x3"
        case .golden: "rectangle.split.3x1"
        case .crosshair: "plus.square"
        }
    }
}

/// Crop mode applied to newly opened videos.
enum DefaultAspect: String, CaseIterable, Identifiable {
    case freeform, original, square, widescreen, vertical
    var id: String { rawValue }
    var title: String {
        switch self {
        case .freeform: "Freeform"
        case .original: "Original"
        case .square: "Square (1:1)"
        case .widescreen: "Widescreen (16:9)"
        case .vertical: "Vertical (9:16)"
        }
    }
    var preset: AspectRatioPreset {
        switch self {
        case .freeform: .freeform
        case .original: .original
        case .square: .ratio(1, 1)
        case .widescreen: .ratio(16, 9)
        case .vertical: .ratio(9, 16)
        }
    }
}
