import ReframeCore
import SwiftUI

/// Settings and progress for exporting every open video.
struct BatchExportSheet: View {
    @State private var model: BatchExportModel
    @Environment(\.dismiss) private var dismiss

    init(workspace: Workspace) {
        _model = State(initialValue: BatchExportModel(workspace: workspace))
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    LabeledContent("Destination") {
                        HStack {
                            Text(model.destination.lastPathComponent).lineLimit(1)
                            Button("Choose…") { model.chooseDestination() }.disabled(model.isRunning)
                        }
                    }
                    TextField("Name Suffix", text: $model.suffix).disabled(model.isRunning)
                }
                Section("Format") {
                    Picker("Container", selection: $model.config.container) {
                        ForEach(OutputContainer.allCases) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("Video Codec", selection: $model.config.codec) {
                        ForEach(model.config.container.supportedCodecs.filter { HardwareCapabilities.current.canEncode($0) }) {
                            Text($0.displayName).tag($0)
                        }
                    }
                    Picker("Quality", selection: $model.config.quality) {
                        ForEach(ExportQuality.allCases) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("Performance", selection: $model.config.performance) {
                        ForEach(PerformanceMode.allCases) { Text($0.displayName).tag($0) }
                    }
                    Picker("Audio", selection: $model.config.audio) {
                        ForEach(AudioPolicy.allCases) { Text($0.displayName).tag($0) }
                    }
                }
                .disabled(model.isRunning)
                Section("Queue, \(model.concurrency) at a time") {
                    ForEach(model.items) { item in
                        BatchRow(item: item, outputFormat: "\(model.config.container.displayName) \(model.config.codec.displayName)")
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .frame(minHeight: 420, idealHeight: 540)
            Divider()
            HStack {
                if model.isRunning || model.isFinished {
                    let s = model.summary
                    Text("\(s.done) of \(s.total) exported\(s.failed > 0 ? " · \(s.failed) failed" : "")")
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if model.isRunning {
                    Button("Cancel All", role: .cancel) { model.cancel() }
                } else {
                    Button(model.isFinished ? "Done" : "Cancel", role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    if model.isFinished {
                        Button("Show in Finder") { NSWorkspace.shared.open(model.destination) }
                    } else {
                        Button("Export \(model.items.count) Videos") { model.start() }
                            .keyboardShortcut(.defaultAction)
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            .padding(Space.l)
            .background(Color.consoleBar)
        }
        .frame(width: 600)
        .background(Color.consolePane)
        .interactiveDismissDisabled(model.isRunning)
        .onAppear { model.items.forEach { $0.batchState = nil } }
    }
}
