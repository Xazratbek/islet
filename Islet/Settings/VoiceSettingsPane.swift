import AppKit
import AVFoundation
import SwiftUI

struct VoiceSettingsPane: View {
    @Environment(AppModel.self) private var model
    @Bindable private var settings = AppSettings.shared
    @State private var microphone = MicrophoneCapture.permission
    @State private var accessibility = Permissions.hasAccessibility
    @State private var screenRecording = AudioSpectrumService.hasPermission
    @State private var diskSize: Int64 = 0

    var body: some View {
        Form {
            Section {
                LabeledContent("Model") {
                    modelStatus
                }
                Picker("Language", selection: $settings.voiceLanguage) {
                    ForEach(VoiceLanguage.allCases) { language in
                        Text(language.title).tag(language)
                    }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("NVIDIA Parakeet v3")
            } footer: {
                Text("Speech-to-text runs on this Mac's Neural Engine; audio never leaves it. Parakeet v3 understands 25 European languages, including English and Russian (not Uzbek). Pick a language to stop short phrases from coming out in the wrong alphabet.")
            }

            Section {
                DescribedToggle(title: "Dictation", description: "Hold the key and speak, release to type the text into the active app. Tap it once for hands-free and tap again to finish. Esc cancels.", isOn: $settings.dictationEnabled)
                Picker("Dictation key", selection: $settings.dictationKey) {
                    ForEach(DictationKey.allCases) { key in
                        Text(key.title).tag(key)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(!settings.dictationEnabled && !settings.voiceReminders)
                if settings.dictationKey == .fn {
                    Text("Set System Settings › Keyboard › “Press 🌐 key to” to “Do Nothing” so macOS doesn't open its own dictation or emoji picker.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Picker("Microphone", selection: $settings.voiceMicrophone) {
                    ForEach(VoiceMicrophone.allCases) { microphone in
                        Text(microphone.title).tag(microphone)
                    }
                }
                .pickerStyle(.segmented)
                Text("Bluetooth earbuds switch to a low-quality call mode and need 1–2 seconds to open their microphone, so the first words get lost. The MacBook microphone starts instantly.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                DescribedToggle(title: "Restore clipboard", description: "Text is pasted with ⌘V; this puts back what was on the clipboard afterwards.", isOn: $settings.dictationRestoreClipboard)
                    .disabled(!settings.dictationEnabled)
                permissionRow("Microphone", granted: microphone == .authorized) {
                    Button(microphone == .notDetermined ? "Allow" : "Open Settings") {
                        Task { @MainActor in
                            if microphone == .notDetermined {
                                _ = await MicrophoneCapture.requestPermission()
                                microphone = MicrophoneCapture.permission
                            } else {
                                Permissions.open(.microphone)
                            }
                        }
                    }
                }
                permissionRow("Accessibility", granted: accessibility) {
                    Button("Grant…") {
                        Permissions.requestAccessibility()
                        Permissions.open(.accessibility)
                    }
                }
            } header: {
                Text("Dictation")
            }

            Section {
                DescribedToggle(title: "Voice reminders", description: "A mic button in the To-Do tab, and holding ⇧ Shift with the dictation key. “Call Anna tomorrow at 5 pm” becomes a reminder due then.", isOn: $settings.voiceReminders)
                LabeledContent("Reminders access") {
                    if model.reminders.hasAccess {
                        StatusBadge(isOK: true)
                    } else {
                        Button("Allow Reminders") { model.reminders.requestAccess() }
                    }
                }
            } header: {
                Text("To-Do")
            }

            Section {
                DescribedToggle(title: "Live call captions", description: "While a detected call is in progress, what the other side says appears under the notch.", isOn: $settings.callCaptions)
                DescribedToggle(title: "Caption my voice too", description: "Also transcribes your microphone. Use headphones, or the other side's voice is captioned twice.", isOn: $settings.callCaptionsIncludeMe)
                    .disabled(!settings.callCaptions)
                DescribedToggle(title: "Save call transcripts", description: "Writes each call's captions to a text file when the call ends.", isOn: $settings.saveCallTranscripts)
                    .disabled(!settings.callCaptions)
                if settings.saveCallTranscripts {
                    Button("Show Transcripts in Finder") {
                        let folder = CallCaptionService.transcriptsFolder
                        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(folder)
                    }
                }
                permissionRow("Screen & System Audio Recording", granted: screenRecording) {
                    Button("Grant…") {
                        AudioSpectrumService.requestPermission()
                        Permissions.open(.screenRecording)
                    }
                }
            } header: {
                Text("Calls")
            }
        }
        .settingsPaneStyle()
        .task {
            while !Task.isCancelled {
                microphone = MicrophoneCapture.permission
                accessibility = Permissions.hasAccessibility
                screenRecording = AudioSpectrumService.hasPermission
                diskSize = SpeechEngine.isDownloaded ? SpeechEngine.diskSize() : 0
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }

    @ViewBuilder
    private var modelStatus: some View {
        let speech = model.speech
        HStack(spacing: 8) {
            switch speech.status {
            case .idle:
                if SpeechEngine.isDownloaded {
                    Text("Downloaded · \(ByteCountFormatter.string(fromByteCount: diskSize, countStyle: .file))")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Not downloaded (~480 MB)").foregroundStyle(.secondary)
                }
                Button(SpeechEngine.isDownloaded ? "Load" : "Download") { speech.prepare() }
            case .downloading(let fraction):
                ProgressView(value: fraction).frame(width: 120)
                Text("\(Int(fraction * 100))%").monospacedDigit().foregroundStyle(.secondary)
            case .loading:
                ProgressView().controlSize(.small)
                Text("Preparing for the Neural Engine…").foregroundStyle(.secondary)
            case .ready:
                StatusBadge(isOK: true, okText: "Ready")
                if diskSize > 0 {
                    Text(ByteCountFormatter.string(fromByteCount: diskSize, countStyle: .file))
                        .foregroundStyle(.secondary)
                }
            case .failed(let message):
                Text(message).foregroundStyle(.orange).lineLimit(2)
                Button("Retry") { speech.unload(); speech.prepare() }
            }
            if SpeechEngine.isDownloaded, speech.status == .ready || speech.status == .idle {
                Button("Delete", role: .destructive) {
                    speech.deleteModel()
                    diskSize = 0
                }
            }
        }
    }

    private func permissionRow<Action: View>(_ title: String, granted: Bool, @ViewBuilder action: () -> Action) -> some View {
        LabeledContent(title) {
            if granted {
                StatusBadge(isOK: true)
            } else {
                HStack {
                    StatusBadge(isOK: false)
                    action()
                }
            }
        }
    }
}
