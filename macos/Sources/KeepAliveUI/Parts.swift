import KeepAliveCore
import SwiftUI

extension Wording.Mood {
    /// The menu bar icon.
    public var symbol: String {
        switch self {
        case .idle: "cup.and.saucer"
        case .awake:
            if #available(macOS 15, *) { "cup.and.heat.waves.fill" } else { "cup.and.saucer.fill" }
        case .paused: "pause.circle"
        case .problem: "exclamationmark.triangle"
        }
    }
}

extension Theme {
    /// The app's color says one thing: warm while the Mac is kept awake, cool
    /// while it may sleep, also in a pause.
    static func hex(for state: CoreState) -> String {
        guard let s = state.snapshot, s.running, s.paused.isEmpty else { return asleep }
        return s.powerHold.isEmpty ? problem : awake
    }
}

/// How often the pointer moved over the last 15 minutes, a bar for every
/// half minute.
struct ActivityGraph: View {
    var bursts: [Date]
    var now: Date
    @Environment(\.theme) private var theme

    static let bars = 30
    static let step: TimeInterval = 30

    static func counts(_ bursts: [Date], now: Date) -> [Int] {
        // Steps follow the wall clock, so that bars move and do not smear.
        let last = (now.timeIntervalSinceReferenceDate / step).rounded(.down)
        var counts = Array(repeating: 0, count: bars)
        for burst in bursts {
            let back = Int(last - (burst.timeIntervalSinceReferenceDate / step).rounded(.down))
            if (0..<bars).contains(back) { counts[bars - 1 - back] += 1 }
        }
        return counts
    }

    var body: some View {
        let counts = Self.counts(bursts, now: now)
        let top = max(2, counts.max() ?? 0)
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(counts.indices, id: \.self) { i in
                Capsule()
                    .fill(counts[i] == 0 ? theme.frameMark.color.opacity(0.25) : theme.frameMark.color)
                    .frame(height: counts[i] == 0 ? 5 : 5 + 17 * CGFloat(counts[i]) / CGFloat(top))
            }
        }
        .frame(height: 22, alignment: .bottom)
        .accessibilityElement()
        .accessibilityLabel("Pointer moves in the last 15 minutes: \(counts.reduce(0, +))")
        .help("Simulated pointer moves in the last 15 minutes")
    }
}

/// Picks a time of day, kept as "17:00".
struct ClockPicker: View {
    var label: String
    @Binding var clock: String

    var body: some View {
        // A form would pull a label of the picker itself to its edge.
        HStack(spacing: 6) {
            Text(label).accessibilityHidden(true)
            picker.labelsHidden()
        }
        .fixedSize()
    }

    private var picker: some View {
        DatePicker(label, selection: Binding {
            let parts = clock.split(separator: ":").compactMap { Int($0) }
            return Calendar.current.date(bySettingHour: parts.first ?? 17, minute: parts.last ?? 0, second: 0, of: .now) ?? .now
        } set: {
            let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
            clock = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
        }, displayedComponents: .hourAndMinute)
        .datePickerStyle(.field)
    }
}

/// Picks weekdays and a time span.
struct HoursPicker: View {
    @Binding var hours: SimpleHours

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 5) {
                ForEach(0..<7, id: \.self) { day in
                    let on = hours.days.contains(day)
                    Button(String(SimpleHours.dayNames[day].prefix(2))) {
                        if on, hours.days.count > 1 { hours.days.remove(day) } else { hours.days.insert(day) }
                    }
                    .buttonStyle(DayStyle(isOn: on))
                    .accessibilityLabel(Calendar.current.standaloneWeekdaySymbols[(day + 1) % 7])
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            HStack(spacing: 6) {
                ClockPicker(label: "From", clock: $hours.from)
                ClockPicker(label: "to", clock: $hours.to)
            }
        }
    }

    private struct DayStyle: ButtonStyle {
        var isOn: Bool
        @Environment(\.theme) private var theme

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(.friendly(.caption))
                .frame(width: 27, height: 27)
                .foregroundStyle(isOn ? theme.onMark.color : .secondary)
                .background(isOn ? theme.mark.color : theme.track.color.opacity(0.5), in: .circle)
                .contentShape(.circle)
                .opacity(configuration.isPressed ? 0.7 : 1)
        }
    }
}

extension String {
    /// Messages of the core start in lower case.
    var sentence: String { prefix(1).uppercased() + dropFirst() }
    var abbreviated: String { (self as NSString).abbreviatingWithTildeInPath }
}
