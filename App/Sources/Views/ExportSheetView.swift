import AppKit
import ReframeCore
import SwiftUI

struct ExportSheetView: View {
    @State private var model: ExportModel
    @Environment(\.dismiss) private var dismiss

    init(item: MediaItem) {
        _model = State(initialValue: ExportModel(item: item))
    }

    var body: some View {
        Group {
            switch model.phase {
            case .configuring:
                ExportSettingsForm(model: model, dismiss: dismiss.callAsFunction)
            case let .exporting(progress):
                ExportProgressView(fileName: model.outputURL.lastPathComponent, progress: progress,
                                   summary: (try? model.plan.get())?.summary) { model.cancel() }
            case let .finished(result):
                ExportFinishedView(result: result) { dismiss() }
            case let .failed(message):
                ExportFailedView(message: message, retry: { model.phase = .configuring }, done: { dismiss() })
            }
        }
        .frame(width: 560)
        .background(Color.consolePane)
        .interactiveDismissDisabled(model.isExporting)
        #if DEBUG
        .onAppear { if UserDefaults.standard.bool(forKey: "debugAutoExport") { model.start() } }
        #endif
    }
}

private struct ExportSettingsForm: View {
    @Bindable var model: ExportModel
    var dismiss: () -> Void
    @State private var showAdvanced = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("File Name", text: $model.fileName)
                    LabeledContent("Destination") {
                        HStack(spacing: Space.s) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: model.destination.path))
                                .resizable()
                                .frame(width: 16, height: 16)
                            Text(model.destination.lastPathComponent)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Button("Choose…") { model.chooseDestination() }
                        }
                    }
                }

                Section("Format") {
                    Picker("Container", selection: $model.config.container) {
                        ForEach(OutputContainer.allCases) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("Video Codec", selection: $model.config.codec) {
                        ForEach(model.availableCodecs) { codec in
                            Text("\(codec.displayName)  ·  \(model.encoderDetail(codec))").tag(codec)
                        }
                    }
                    Picker("Quality", selection: $model.config.quality) {
                        ForEach(ExportQuality.allCases) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("Performance", selection: $model.config.performance) {
                        ForEach(PerformanceMode.allCases) { Text($0.displayName).tag($0) }
                    }
                    Text(model.config.performance.explanation)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Section("Picture") {
                    Picker("Resolution", selection: $model.scale) {
                        Text("Native (\(model.item.crop.width) × \(model.item.crop.height))").tag(ScaleOption.native)
                        Text("75%").tag(ScaleOption.threeQuarters)
                        Text("50%").tag(ScaleOption.half)
                        Text("25%").tag(ScaleOption.quarter)
                        Text("Custom Width").tag(ScaleOption.custom)
                    }
                    if model.scale == .custom {
                        LabeledContent("Width") {
                            TextField("Width", value: $model.customWidth, format: .number.grouping(.never))
                                .labelsHidden()
                                .frame(width: 90)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    if model.scale != .native {
                        LabeledContent("Output Size", value: model.outputSize.description)
                    }
                    Picker("Frame Rate", selection: $model.frameRateChoice) {
                        Text("Original (\(Format.frameRate(model.item.stream?.frameRate ?? 30)))").tag(0.0)
                        ForEach([23.976, 24, 25, 29.97, 30, 50, 60], id: \.self) { Text(Format.frameRate($0)).tag($0) }
                    }
                }

                Section("Audio & Subtitles") {
                    if model.item.info?.audioStreams.isEmpty == false {
                        Picker("Audio", selection: $model.config.audio) {
                            ForEach(AudioPolicy.allCases) { Text($0.displayName).tag($0) }
                        }
                    } else {
                        LabeledContent("Audio", value: "None in source")
                    }
                    if model.config.container == .mkv, model.item.info?.subtitleStreams.isEmpty == false {
                        Toggle("Include Text Subtitles", isOn: $model.config.includeSubtitles)
                    }
                }

                Section(isExpanded: $showAdvanced) {
                    Picker("Hardware Encoding", selection: $model.config.hardwareEncoding) {
                        ForEach(HardwareEncodingPolicy.allCases) { Text($0.displayName).tag($0) }
                    }
                    Toggle("Custom Bitrate", isOn: $model.useCustomBitrate)
                    if model.useCustomBitrate {
                        LabeledContent("Average Bitrate") {
                            HStack {
                                Slider(value: $model.bitrate, in: 1...200, step: 1)
                                Text("\(Int(model.bitrate)) Mb/s").monospacedDigit().frame(width: 76, alignment: .trailing)
                            }
                        }
                    }
                    if model.item.stream?.isHDR == true {
                        Toggle("Include HDR Metadata", isOn: $model.config.preserveHDR)
                    }
                    if let stream = model.item.stream {
                        LabeledContent("Color", value: "\(stream.color.resolved(height: stream.storedSize.height).primariesName) · \(stream.color.transferName) · \(stream.bitDepth)-bit")
                    }
                } header: {
                    Text("Advanced")
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .frame(minHeight: 360, idealHeight: 480)

            Divider()
            planSummary
                .padding(.horizontal, Space.l)
                .padding(.top, Space.m)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: dismiss)
                    .keyboardShortcut(.cancelAction)
                Button("Export") { model.requestStart() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled((try? model.plan.get()) == nil)
            }
            .padding(Space.l)
        }
        .confirmationDialog("“\(model.outputURL.lastPathComponent)” already exists.", isPresented: $model.confirmReplace) {
            Button("Replace", role: .destructive) { model.start() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Replacing it overwrites the existing file.")
        }
    }

    /// Always-visible explanation of what the export will do.
    @ViewBuilder
    private var planSummary: some View {
        switch model.plan {
        case let .success(plan):
            VStack(alignment: .leading, spacing: Space.xs) {
                Label(plan.summary, systemImage: plan.decodeBackend.isHardwareAccelerated && plan.encoderIsHardware ? "bolt.fill" : "cpu")
                    .font(.body.weight(.medium))
                ForEach(plan.warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                ForEach(plan.audio.compactMap(\.explanation), id: \.self) { text in
                    Label(text, systemImage: "waveform")
                }
                ForEach(plan.notes, id: \.self) { note in
                    Label(note, systemImage: "info.circle")
                }
                Text("Cropping re-encodes the video; the result is visually faithful but not bit-for-bit lossless.")
                    .foregroundStyle(.tertiary)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        case let .failure(error):
            Label(error.localizedDescription, systemImage: "exclamationmark.triangle.fill")
                .font(.body)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct ExportProgressView: View {
    let fileName: String
    let progress: ExportProgress
    let summary: String?
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            HStack(spacing: Space.m) {
                Image(systemName: "film.stack")
                    .font(.title)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text("Exporting “\(fileName)”")
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let summary {
                        Text(summary).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            if progress.fraction >= 0 {
                ProgressView(value: progress.fraction)
            } else {
                ProgressView().progressViewStyle(.linear)
            }
            HStack {
                Text(statusText)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(Space.xl)
    }

    private var statusText: String {
        var parts: [String] = []
        if progress.fraction >= 0 { parts.append("\(Int((progress.fraction * 100).rounded(.down)))%") }
        if progress.framesPerSecond > 0 { parts.append("\(Int(progress.framesPerSecond)) fps") }
        if let remaining = Format.remaining(progress.estimatedRemaining) { parts.append(remaining) }
        return parts.isEmpty ? progress.phase : parts.joined(separator: " · ")
    }
}

private struct ExportFinishedView: View {
    let result: ExportResult
    let done: () -> Void

    var body: some View {
        VStack(spacing: Space.l) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 44))
                .foregroundStyle(.green)
                .symbolEffect(.bounce, options: .nonRepeating)
            VStack(spacing: Space.xs) {
                Text("Export Complete").font(.title3.weight(.semibold))
                Text(result.url.lastPathComponent).font(.body).foregroundStyle(.secondary)
                Text("\(result.outputSize.description) · \(result.encoderDescription) · \(result.duration.formatted(.number.precision(.fractionLength(1)))) s")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([result.url]) }
                Button("Open Video") { NSWorkspace.shared.open(result.url) }
                Spacer()
                Button("Done", action: done)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(Space.xl)
    }
}

private struct ExportFailedView: View {
    let message: String
    let retry: () -> Void
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            Label("Export Failed", systemImage: "exclamationmark.triangle.fill")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.red)
            Text(message)
                .font(.body)
                .textSelection(.enabled)
            HStack {
                Spacer()
                Button("Change Settings", action: retry)
                Button("Done", action: done).keyboardShortcut(.defaultAction)
            }
        }
        .padding(Space.xl)
    }
}
