import Foundation

/// How long to keep the Mac awake.
public enum SessionLength: Codable, Equatable, Hashable, Sendable {
    case untilStopped
    case duration(seconds: Int)
    /// A duration as the user typed it; the core reads it ("90", "2h30m").
    case typed(String)
    case until(clock: String) // "17:00"
    case workHours(String)
    case whileRunning(name: String)
    case process(pid: Int32)
    /// Everything the profile in the config file says, and nothing else.
    case profile(String)
}

/// The switches that go with a session.
public struct SessionOptions: Codable, Equatable, Sendable {
    public var active = false
    public var shiftKey = false
    public var keepDisplay = true
    public var batteryLimit = false
    public var batteryLevel = 20

    public init() {}

    public init(_ config: CoreConfig) {
        active = config.bool("active") ?? false
        shiftKey = config.bool("active_keys") ?? false
        keepDisplay = config.bool("keep_display") ?? true
        if let level = config.int("battery") {
            (batteryLimit, batteryLevel) = (true, level)
        }
    }

    var arguments: [String] {
        var a = ["--active=\(active)", "--active-keys=\(shiftKey)", "--keep-display=\(keepDisplay)"]
        if batteryLimit {
            a.append("--battery=\(batteryLevel)")
        }
        return a
    }
}

public struct SessionRequest: Equatable, Sendable {
    public var length: SessionLength
    public var options: SessionOptions
    /// Seconds until an end that was set while the session ran. It replaces
    /// the time in length; work hours, or an app to wait for, still apply.
    public var endsIn: Int?

    public init(_ length: SessionLength, _ options: SessionOptions, endsIn: Int? = nil) {
        (self.length, self.options, self.endsIn) = (length, options, endsIn)
    }

    /// The session as command-line flags, which is how the core takes it.
    public var arguments: [String] {
        let end = endsIn.map { ["--duration=\($0)s"] }
        return switch length {
        case .untilStopped: (end ?? []) + options.arguments
        case .duration(let seconds): (end ?? ["--duration=\(seconds)s"]) + options.arguments
        case .typed(let text): (end ?? ["--duration=\(text)"]) + options.arguments
        case .until(let clock): (end ?? ["--clock=\(clock)"]) + options.arguments
        case .workHours(let hours): ["--schedule=\(hours)"] + (end ?? []) + options.arguments
        case .whileRunning(let name): ["--while=\(name)"] + (end ?? []) + options.arguments
        case .process(let pid): ["--pid=\(pid)"] + (end ?? []) + options.arguments
        case .profile(let name): ["--profile=\(name)"]
        }
    }
}

/// Work hours that the picker can show: some days, from one time to another.
public struct SimpleHours: Equatable, Sendable {
    public static let dayNames = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

    public var days: Set<Int> // 0 is Monday
    public var from: String
    public var to: String

    public init(days: Set<Int> = [0, 1, 2, 3, 4], from: String = "08:00", to: String = "16:00") {
        (self.days, self.from, self.to) = (days, from, to)
    }

    /// nil when the text says more than the picker can show.
    public init?(_ text: String) {
        let parts = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard parts.count == 2 else { return nil }
        let times = parts[1].split(separator: "-").map(String.init)
        guard times.count == 2, times.allSatisfy({ $0.wholeMatch(of: /[0-2]\d:[0-5]\d/) != nil }) else { return nil }
        var days: Set<Int> = []
        for item in parts[0].lowercased().split(separator: ",").map(String.init) {
            switch item {
            case "daily": days.formUnion(0...6)
            case "weekdays": days.formUnion(0...4)
            case "weekends": days.formUnion(5...6)
            default:
                let ends = item.split(separator: "-").map { name in Self.dayNames.firstIndex { name.hasPrefix($0.lowercased()) } }
                guard (1...2).contains(ends.count), let first = ends[0], let last = ends[ends.count - 1] else { return nil }
                var day = first
                days.insert(day)
                while day != last {
                    day = (day + 1) % 7
                    days.insert(day)
                }
            }
        }
        self.init(days: days, from: times[0], to: times[1])
    }

    public var text: String {
        var ranges: [String] = []
        var day = 0
        while day < 7 {
            guard days.contains(day) else { day += 1; continue }
            var last = day
            while days.contains(last + 1) { last += 1 }
            let (a, b) = (Self.dayNames[day], Self.dayNames[last])
            ranges.append(day == last ? a : last == day + 1 ? "\(a),\(b)" : "\(a)-\(b)")
            day = last + 1
        }
        return "\(ranges.joined(separator: ",")) \(from)-\(to)"
    }
}
