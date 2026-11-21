import AppKit
import SwiftUI

/// Dictation in the notch: mic state on the left, voice level on the right, and the live
/// transcript on a line under the notch (the island widens to fit it).
struct CompactDictationView: View {
    @Environment(AppModel.self) private var model
    let layout: IslandLayout

    var body: some View {
        let dictation = model.dictation
        let tint = Self.tint(dictation)
        VStack(spacing: 0) {
            CompactRow(layout: layout) {
                DictationGlyph(phase: dictation.phase, target: dictation.target, tint: tint)
            } trailing: {
                switch dictation.phase {
                case .listening:
                    VoiceLevelBars(level: dictation.level, color: tint)
                case .transcribing:
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.white)
                default:
                    EmptyView()
                }
            }
            if layout.size.height > model.state.notchSize.height + 4 {
                CompactTextLine(text: dictation.displayText, color: Self.textColor(dictation))
                    .padding(.horizontal, 18)
                    .padding(.top, 1)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .top)
        .contentShape(Rectangle())
        .onTapGesture {
            if dictation.isListening { dictation.finish() }
        }
        .help(dictation.isListening ? "Click to finish · Esc cancels" : "")
    }

    static func tint(_ dictation: DictationService) -> Color {
        switch dictation.phase {
        case .failed: .yellow
        case .done: dictation.target == .reminder ? .orange : .green
        default: dictation.target == .reminder ? .orange : .white
        }
    }

    private static func textColor(_ dictation: DictationService) -> Color {
        switch dictation.phase {
        case .listening: dictation.preview.isEmpty ? .white.opacity(0.5) : .white.opacity(0.95)
        case .transcribing: .white.opacity(0.6)
        case .done: .white.opacity(0.95)
        case .failed: .yellow.opacity(0.9)
        case .idle: .clear
        }
    }

    /// Width of the under-notch line, for `NotchStateManager.layout`.
    static func textWidth(_ text: String) -> CGFloat? {
        guard !text.isEmpty else { return nil }
        return min(CompactTextLine.maxWidth, CompactTextLine.measure(text))
    }
}

private struct DictationGlyph: View {
    let phase: DictationService.Phase
    let target: DictationService.Target
    let tint: Color

    var body: some View {
        Group {
            switch phase {
            case .listening, .idle:
                Image(systemName: target == .reminder ? "checklist" : "mic.fill")
                    .symbolEffect(.pulse, options: .repeating)
            case .transcribing:
                Image(systemName: "waveform")
                    .symbolEffect(.variableColor.iterative, options: .repeating)
            case .done:
                Image(systemName: target == .reminder ? "checkmark.circle.fill" : "checkmark")
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill")
            }
        }
        .font(.system(size: 12.5, weight: .semibold))
        .foregroundStyle(tint)
        .contentTransition(.symbolEffect(.replace))
    }
}

/// One line of text under the notch. Long text keeps its end visible (the newest words).
struct CompactTextLine: View {
    let text: String
    var color: Color = .white.opacity(0.95)
    var prefix: String?

    static let maxWidth: CGFloat = 560
    private static let font = NSFont.systemFont(ofSize: 12.5, weight: .medium)

    static func measure(_ text: String) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    var body: some View {
        HStack(spacing: 6) {
            if let prefix {
                Text(prefix)
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.45))
                    .fixedSize()
            }
            Text(text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(color)
                .lineLimit(1)
                .truncationMode(.head)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .animation(.smooth(duration: 0.25), value: text)
    }
}

/// Bars that follow the microphone level, with a little per-bar motion so speech looks alive.
struct VoiceLevelBars: View {
    let level: Float
    var color: Color = .white
    var barCount = 4
    var height: CGFloat = 14
    var barWidth: CGFloat = 2.6

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: barWidth * 0.8) {
                ForEach(0..<barCount, id: \.self) { index in
                    let wobble = 0.65 + 0.35 * sin(time * 9 + Double(index) * 1.9)
                    let value = 0.18 + 0.82 * min(1, Double(level) * wobble * 1.4)
                    Capsule()
                        .fill(color.gradient)
                        .frame(width: barWidth, height: max(barWidth, height * value))
                }
            }
            .frame(height: height)
            .animation(.linear(duration: 0.08), value: level)
        }
    }
}

/// Live caption under the compact call activity.
struct CallCaptionLine: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let captions = model.captions
        if let caption = captions.caption {
            CompactTextLine(
                text: caption.text,
                color: caption.speaker == .me ? .white.opacity(0.7) : .white.opacity(0.95),
                prefix: captions.includesMe ? (caption.speaker == .me ? "YOU" : "THEM") : nil
            )
            .padding(.horizontal, 18)
            .padding(.top, 1)
        }
    }

    /// Width of the caption line, for `NotchStateManager.layout`.
    static func textWidth(_ captions: CallCaptionService) -> CGFloat? {
        guard let caption = captions.caption, !caption.text.isEmpty else { return nil }
        let prefix: CGFloat = captions.includesMe ? 42 : 0
        return min(CompactTextLine.maxWidth, CompactTextLine.measure(caption.text) + prefix)
    }
}

/// Mic button for the To-Do tab's add row: speak a reminder instead of typing it.
struct VoiceReminderButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let dictation = model.dictation
        let recording = dictation.isListening && dictation.target == .reminder
        Button {
            dictation.toggleReminder()
        } label: {
            Image(systemName: recording ? "stop.fill" : "mic.fill")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(recording ? .red : .white.opacity(0.6))
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(IslandIconButtonStyle(size: 24))
        .help(recording ? "Stop and add the reminder" : "Speak a reminder — e.g. “Call Anna tomorrow at 5 pm”")
    }
}
