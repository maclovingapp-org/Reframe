import ReframeCore
import SwiftUI

/// Settings: a category sidebar with search, a compact page title, and grouped native controls in the
/// console's colours. The window keeps its real traffic lights and a fixed size, so switching
/// pages never makes it jump.
struct SettingsView: View {
    @State private var category: SettingsCategory
    @State private var query = ""
    @State private var highlighted: String?
    @FocusState private var searchFocused: Bool

    init(category: SettingsCategory = .general) {
        _category = State(initialValue: category)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 208)
                .background(Color.consoleBar)
            Rectangle().fill(Color.consoleGap).frame(width: Metrics.paneGap)
            page
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.consolePane)
        }
        .ignoresSafeArea()
        .frame(width: 720, height: 500)
        .background(Color.consoleBar)
        .preferredColorScheme(.dark)
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .background {
            // ⌘F focuses search, as in other Mac settings windows.
            Button("Find") { searchFocused = true }
                .keyboardShortcut("f")
                .hidden()
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsSearchField(text: $query, focus: $searchFocused) { openFirstResult() }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if query.trimmingCharacters(in: .whitespaces).isEmpty {
                        ForEach(SettingsCategory.allCases) { item in categoryRow(item) }
                    } else if results.isEmpty {
                        Text("No settings match \u{201C}\(query)\u{201D}.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.top, 4)
                    } else {
                        ForEach(results) { result in resultRow(result) }
                    }
                }
            }
            .scrollIndicators(.automatic)
        }
        .padding(.top, Metrics.settingsTopInset)
        .padding(.horizontal, Metrics.sidebarInset)
        .padding(.bottom, Metrics.sidebarInset)
    }

    private func categoryRow(_ item: SettingsCategory) -> some View {
        Button { category = item; highlighted = nil } label: {
            SidebarRowLabel(title: item.title, symbol: item.symbol, isSelected: item == category) { EmptyView() }
        }
        .buttonStyle(.plain)
        .modifier(SidebarRowBackground(isSelected: item == category))
        .accessibilityAddTraits(item == category ? .isSelected : [])
    }

    private func resultRow(_ result: SettingsSearchEntry) -> some View {
        Button { open(result) } label: {
            SidebarRowLabel(title: result.title, symbol: result.category.symbol) {
                Text(result.category.title).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .modifier(SidebarRowBackground(isSelected: false))
    }

    private var results: [SettingsSearchEntry] {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return [] }
        return SettingsSearchEntry.all.filter { entry in
            ([entry.title, entry.category.title] + entry.keywords).contains { $0.localizedStandardContains(text) }
        }
    }

    private func open(_ result: SettingsSearchEntry) {
        category = result.category
        highlighted = result.title
        query = ""
    }

    private func openFirstResult() {
        if let first = results.first { open(first) }
    }

    // MARK: Page

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(category.title)
                    .font(.title3.weight(.semibold))
                    .padding(.top, 2)
                switch category {
                case .general: GeneralSettings(highlighted: highlighted)
                case .export: ExportSettings(highlighted: highlighted)
                case .performance: PerformanceSettings(highlighted: highlighted)
                case .acknowledgements: AcknowledgementsSettings()
                }
            }
            .frame(maxWidth: 460, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.top, Metrics.settingsTopInset - 4)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.automatic)
    }
}

// MARK: - Categories and search index

enum SettingsCategory: String, CaseIterable, Identifiable {
    case general, export, performance, acknowledgements
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .export: "Export"
        case .performance: "Performance"
        case .acknowledgements: "Acknowledgements"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .export: "square.and.arrow.up"
        case .performance: "gauge.with.dots.needle.67percent"
        case .acknowledgements: "doc.text"
        }
    }
}

struct SettingsSearchEntry: Identifiable {
    let title: String
    let category: SettingsCategory
    let keywords: [String]
    var id: String { title }

    static let all: [SettingsSearchEntry] = [
        .init(title: "Default Crop Mode", category: .general, keywords: ["ratio", "aspect", "freeform", "square", "vertical", "crop"]),
        .init(title: "Default Grid", category: .general, keywords: ["grid", "thirds", "golden", "overlay"]),
        .init(title: "Remember Export Folder", category: .general, keywords: ["destination", "folder", "save", "location"]),
        .init(title: "Format", category: .export, keywords: ["container", "mp4", "mov", "mkv"]),
        .init(title: "Video Codec", category: .export, keywords: ["codec", "h.264", "hevc", "prores", "av1", "vp9"]),
        .init(title: "Quality", category: .export, keywords: ["quality", "size", "smaller", "balanced"]),
        .init(title: "Export Speed", category: .export, keywords: ["performance", "fastest", "speed"]),
        .init(title: "Keep Audio", category: .export, keywords: ["audio", "sound", "tracks"]),
        .init(title: "Hardware Decoding", category: .performance, keywords: ["hardware", "acceleration", "gpu", "decode"]),
        .init(title: "Hardware Encoding", category: .performance, keywords: ["hardware", "encode", "videotoolbox"]),
        .init(title: "Batch Exports at Once", category: .performance, keywords: ["batch", "concurrency", "parallel"]),
        .init(title: "FFmpeg Licences", category: .acknowledgements, keywords: ["licence", "license", "lgpl", "ffmpeg", "open source"]),
    ]
}

/// Search field below the traffic lights: magnifier, clear button, Return opens the first result.
private struct SettingsSearchField: View {
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    var onSubmit: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search", text: $text)
                .textFieldStyle(.plain)
                .focused(focus)
                .onSubmit(onSubmit)
                .onExitCommand { text = "" }
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .font(.body)
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(Color.controlFill, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Search settings")
    }
}

// MARK: - Grouped form building blocks

/// A content-sized group of rows on a rounded card, with inset separators between rows.
private struct SettingsGroup<Content: View>: View {
    var footer: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                        if index > 0 { Divider().padding(.leading, 12) }
                        row
                    }
                }
            }
            .background(Color.consoleRow, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.hairline.opacity(0.6), lineWidth: 0.5))
            if let footer {
                Text(footer)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
            }
        }
    }
}

/// One setting: label leading, control trailing, 36 pt minimum row.
private struct SettingsRow<Control: View>: View {
    let title: String
    var highlighted: String? = nil
    @ViewBuilder var control: Control

    var body: some View {
        HStack(spacing: 12) {
            Text(title).font(.body)
            Spacer(minLength: 12)
            control
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 36)
        .background(highlighted == title ? Color.accentColor.opacity(0.12) : .clear)
    }
}

// MARK: - Pages

private struct GeneralSettings: View {
    let highlighted: String?
    @AppStorage(Preferences.defaultAspect) private var defaultAspect = DefaultAspect.freeform.rawValue
    @AppStorage(Preferences.defaultGrid) private var defaultGrid = GridStyle.thirds.rawValue
    @AppStorage(Preferences.rememberDestination) private var rememberDestination = true

    var body: some View {
        SettingsGroup {
            SettingsRow(title: "Default Crop Mode", highlighted: highlighted) {
                Picker("Default Crop Mode", selection: $defaultAspect) {
                    ForEach(DefaultAspect.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .labelsHidden().fixedSize()
            }
            SettingsRow(title: "Default Grid", highlighted: highlighted) {
                Picker("Default Grid", selection: $defaultGrid) {
                    ForEach(GridStyle.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .labelsHidden().fixedSize()
            }
        }
        SettingsGroup(footer: "When this is off, exports go to Movies.") {
            SettingsRow(title: "Remember Export Folder", highlighted: highlighted) {
                Toggle("Remember Export Folder", isOn: $rememberDestination).labelsHidden().toggleStyle(.switch)
            }
        }
    }
}

private struct ExportSettings: View {
    let highlighted: String?
    @AppStorage(Preferences.defaultContainer) private var container = OutputContainer.mp4.rawValue
    @AppStorage(Preferences.defaultCodec) private var codec = VideoCodec.h264.rawValue
    @AppStorage(Preferences.defaultQuality) private var quality = ExportQuality.high.rawValue
    @AppStorage(Preferences.defaultPerformance) private var performance = PerformanceMode.auto.rawValue
    @AppStorage(Preferences.preserveAudio) private var preserveAudio = true

    private var codecs: [VideoCodec] {
        (OutputContainer(rawValue: container) ?? .mp4).supportedCodecs.filter { HardwareCapabilities.current.canEncode($0) }
    }

    var body: some View {
        SettingsGroup(footer: "These are the starting values. Each export can still change them.") {
            SettingsRow(title: "Format", highlighted: highlighted) {
                Picker("Format", selection: $container) {
                    ForEach(OutputContainer.allCases) { Text($0.displayName).tag($0.rawValue) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .onChange(of: container) {
                    if !codecs.map(\.rawValue).contains(codec) { codec = codecs.first?.rawValue ?? VideoCodec.h264.rawValue }
                }
            }
            SettingsRow(title: "Video Codec", highlighted: highlighted) {
                Picker("Video Codec", selection: $codec) {
                    ForEach(codecs) { Text($0.displayName).tag($0.rawValue) }
                }
                .labelsHidden().fixedSize()
            }
            SettingsRow(title: "Quality", highlighted: highlighted) {
                Picker("Quality", selection: $quality) {
                    ForEach(ExportQuality.allCases) { Text($0.displayName).tag($0.rawValue) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            SettingsRow(title: "Export Speed", highlighted: highlighted) {
                Picker("Export Speed", selection: $performance) {
                    ForEach(PerformanceMode.allCases) { Text($0.displayName).tag($0.rawValue) }
                }
                .labelsHidden().fixedSize()
            }
            SettingsRow(title: "Keep Audio", highlighted: highlighted) {
                Toggle("Keep Audio", isOn: $preserveAudio).labelsHidden().toggleStyle(.switch)
            }
        }
    }
}

private struct PerformanceSettings: View {
    let highlighted: String?
    @AppStorage(Preferences.hardwareDecoding) private var hardwareDecoding = true
    @AppStorage(Preferences.hardwareEncoding) private var hardwareEncoding = true
    @AppStorage(Preferences.batchConcurrency) private var concurrency = 1
    @State private var showDetails = false
    private let caps = HardwareCapabilities.current

    var body: some View {
        SettingsGroup(footer: "Running one export at a time keeps the media engine and memory free for the rest of your Mac.") {
            SettingsRow(title: "Hardware Decoding", highlighted: highlighted) {
                Toggle("Hardware Decoding", isOn: $hardwareDecoding).labelsHidden().toggleStyle(.switch)
            }
            SettingsRow(title: "Hardware Encoding", highlighted: highlighted) {
                Toggle("Hardware Encoding", isOn: $hardwareEncoding).labelsHidden().toggleStyle(.switch)
            }
            SettingsRow(title: "Batch Exports at Once", highlighted: highlighted) {
                Stepper(value: $concurrency, in: 1...3) {
                    Text("\(concurrency)").monospacedDigit()
                }
                .fixedSize()
            }
        }
        SettingsGroup {
            DisclosureGroup(isExpanded: $showDetails) {
                VStack(alignment: .leading, spacing: 6) {
                    DetailRow(label: "Decoding", value: caps.hardwareDecode.values.contains(true) ? "Hardware accelerated" : "Software")
                    DetailRow(label: "Encoding", value: caps.encoders.values.contains { $0.hardware } ? "Hardware accelerated" : "Software")
                    DetailRow(label: "Processing", value: caps.metalDeviceName.map { "Metal GPU (\($0))" } ?? "Native CPU fallback")
                    Divider()
                    ForEach(["H.264", "HEVC", "Apple ProRes", "AV1", "VP9"], id: \.self) { name in
                        DetailRow(label: "\(name) decode", value: caps.hardwareDecode[name] == true ? "Hardware" : "Software")
                    }
                    ForEach(VideoCodec.allCases) { codec in
                        if let e = caps.encoders[codec] {
                            DetailRow(label: "\(codec.displayName) encode",
                                         value: e.hardware ? "Hardware" : (e.software ? "Software (\(e.encoderName))" : "Unavailable"))
                        }
                    }
                }
                .padding(.top, 8)
            } label: {
                Text("What This Mac Supports").font(.body)
            }
            .padding(12)
        }
    }
}

/// Licences for the bundled media libraries. The app's name, version and links are in the shared
/// Macloving About window (Reframe › About Reframe), so this page doesn't repeat them.
private struct AcknowledgementsSettings: View {
    var body: some View {
        SettingsGroup {
            VStack(alignment: .leading, spacing: 10) {
                Text("Reframe uses FFmpeg 8.1 under the LGPL v2.1 (dynamically linked), with dav1d, libvpx, SVT-AV1, libtheora and libogg under BSD licences. All processing happens on this Mac.")
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Show Licences") {
                    if let url = Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt") { NSWorkspace.shared.open(url) }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
