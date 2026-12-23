import Foundation

/// What the running keepalive does, as `keepalive bridge` reports it. The
/// fields are described in internal/cli/output/output.go.
public struct Snapshot: Codable, Equatable, Sendable {
    public var running = false
    public var startedAt: String?
    public var endsAt: String?
    public var remaining: Int?
    public var mode = ""
    public var active = false
    public var activity = Activity()
    public var battery = Battery()
    public var keepDisplay = true
    public var powerHold = ""
    public var schedule = ""
    public var inWindow = true
    public var nextChange: String?
    public var watching = ""
    public var paused = ""
    public var pausedUntil: String?

    public struct Activity: Codable, Equatable, Sendable {
        public var state = "off"
        public var method = ""
        public var reason = ""
        public var hint = ""
        public var lastBurst: String?

        public init() {}
    }

    public struct Battery: Codable, Equatable, Sendable {
        public var percent = 0
        public var available = false
        public var threshold = 0
        public var pause = false

        public init() {}
    }

    public init() {}

    public var end: Date? { endsAt.flatMap(Timestamp.parse) }
    public var start: Date? { startedAt.flatMap(Timestamp.parse) }
    public var pauseEnd: Date? { pausedUntil.flatMap(Timestamp.parse) }
    public var change: Date? { nextChange.flatMap(Timestamp.parse) }
}

/// The running keepalive: this app's own session, or one that a terminal or
/// the login service started.
public struct CoreState: Codable, Equatable, Sendable {
    public var own = false
    public var pid = 0
    public var version = ""
    public var origin = ""
    public var snapshot: Snapshot?

    public init() {}

    public var isRunning: Bool { snapshot?.running ?? false }
    public var isService: Bool { origin == "service" }
}

public struct SessionEvent: Codable, Equatable, Sendable {
    public var time = ""
    public var type = ""
    public var message = ""
    public var reason = ""

    public init(time: String = "", type: String = "", message: String = "", reason: String = "") {
        (self.time, self.type, self.message, self.reason) = (time, type, message, reason)
    }
}

/// One line that `keepalive bridge` prints; see bridgeCommand in
/// internal/cli/bridge.go for the protocol.
enum BridgeMessage: Equatable, Sendable {
    case hello(protocolVersion: Int, version: String)
    case state(CoreState, SessionEvent?)
    case notice(title: String, body: String)
    case reply(id: Int, error: CoreError?)

    static let protocolVersion = 1

    private struct Fields: Decodable {
        var type: String
        var `protocol`: Int?
        var version: String?
        var state: CoreState?
        var event: SessionEvent?
        var title: String?
        var body: String?
        var id: Int?
        var ok: Bool?
        var error: String?
        var hint: String?
        var code: String?
    }

    /// nil for a type this app does not know.
    init?(line: Data) throws {
        let f = try JSONDecoder.core.decode(Fields.self, from: line)
        switch f.type {
        case "hello":
            self = .hello(protocolVersion: f.protocol ?? 0, version: f.version ?? "")
        case "state":
            self = .state(f.state ?? CoreState(), f.event)
        case "notify":
            self = .notice(title: f.title ?? "", body: f.body ?? "")
        case "reply":
            let error = f.ok == true ? nil : CoreError(f.error ?? "the request failed", hint: f.hint ?? "", code: f.code ?? "")
            self = .reply(id: f.id ?? 0, error: error)
        default:
            return nil
        }
    }
}

struct BridgeRequest: Encodable, Equatable, Sendable {
    var id = 0
    var cmd: String
    var args: [String]?
    var replace: Bool?
    var seconds: Int?
    var clock: String?
    var active: Bool?
}

/// A failure in keepalive's own words, with what to do about it.
public struct CoreError: Error, Equatable, LocalizedError, Sendable {
    public var message: String
    public var hint: String
    public var code: String

    public init(_ message: String, hint: String = "", code: String = "") {
        // A window has no flags and no --help.
        self.message = String(message.trimmingPrefix(#/invalid argument ".*?" for ".*?" flag: /#))
        self.hint = hint.contains("--help") ? "" : hint
        self.code = code
    }

    /// Reads what the command line prints: "keepalive: error: …" and
    /// "hint: …".
    init(output: String, status: Int32) {
        var message = "", hint = ""
        for line in output.split(separator: "\n").map(String.init) {
            if let text = line.after("keepalive: error: ") {
                message = text
            } else if let text = line.after("hint: ") {
                hint = text
            }
        }
        if message.isEmpty {
            message = "keepalive ended with exit status \(status)"
        }
        self.init(message, hint: hint)
    }

    public var isRunningElsewhere: Bool { code == "running" }
    public var errorDescription: String? { message }
}

extension String {
    func after(_ prefix: String) -> String? { hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil }
}

extension JSONDecoder {
    static var core: JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }
}

public enum Timestamp {
    /// Reads an RFC 3339 time with up to nine decimals, as Go writes them.
    public static func parse(_ text: String) -> Date? {
        var whole = text, fraction = 0.0
        if let dot = text.firstIndex(of: ".") {
            let digits = text[text.index(after: dot)...].prefix { $0.isNumber }
            fraction = Double("0." + digits) ?? 0
            whole = String(text[..<dot] + text[digits.endIndex...])
        }
        return try? Date(whole, strategy: .iso8601).addingTimeInterval(fraction)
    }
}
