import SwiftUI

struct ComposerDictationRecordingBar: View {
    let reading: VoiceMeterReading
    let canSend: Bool
    let cancel: () -> Void
    let stop: () -> Void
    let send: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: cancel) {
                ComposerControlLabel(icon: .x)
            }
            .buttonStyle(.dockHover)
            .help("Cancel dictation")
            .accessibilityLabel("Cancel dictation")

            Text("Dictate into draft").dockFont(.metadata)
            DictationWaveform(reading: reading)
                .id(ObjectIdentifier(reading))

            Button(action: stop) {
                ComposerControlLabel(icon: .stop)
            }
            .buttonStyle(.dockHover)
            .help("Stop dictation and edit")
            .accessibilityLabel("Stop dictation and edit")

            Button(action: send) {
                ComposerSubmitLabel(isEnabled: canSend) {
                    DockIcon(.arrowUp)
                        .dockFont(.body, weight: .semibold)
                        .foregroundStyle(canSend ? Color.dockOnAccentText : Color.dockSecondaryText.opacity(0.5))
                }
            }
            .buttonStyle(.dockHover)
            .disabled(!canSend)
            .keyboardShortcut(.return, modifiers: [.command])
            .help("Send dictated message")
            .accessibilityLabel("Send dictated message")
        }
        .frame(minHeight: 40)
    }
}

/// The reading publishes at audio-buffer cadence. Only the visible waveform
/// needs a sample, and its display cadence is independent of recognition.
private struct DictationWaveform: View {
    let reading: VoiceMeterReading
    @Environment(\.dockHostVisible) private var hostVisible
    @State private var samples: [CGFloat] = []

    var body: some View {
        Canvas { context, size in
            let count = max(0, Int(size.width / 6))
            for index in 0..<count {
                let sampleIndex = samples.count - count + index
                let level = sampleIndex >= 0 ? samples[sampleIndex] : 0
                let height = 3 + min(1, max(0, level)) * 17
                let rect = CGRect(x: CGFloat(index) * 6, y: (size.height - height) / 2, width: 3, height: height)
                context.fill(
                    Path(roundedRect: rect, cornerRadius: 1.5),
                    with: .color(Color.dockSecondaryText.opacity(level > 0.05 ? 0.8 : 0.3)))
            }
        }
        .frame(maxWidth: .infinity, minHeight: 32, maxHeight: 32)
        .accessibilityLabel("Recording dictation")
        .task(id: hostVisible) {
            guard hostVisible else { return }
            while !Task.isCancelled {
                samples.append(reading.level)
                if samples.count > 200 { samples.removeFirst() }
                do {
                    try await Task.sleep(for: .milliseconds(100), tolerance: .milliseconds(20))
                } catch { return }
            }
        }
    }
}
