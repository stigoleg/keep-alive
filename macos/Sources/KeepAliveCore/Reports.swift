import Foundation

/// `keepalive config show --json`.
public struct CoreConfig: Decodable, Equatable, Sendable {
    public var path: String
    public var found: Bool
    public var profile: String
    public var profiles: [String]
    public var settings: [String: Setting]

    public struct Setting: Decodable, Equatable, Sendable {
        public var value: Value?
        public var source: String

        public init(value: Value?, source: String) {
            (self.value, self.source) = (value, source)
        }
    }

    public enum Value: Decodable, Equatable, Sendable {
        case bool(Bool), int(Int), string(String)

        public init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let b = try? c.decode(Bool.self) {
                self = .bool(b)
            } else if let i = try? c.decode(Int.self) {
                self = .int(i)
            } else {
                self = .string(try c.decode(String.self))
            }
        }
    }

    public init(path: String = "", found: Bool = false, profile: String = "", profiles: [String] = [], settings: [String: Setting] = [:]) {
        (self.path, self.found, self.profile, self.profiles, self.settings) = (path, found, profile, profiles, settings)
    }

    static func decode(_ data: Data) throws -> CoreConfig {
        // The keys of settings are the names in the file: no key strategy.
        try JSONDecoder().decode(CoreConfig.self, from: data)
    }

    public func bool(_ key: String) -> Bool? {
        if case .bool(let b)? = settings[key]?.value { b } else { nil }
    }

    public func int(_ key: String) -> Int? {
        if case .int(let i)? = settings[key]?.value { i } else { nil }
    }

    /// A string, or a duration written the short way ("2h30m").
    public func string(_ key: String) -> String? {
        guard case .string(let s)? = settings[key]?.value else { return nil }
        return ["duration", "active_idle", "active_interval"].contains(key) ? GoDuration.short(s) : s
    }

    /// Whether the profile, or the file when none is shown, sets the key.
    public func isSet(_ key: String) -> Bool {
        settings[key]?.source == (profile.isEmpty ? "file" : "profile")
    }
}

/// `keepalive service status --json`.
public struct ServiceStatus: Decodable, Equatable, Sendable {
    public var installed = false
    public var running = false
    public var detail = ""
    public var path = ""
    public var restarts = 0
    public var executable = ""
    public var args: [String]?

    public init() {}

    /// The profile it was installed with.
    public var profile: String? {
        guard let args, let i = args.firstIndex(where: { $0 == "--profile" || $0.hasPrefix("--profile=") }) else { return nil }
        return args[i].after("--profile=") ?? (i + 1 < args.count ? args[i + 1] : nil)
    }
}

/// `keepalive doctor --json`.
public struct DoctorReport: Decodable, Equatable, Sendable {
    public var sections: [Section]

    public struct Section: Decodable, Equatable, Sendable, Identifiable {
        public var title: String
        public var checks: [Check]
        public var id: String { title }

        public init(title: String, checks: [Check]) { (self.title, self.checks) = (title, checks) }
    }

    public struct Check: Decodable, Equatable, Sendable {
        public var name: String
        public var status: String
        public var detail: String
        public var fix: String

        public init(name: String, status: String, detail: String, fix: String = "") {
            (self.name, self.status, self.detail, self.fix) = (name, status, detail, fix)
        }
    }

    public init(sections: [Section]) { self.sections = sections }

    /// The report as text, for a bug report.
    public var text: String {
        sections.map { s in
            ([s.title] + s.checks.map { "  [\($0.status)] \($0.name): \($0.detail)" + ($0.fix.isEmpty ? "" : "\n        fix: \($0.fix)") })
                .joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
}

/// Go's durations, such as "2h30m0s" and "1m30.5s".
public enum GoDuration {
    public static func seconds(_ text: String) -> Double? {
        let parts = text.matches(of: /(\d+(?:\.\d+)?)(ms|h|m|s)/)
        guard !parts.isEmpty, parts.map({ String($0.0) }).joined() == text else { return nil }
        return parts.reduce(0) { sum, p in
            sum + (Double(p.1) ?? 0) * (["h": 3600, "m": 60, "s": 1, "ms": 0.001][String(p.2)] ?? 0)
        }
    }

    /// "2h30m0s" as a person writes it: "2h30m".
    public static func short(_ text: String) -> String {
        var t = text
        if t.hasSuffix("m0s") { t.removeLast(2) }
        if t.hasSuffix("h0m") { t.removeLast(2) }
        return t
    }
}
