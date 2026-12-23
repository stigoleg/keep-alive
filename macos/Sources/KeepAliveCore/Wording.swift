import Foundation

/// How times and states read in the app.
public enum Wording {
    /// A countdown for the panel: "1:12:04", "12:04".
    public static func countdown(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded(.up)))
        let (h, m, sec) = (s / 3600, s / 60 % 60, s % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    /// The time left for the menu bar, by the minute: "1h12m", "12m", "<1m".
    public static func short(_ seconds: TimeInterval) -> String {
        let m = Int((max(0, seconds) / 60).rounded(.up))
        switch m {
        case 0: return "<1m"
        case ..<60: return "\(m)m"
        case let m where m % 60 == 0: return "\(m / 60)h"
        default: return "\(m / 60)h\(m % 60)m"
        }
    }

    /// "17:00" today, "Mon 08:00" within a week, else with the date.
    public static func clock(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        f.dateFormat = days == 0 ? "HH:mm" : (1..<7).contains(days) ? "EEE HH:mm" : "d MMM HH:mm"
        return f.string(from: date)
    }

    public enum Mood: Equatable, Sendable { case idle, awake, paused, problem }

    public static func mood(_ state: CoreState) -> Mood {
        guard let s = state.snapshot, s.running else { return .idle }
        if !s.paused.isEmpty { return .paused }
        if s.powerHold.isEmpty || s.activity.state == "degraded" { return .problem }
        return .awake
    }

    public static func headline(_ state: CoreState) -> String {
        guard let s = state.snapshot, s.running else { return "Not keeping awake" }
        switch s.paused {
        case "user": return "Paused"
        case "schedule": return "Outside work hours"
        case "battery": return "Paused: battery low"
        default: return s.powerHold.isEmpty ? "Cannot keep awake" : "Awake"
        }
    }

    /// What ends the session, or the pause it is in.
    public static func subline(_ state: CoreState, now: Date = .now, calendar: Calendar = .current) -> String {
        guard let s = state.snapshot, s.running else { return "" }
        let at = { (d: Date?) in d.map { " until " + clock($0, now: now, calendar: calendar) } }
        switch s.paused {
        case "user": return (at(s.pauseEnd) ?? " until you resume").trimmed
        case "schedule": return at(s.change).map { "sleeps" + $0 } ?? ""
        case "battery": return "\(s.battery.percent)%, resumes when charging"
        default: break
        }
        if let end = at(s.end) { return end.trimmed }
        if !s.watching.isEmpty { return "while \(s.watching) runs" }
        if !s.schedule.isEmpty, let end = at(s.change) { return end.trimmed }
        return "until you stop it"
    }

    /// Who started a session that is not the app's; empty for its own.
    public static func startedBy(_ state: CoreState) -> String {
        guard state.isRunning, !state.own else { return "" }
        switch state.origin {
        case "service": return "Started by the login service"
        case "run": return "Started by keepalive run"
        case "app": return "Started by another copy of the app"
        default: return "Started in a terminal"
        }
    }

    public static func activity(_ s: Snapshot) -> String {
        guard s.active else { return "Off" }
        switch s.activity.state {
        case "waiting_idle": return "Waiting until you are away"
        case "simulating": return "Moving the pointer while you are away"
        case "paused_user": return "Waiting while you use the Mac"
        case "paused_locked": return "Waiting while the screen is locked"
        case "degraded": return "Not working"
        default: return s.paused.isEmpty ? "On" : "Resumes after the pause"
        }
    }

    /// Why the last session ended, when that is worth telling.
    public static func ending(_ event: SessionEvent) -> String? {
        switch event.reason {
        case "duration", "until": return "Ended: time is up"
        case "battery": return "Ended: battery low"
        case "process_exited", "command_exited": return "Ended: \(event.message.after("stopped: ") ?? "it is no longer running")"
        case "error": return event.message.after("stopped: ") ?? event.message
        case "ipc": return "Stopped from the command line"
        default: return nil
        }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespaces) }
}
