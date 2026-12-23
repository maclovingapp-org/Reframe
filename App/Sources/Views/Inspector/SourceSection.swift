import ReframeCore
import SwiftUI

/// What the source file contains, and a picker when it has several video tracks.
struct SourceSection: View {
    let editor: EditorModel
    let item: MediaItem

    var body: some View {
        if let info = item.info, let stream = item.stream {
            InspectorSection(title: "Source") {
                if info.videoStreams.count > 1 {
                    Picker("Video Track", selection: Binding(get: { item.videoStreamIndex ?? stream.index }, set: editor.selectVideoStream)) {
                        ForEach(info.videoStreams.enumerated(), id: \.element.id) { offset, track in
                            Text("Track \(offset + 1): \(track.codecLongName) \(track.displaySize.description)").tag(track.index)
                        }
                    }
                    .labelsHidden()
                }
                DetailRow(label: "Format", value: info.formatDisplayName)
                DetailRow(label: "Codec", value: stream.codecLongName)
                DetailRow(label: "Resolution", value: stream.displaySize.description)
                if stream.orientation.rotation != .none {
                    DetailRow(label: "Rotation", value: "\(stream.orientation.rotation.rawValue)°")
                }
                DetailRow(label: "Frame Rate", value: Format.frameRate(stream.frameRate) + (stream.isVariableFrameRate ? " (variable)" : ""))
                DetailRow(label: "Color", value: colorSummary(stream))
                DetailRow(label: "Duration", value: Format.duration(info.duration))
                if !info.audioStreams.isEmpty {
                    DetailRow(label: "Audio", value: info.audioStreams.count == 1 ? info.audioStreams[0].summary : "\(info.audioStreams.count) tracks")
                }
                if !info.subtitleStreams.isEmpty {
                    DetailRow(label: "Subtitles", value: info.subtitleStreams.count == 1 ? "1 track" : "\(info.subtitleStreams.count) tracks")
                }
                if let engine = editor.playback.engine {
                    DetailRow(label: "Decoding", value: engine.backend.isHardwareAccelerated ? "Hardware" : "Software")
                }
            }
        }
    }

    private func colorSummary(_ stream: VideoStreamInfo) -> String {
        var parts = ["\(stream.bitDepth)-bit", stream.chroma.rawValue]
        if stream.color.isPQ {
            parts.append("HDR10")
        } else if stream.color.isHLG {
            parts.append("HLG")
        } else if stream.hasDolbyVision {
            parts.append("Dolby Vision")
        } else {
            parts.append("SDR")
        }
        if stream.color.primaries == 9 { parts.append("Rec. 2020") }
        return parts.joined(separator: " · ")
    }
}
