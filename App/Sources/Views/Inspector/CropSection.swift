import ReframeCore
import SwiftUI

/// Freeform or fixed ratio, the ratio buttons, and a field for any other ratio.
struct CropSection: View {
    let editor: EditorModel
    let item: MediaItem
    @State private var customRatio = ""
    @State private var isInvalid = false

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 4)
    private var isFreeform: Bool { item.aspect.isFreeform }

    private var presets: [AspectRatioPreset] {
        var presets = [AspectRatioPreset.original] + AspectRatioPreset.fixedPresets
        if case .custom = item.aspect { presets.append(item.aspect) }
        return presets
    }

    var body: some View {
        InspectorSection(title: "Crop", detail: item.aspect.title) {
            HStack(spacing: 0) {
                Button("Freeform", action: useFreeform)
                    .buttonStyle(ConsoleButtonStyle(isOn: isFreeform, isGrouped: true, fillsWidth: true))
                    .accessibilityAddTraits(isFreeform ? .isSelected : [])
                Button("Fixed Ratio", action: useFixedRatio)
                    .buttonStyle(ConsoleButtonStyle(isOn: !isFreeform, isGrouped: true, fillsWidth: true))
                    .accessibilityAddTraits(isFreeform ? [] : .isSelected)
            }
            .background(Color.controlFill, in: .rect(cornerRadius: Metrics.controlRadius))
            if !isFreeform {
                LazyVGrid(columns: columns, spacing: 4) {
                    ForEach(presets) { preset in
                        Button { editor.setAspect(preset) } label: {
                            Text(preset.title).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                        }
                        .buttonStyle(ConsoleButtonStyle(isOn: item.aspect == preset, minWidth: 0, fillsWidth: true))
                        .accessibilityAddTraits(item.aspect == preset ? .isSelected : [])
                    }
                }
                HStack(spacing: 4) {
                    TextField("Custom ratio", text: $customRatio, prompt: Text("Custom, e.g. 7:5"))
                        .textFieldStyle(.plain)
                        .foregroundStyle(Color.displayText)
                        .padding(.horizontal, 8)
                        .frame(height: Metrics.controlHeight)
                        .background(Color.displayFill, in: .rect(cornerRadius: Metrics.controlRadius))
                        .onSubmit(applyCustomRatio)
                        .onChange(of: customRatio) { isInvalid = false }
                        .help("Enter any ratio such as 7:5, 10:16 or 2.35:1")
                    Button("Apply", action: applyCustomRatio)
                        .buttonStyle(ConsoleButtonStyle())
                        .disabled(customRatio.isEmpty)
                }
                if isInvalid {
                    Label("Enter a ratio like 7:5 or 2.35:1.", systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(Color.alertRed)
                }
            }
        }
    }

    private func useFreeform() { editor.setAspect(.freeform) }

    private func useFixedRatio() {
        if isFreeform { editor.setAspect(.original) }
    }

    private func applyCustomRatio() {
        guard let preset = AspectRatioPreset.parse(customRatio) else {
            isInvalid = true
            return
        }
        editor.setAspect(preset)
        customRatio = ""
    }
}
