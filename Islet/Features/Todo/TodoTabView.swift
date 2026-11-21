import SwiftUI

/// To-Do tab: quick add + check off, synced with the Reminders app.
struct TodoTabView: View {
    @Environment(AppModel.self) private var model
    @State private var draft = ""
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        let reminders = model.reminders
        if reminders.hasAccess {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.orange)
                    if isDictatingReminder {
                        // Live transcript while a reminder is being spoken.
                        Text(model.dictation.displayText)
                            .font(.system(size: 13))
                            .foregroundStyle(model.dictation.preview.isEmpty ? .white.opacity(0.45) : .white)
                            .lineLimit(1)
                            .truncationMode(.head)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        TextField("New Reminder", text: $draft)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13))
                            .foregroundStyle(.white)
                            .focused($isFieldFocused)
                            .onSubmit(add)
                    }
                    if model.settings.voiceReminders && draft.isEmpty {
                        VoiceReminderButton()
                    }
                    if !draft.isEmpty {
                        Button("Add", action: add)
                            .buttonStyle(IslandPillButtonStyle(tint: .orange))
                            .transition(.scale.combined(with: .opacity))
                    }
                    Button {
                        reminders.openApp()
                        model.state.collapse()
                    } label: {
                        Image(systemName: "arrow.up.forward.app")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    .buttonStyle(IslandIconButtonStyle(size: 24))
                    .help("Open Reminders")
                }
                .padding(.leading, 10)
                .padding(.trailing, 4)
                .frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.08)))
                .animation(.spring(response: 0.3, dampingFraction: 0.8), value: draft.isEmpty)

                if reminders.items.isEmpty {
                    Text("All done ✓")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.45))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(reminders.items) { item in
                                ReminderRow(item: item) { reminders.complete(item) }
                                    .transition(.opacity.combined(with: .move(edge: .leading)))
                            }
                        }
                    }
                }
            }
            .onAppear { reminders.refresh() }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "checklist")
                    .font(.system(size: 26))
                    .foregroundStyle(.orange)
                Text("See and add reminders right from the notch.")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.6))
                Button("Allow Reminders") { reminders.requestAccess() }
                    .buttonStyle(IslandPillButtonStyle(tint: .orange))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var isDictatingReminder: Bool {
        let dictation = model.dictation
        guard dictation.target == .reminder else { return false }
        switch dictation.phase {
        case .listening, .transcribing, .failed: return true
        default: return false
        }
    }

    private func add() {
        model.reminders.add(draft)
        draft = ""
    }
}

private struct ReminderRow: View {
    let item: RemindersService.Item
    let onComplete: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            Button(action: onComplete) {
                Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(item.isCompleted ? item.color : .white.opacity(0.45))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .disabled(item.isCompleted)

            Text(item.title)
                .font(.system(size: 13))
                .foregroundStyle(item.isCompleted ? .white.opacity(0.4) : .white)
                .strikethrough(item.isCompleted, color: .white.opacity(0.4))
                .lineLimit(1)
            Spacer(minLength: 6)
            if let due = item.due {
                Text(due, format: .dateTime.month(.abbreviated).day().hour().minute())
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(due < .now ? .red.opacity(0.85) : .white.opacity(0.45))
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 24)
    }
}
