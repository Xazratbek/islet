import SwiftUI

struct TimerTabView: View {
    @Environment(AppModel.self) private var model
    private let presets: [Double] = [1, 3, 5, 10, 15, 25, 30, 60]

    var body: some View {
        let timer = model.timer
        HStack(spacing: 22) {
            TimelineView(.periodic(from: .now, by: 0.25)) { context in
                ZStack {
                    Circle()
                        .stroke(.orange.opacity(0.18), lineWidth: 7)
                    Circle()
                        .trim(from: 0, to: timer.isActive ? 1 - timer.progress(at: context.date) : 0)
                        .stroke(.orange.gradient, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.smooth(duration: 0.25), value: timer.progress(at: context.date))
                    VStack(spacing: 2) {
                        Text(timer.isActive ? TimerService.format(timer.remaining(at: context.date)) : "0:00")
                            .font(.system(size: 24, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .contentTransition(.numericText(countsDown: true))
                        if timer.isPaused {
                            Text("Paused")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.orange)
                        }
                    }
                }
            }
            .frame(width: 118, height: 118)

            VStack(alignment: .leading, spacing: 10) {
                if timer.isActive {
                    HStack(spacing: 8) {
                        CircleActionButton(symbol: timer.isPaused ? "play.fill" : "pause.fill", color: .orange, size: 34) {
                            timer.togglePause()
                        }
                        Button("+1 min") { timer.addMinute() }
                            .buttonStyle(IslandPillButtonStyle())
                        Button("Cancel") { timer.cancel() }
                            .buttonStyle(IslandPillButtonStyle(tint: .red.opacity(0.6)))
                    }
                }
                Text(timer.isActive ? "Restart with" : "Start a timer")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(52), spacing: 6), count: 4), alignment: .leading, spacing: 6) {
                    ForEach(presets, id: \.self) { minutes in
                        Button(minutes >= 60 ? "\(Int(minutes / 60))h" : "\(Int(minutes))m") {
                            timer.start(minutes: minutes)
                        }
                        .buttonStyle(IslandPillButtonStyle(tint: .orange.opacity(0.22)))
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }
}
