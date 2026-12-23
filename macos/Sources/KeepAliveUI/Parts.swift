import KeepAliveCore
import SwiftUI

extension Wording.Mood {
    var color: Color {
        switch self {
        case .idle: .secondary
        case .awake: .green
        case .paused: .orange
        case .problem: .red
        }
    }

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

/// A note with something to do about it.
struct Callout<Buttons: View>: View {
    var symbol = "exclamationmark.triangle.fill"
    var color = Color.orange
    var title: String
    var detail = ""
    @ViewBuilder var buttons: Buttons

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.medium)
                if !detail.isEmpty { Text(detail).foregroundStyle(.secondary) }
                HStack { buttons }.controlSize(.small).padding(.top, 2)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(.callout)
        .padding(10)
        .background(color.opacity(0.12), in: .rect(cornerRadius: 8))
        .accessibilityElement(children: .contain)
    }
}

extension Callout where Buttons == EmptyView {
    init(symbol: String = "exclamationmark.triangle.fill", color: Color = .orange, title: String, detail: String = "") {
        self.init(symbol: symbol, color: color, title: title, detail: detail) { EmptyView() }
    }
}

/// How often the pointer moved over the last 15 minutes, a bar for every
/// half minute.
struct ActivityGraph: View {
    var bursts: [Date]
    var now: Date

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
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(counts.indices, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(counts[i] == 0 ? AnyShapeStyle(.quaternary) : AnyShapeStyle(Color.green))
                    .frame(height: counts[i] == 0 ? 3 : 3 + 17 * CGFloat(counts[i]) / CGFloat(top))
            }
        }
        .frame(height: 20, alignment: .bottom)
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
        DatePicker(label, selection: Binding {
            let parts = clock.split(separator: ":").compactMap { Int($0) }
            return Calendar.current.date(bySettingHour: parts.first ?? 17, minute: parts.last ?? 0, second: 0, of: .now) ?? .now
        } set: {
            let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
            clock = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
        }, displayedComponents: .hourAndMinute)
        .datePickerStyle(.field)
        .fixedSize()
    }
}

/// Picks weekdays and a time span.
struct HoursPicker: View {
    @Binding var hours: SimpleHours

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                ForEach(0..<7, id: \.self) { day in
                    let on = hours.days.contains(day)
                    Button(String(SimpleHours.dayNames[day].prefix(2))) {
                        if on, hours.days.count > 1 { hours.days.remove(day) } else { hours.days.insert(day) }
                    }
                    .buttonStyle(DayStyle(on: on))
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
        var on: Bool

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(.caption.weight(.medium))
                .frame(width: 26, height: 22)
                .foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                .background(on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary), in: .rect(cornerRadius: 6))
                .opacity(configuration.isPressed ? 0.7 : 1)
        }
    }
}

/// A button that fills its place in a grid.
struct TileStyle: ButtonStyle {
    var prominent = false
    var selected = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.medium))
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: 28)
            .foregroundStyle(prominent ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .background(background, in: .rect(cornerRadius: 7))
            .contentShape(.rect)
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
    }

    private var background: AnyShapeStyle {
        prominent ? AnyShapeStyle(Color.accentColor) : selected ? AnyShapeStyle(Color.accentColor.opacity(0.25)) : AnyShapeStyle(.quaternary.opacity(0.7))
    }
}
