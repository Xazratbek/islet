import SwiftUI

struct CalendarPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let calendar = model.calendar
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text(calendar.selectedDate, format: .dateTime.weekday(.wide))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                if model.settings.weatherEnabled, let weather = model.weather.snapshot {
                    WeatherChip(weather: weather)
                } else {
                    Text(calendar.selectedDate, format: .dateTime.month(.wide))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.red.opacity(0.9))
                }
            }
            WeekStrip(selected: calendar.selectedDate) { calendar.select($0) }

            if !calendar.hasAccess {
                Spacer(minLength: 0)
                Button {
                    calendar.requestAccess()
                } label: {
                    Label("Allow Calendar", systemImage: "calendar.badge.plus")
                }
                .buttonStyle(IslandPillButtonStyle())
                .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
            } else if calendar.events.isEmpty {
                Spacer(minLength: 0)
                Text("No events")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.4))
                    .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
            } else {
                ScrollView(.vertical) {
                    VStack(spacing: 5) {
                        ForEach(calendar.events) { event in
                            EventRow(event: event)
                        }
                    }
                }
                .scrollIndicators(.never)
            }
        }
    }
}

private struct WeekStrip: View {
    let selected: Date
    let onSelect: (Date) -> Void

    private var days: [Date] {
        let calendar = Calendar.current
        let start = calendar.dateInterval(of: .weekOfYear, for: selected)?.start ?? selected
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(days, id: \.self) { day in
                let isSelected = Calendar.current.isDate(day, inSameDayAs: selected)
                let isToday = Calendar.current.isDateInToday(day)
                VStack(spacing: 2) {
                    Text(day, format: .dateTime.weekday(.narrow))
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.white.opacity(0.4))
                    Text(day, format: .dateTime.day())
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(isSelected ? .white : (isToday ? .red : .white.opacity(0.75)))
                        .frame(width: 21, height: 21)
                        .background {
                            if isSelected {
                                Circle().fill(isToday ? Color.red : Color.white.opacity(0.18))
                            }
                        }
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { onSelect(day) }
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: selected)
    }
}

private struct EventRow: View {
    @Environment(AppModel.self) private var model
    let event: CalendarEvent

    private var timeText: String {
        if event.isAllDay { return "All day" }
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return "\(formatter.string(from: event.start)) – \(formatter.string(from: event.end))"
    }

    var body: some View {
        let isPast = event.end < Date()
        HStack(spacing: 7) {
            Capsule()
                .fill(event.color)
                .frame(width: 3, height: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(timeText)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if let link = event.meetingURL, !isPast {
                Button {
                    NSWorkspace.shared.open(link)
                } label: {
                    Image(systemName: "video.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.green)
                }
                .buttonStyle(IslandIconButtonStyle(size: 22))
                .help("Join meeting")
            }
        }
        .opacity(isPast ? 0.45 : 1)
        .contentShape(Rectangle())
        .onTapGesture { model.calendar.open(event) }
    }
}

/// "☀️ 18°" beside the weekday; hover shows the place, condition and today's range.
private struct WeatherChip: View {
    let weather: WeatherService.Snapshot

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: WeatherService.symbol(for: weather.code, isDay: weather.isDay))
                .symbolRenderingMode(.multicolor)
                .font(.system(size: 12))
            Text("\(Int(weather.temperature.rounded()))°")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.9))
        }
        .help("\(weather.place.isEmpty ? "" : weather.place + " · ")\(WeatherService.description(for: weather.code)) · H \(Int(weather.high.rounded()))° L \(Int(weather.low.rounded()))°")
    }
}
