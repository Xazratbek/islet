import SwiftUI

/// Live CPU/GPU temperature and per-fan RPM, plus Macs-Fan-Control-style manual control (Auto, or a
/// constant RPM via the slider). Writing fan speed goes through the privileged `IsletFanHelper`.
struct SystemStatsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let smc = model.smc
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                TempPill(title: "CPU", symbol: "cpu", value: smc.cpuTemp)
                TempPill(title: "GPU", symbol: "cpu.fill", value: smc.gpuTemp)
                Spacer(minLength: 0)
                if !model.fans.isHelperInstalled && !smc.fans.isEmpty {
                    Button("Enable fan control…") { model.fans.install() }
                        .buttonStyle(IslandPillButtonStyle())
                        .controlSize(.small)
                        .help("Installs a small privileged helper (asks for your password once).")
                }
            }

            if smc.fans.isEmpty {
                Text(smc.isAvailable ? "No fan sensors on this Mac." : "SMC unavailable.")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.4))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ForEach(smc.fans) { fan in
                    FanControlRow(fan: fan)
                }
                if let message = model.fans.lastMessage {
                    Text(message)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.4))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { model.smc.refreshSoon() }
    }
}

private struct TempPill: View {
    let title: String
    let symbol: String
    let value: Double?

    private var tint: Color {
        guard let value else { return .white.opacity(0.5) }
        return value >= 90 ? .red : (value >= 75 ? .orange : .green)
    }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))
            Text(value.map { "\(Int($0.rounded()))°" } ?? "—")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
                .contentTransition(.numericText())
                .animation(.smooth, value: value)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(Capsule().fill(.white.opacity(0.06)))
    }
}

private struct FanControlRow: View {
    @Environment(AppModel.self) private var model
    let fan: FanReading
    @State private var dragRPM: Double?

    var body: some View {
        let fans = model.fans
        let isManual = fans.isManual(fan.id)
        let range = Double(fan.min)...Double(max(fan.max, fan.min + 1))

        VStack(spacing: 5) {
            HStack(spacing: 7) {
                Image(systemName: "fanblades.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(fan.actual > 0 ? .cyan.opacity(0.85) : .white.opacity(0.4))
                Text("Fan \(fan.id + 1)")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))
                Spacer(minLength: 6)
                Text("\(fan.actual)")
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
                Text("rpm")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.white.opacity(0.4))

                Picker("", selection: Binding(
                    get: { isManual },
                    set: { manual in
                        if manual { fans.setManual(fan: fan.id, rpm: fans.target(fan.id) ?? max(fan.min, fan.actual)) }
                        else { fans.setAuto(fan: fan.id) }
                    }
                )) {
                    Text("Auto").tag(false)
                    Text("Manual").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 124)
                .controlSize(.mini)
                .disabled(!fans.isHelperInstalled)
            }

            if isManual {
                HStack(spacing: 8) {
                    Slider(
                        value: Binding(
                            get: { dragRPM ?? Double(fans.target(fan.id) ?? fan.min) },
                            set: { dragRPM = $0 }
                        ),
                        in: range, step: 50
                    ) { editing in
                        if !editing, let value = dragRPM {
                            fans.setManual(fan: fan.id, rpm: Int(value))
                            dragRPM = nil
                        }
                    }
                    .tint(.cyan)
                    Text("\(Int(dragRPM ?? Double(fans.target(fan.id) ?? fan.min)))")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.cyan)
                        .frame(width: 42, alignment: .trailing)
                }
            }
        }
    }
}
