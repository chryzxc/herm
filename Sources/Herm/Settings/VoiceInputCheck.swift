import AVFoundation
import SwiftUI

struct VoiceInputCheck: View {
    @StateObject private var input = SpeechInput(isDictation: true)
    @State private var audio: Task<Void, Never>?
    @State private var status = ""

    var body: some View {
        SettingsPreferenceRow(title: "Test microphone", detail: detail) {
            Button(audio == nil ? "Record & play" : "Stop") {
                if let audio { audio.cancel() } else { record() }
            }.buttonStyle(.dockSecondary).disabled(input.isStarting || input.isRecording)
            Button(input.isRecording ? "Stop" : "Transcribe") {
                if input.isRecording {
                    input.stop()
                } else {
                    input.localTestOnly = true
                    input.startListening()
                }
            }.buttonStyle(.dockSecondary).disabled(audio != nil || input.isStarting)
        }.onDisappear {
            audio?.cancel()
            input.reset()
        }
    }

    private var detail: String {
        if !status.isEmpty { return status }
        if let error = input.errorMessage { return error }
        if !input.transcript.isEmpty { return input.transcript }
        return input.isRecording ? "Listening…" : "Three-second playback or on-device transcription."
    }

    private func record() {
        input.reset()
        audio = Task { @MainActor in
            defer { audio = nil }
            guard await AVCaptureDevice.requestAccess(for: .audio), !Task.isCancelled else {
                status = Task.isCancelled ? "" : "Microphone access is required."
                return
            }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
            defer { try? FileManager.default.removeItem(at: url) }
            do {
                let recorder = try AVAudioRecorder(
                    url: url,
                    settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1])
                defer { recorder.stop() }
                guard recorder.record(forDuration: 3) else { throw CocoaError(.fileWriteUnknown) }
                status = "Recording…"
                try await Task.sleep(for: .seconds(3))
                recorder.stop()
                let player = try AVAudioPlayer(contentsOf: url)
                defer { player.stop() }
                guard player.play() else { throw CocoaError(.fileReadUnknown) }
                status = "Playing…"
                try await Task.sleep(for: .seconds(player.duration))
                status = ""
            } catch { status = Task.isCancelled ? "" : "Audio unavailable. Check your input and output devices." }
        }
    }
}
