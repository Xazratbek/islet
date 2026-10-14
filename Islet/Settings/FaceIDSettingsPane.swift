import SwiftUI
import Combine

struct FaceIDSettingsPane: View {
    @Environment(AppModel.self) private var model
    @Bindable private var settings = AppSettings.shared
    @Bindable private var faceUnlock = FaceUnlockSettings.shared

    @State private var password = ""
    @State private var hasPassword = SecureCredentialManager.hasStoredPassword()
    @State private var statusMessage: String?
    @State private var statusIsError = false
    @State private var isWorking = false

    private var hasFace: Bool { !FaceEnrollmentStore.shared.activeIdentities.isEmpty }
    private var canEnable: Bool { hasPassword && hasFace }

    var body: some View {
        Form {
            // MARK: Face unlock
            Section {
                HStack(spacing: 14) {
                    Image(systemName: "faceid")
                        .font(.system(size: 30))
                        .foregroundStyle(canEnable ? .green : .secondary)
                        .frame(width: 44)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Unlock your Mac with your face")
                            .font(.headline)
                        Text("On the lock screen, Islet recognizes your face with the camera and types your password to unlock — like Face ID on iPhone.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)

                DescribedToggle(
                    title: "Enable Face Unlock",
                    description: canEnable ? "Armed on wake and when the screen locks." : "Store your password and enroll your face first.",
                    isOn: $faceUnlock.isFaceUnlockEnabled
                )
                .disabled(!canEnable)
            } footer: {
                Text("Islet types your real login password at the lock screen, so Accessibility permission is required. Liveness defeats a photo but not a video replay. This is a convenience feature for your own Mac; it can't be published to the App Store.")
            }

            // MARK: Step 1 — password
            Section {
                LabeledContent("Status") {
                    StatusBadge(isOK: hasPassword, okText: "Stored", badText: "Not set")
                }
                SecureField("Your Mac login password", text: $password)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Button(hasPassword ? "Update Password" : "Save Password") { savePassword() }
                        .disabled(password.isEmpty || isWorking)
                    if hasPassword {
                        Button("Remove", role: .destructive) { removePassword() }
                            .disabled(isWorking)
                    }
                    if isWorking { ProgressView().controlSize(.small) }
                }
                if let statusMessage {
                    Label(statusMessage, systemImage: statusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(statusIsError ? .orange : .green)
                }
            } header: {
                Text("1 · Login password")
            } footer: {
                Text("You'll be asked for Touch ID (or your Mac password) once, to authorize storing it.")
            }

            // MARK: Step 2 — face
            Section("2 · Your face") {
                LabeledContent("Status") {
                    StatusBadge(isOK: hasFace, okText: "Enrolled", badText: "Not enrolled")
                }
                Button(hasFace ? "Enroll Again…" : "Enroll Face…") {
                    model.startFaceSetup()
                }
                if hasFace {
                    Button("Remove Face", role: .destructive) {
                        FaceEnrollmentStore.shared.deleteAll()
                    }
                }
            }

            // MARK: Permissions + security knobs
            Section("Permissions") {
                LabeledContent("Accessibility (types the password)") {
                    StatusBadge(isOK: KeystrokeInjector.isAccessibilityTrusted(), okText: "Granted")
                    if !KeystrokeInjector.isAccessibilityTrusted() {
                        Button("Open Settings") { Permissions.open(.accessibility) }
                    }
                }
                LabeledContent("Camera") {
                    StatusBadge(isOK: Permissions.cameraStatus == .authorized, okText: "Granted")
                }
            }

            Section("Security") {
                DescribedToggle(title: "Liveness check", description: "Rejects a photo held up to the camera. Keep this on.", isOn: $faceUnlock.livenessChecksEnabled)
                Picker("Strictness", selection: $faceUnlock.matchThreshold) {
                    Text("Lenient").tag(Float(0.55))
                    Text("Standard").tag(Float(0.66))
                    Text("Strict").tag(Float(0.74))
                }
                .pickerStyle(.segmented)
            }

            // MARK: Animation style
            Section("Unlock animation") {
                Picker("Style", selection: $faceUnlock.originalStyle) {
                    Text("Original").tag(true)
                    Text("Minimal").tag(false)
                }
                .pickerStyle(.segmented)
                Button("Preview Animation") { model.previewFaceUnlock() }
                DescribedToggle(title: "Play after unlocking (when Face Unlock is off)", description: "A face-scan flourish after you unlock with Touch ID or password.", isOn: $settings.unlockAnimation)
                    .disabled(faceUnlock.isFaceUnlockEnabled)
            }
        }
        .settingsPaneStyle()
        .onReceive(NotificationCenter.default.publisher(for: .secureCredentialSessionDidChange)) { _ in
            hasPassword = SecureCredentialManager.hasStoredPassword()
        }
    }

    private func savePassword() {
        let entered = password
        isWorking = true
        statusMessage = nil
        Task {
            do {
                try await SecureCredentialManager.unlockSession(reason: "Authorize saving your password for Face Unlock")
                try SecureCredentialManager.savePassword(Data(entered.utf8))
                password = ""
                statusIsError = false
                statusMessage = "Password saved."
            } catch {
                statusIsError = true
                statusMessage = "Couldn't save: \(error.localizedDescription)"
            }
            isWorking = false
            hasPassword = SecureCredentialManager.hasStoredPassword()
            FaceEnrollmentStore.shared.reloadIfUnlocked()
        }
    }

    private func removePassword() {
        isWorking = true
        try? SecureCredentialManager.deletePassword()
        isWorking = false
        hasPassword = SecureCredentialManager.hasStoredPassword()
        faceUnlock.isFaceUnlockEnabled = false
        statusIsError = false
        statusMessage = "Password removed."
    }
}
