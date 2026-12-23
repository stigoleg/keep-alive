import Foundation

/// The keepalive binary inside the app, and how to call it.
public struct CoreBinary: Sendable {
    public var url: URL
    /// Flags for every call; tests use it for their own config file.
    public var globalArguments: [String]
    public var environment: [String: String]

    public init(url: URL, globalArguments: [String] = [], environment: [String: String] = ProcessInfo.processInfo.environment) {
        (self.url, self.globalArguments, self.environment) = (url, globalArguments, environment)
    }

    /// The copy in the bundle and no other: what it runs shares the app's
    /// Accessibility permission, so nothing outside the app may choose it.
    public static func bundled() -> CoreBinary {
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["KEEPALIVE_CORE"] {
            return CoreBinary(url: URL(filePath: path))
        }
        #endif
        return CoreBinary(url: Bundle.main.bundleURL.appending(path: "Contents/Helpers/keepalive"))
    }

    func process(_ arguments: [String]) -> Process {
        let p = Process()
        p.executableURL = url
        p.arguments = globalArguments + arguments
        p.environment = environment
        return p
    }

    /// Runs one command and returns what it prints; a failure throws the
    /// error and hint it prints. okStatuses are exit statuses that still come
    /// with output, as from doctor when a check fails.
    @discardableResult
    public func run(_ arguments: [String], okStatuses: Set<Int32> = [0]) async throws -> Data {
        let p = process(arguments)
        let (out, err) = (Pipe(), Pipe())
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = err
        let status = AsyncStream<Int32> { continuation in
            p.terminationHandler = {
                continuation.yield($0.terminationStatus)
                continuation.finish()
            }
        }
        do {
            try p.run()
        } catch {
            throw CoreError("cannot run the keepalive inside the app: \(error.localizedDescription)", hint: "install the app again")
        }
        // Both at once: a full pipe would block the command.
        async let output = out.fileHandleForReading.readAll()
        async let errors = err.fileHandleForReading.readAll()
        let (data, text) = await (output, String(decoding: errors, as: UTF8.self))
        var code: Int32 = -1
        for await s in status { code = s }
        guard okStatuses.contains(code) else { throw CoreError(output: text, status: code) }
        return data
    }

    public func config(profile: String = "") async throws -> CoreConfig {
        try CoreConfig.decode(await run(["config", "show", "--json"] + (profile.isEmpty ? [] : ["--profile=\(profile)"])))
    }

    public func setConfig(_ key: String, _ value: String, profile: String = "") async throws {
        try await run(["config", "set", "--profile=\(profile)", "\(key)=\(value)"])
    }

    public func unsetConfig(_ key: String, profile: String = "") async throws {
        try await run(["config", "unset", "--profile=\(profile)", key])
    }

    /// Limits that a profile can turn off.
    private static let limits: Set = ["duration", "schedule", "battery"]

    /// Saves a setting. nil takes it out of the file, and so does an empty
    /// text; but for a limit in a profile that means none, which the profile
    /// has to say, or the limit outside the profiles would apply.
    public func saveConfig(_ key: String, _ value: String?, profile: String = "") async throws {
        if let value, !value.isEmpty || (!profile.isEmpty && Self.limits.contains(key)) {
            try await setConfig(key, value, profile: profile)
        } else {
            try await unsetConfig(key, profile: profile)
        }
    }

    public func addProfile(_ name: String) async throws {
        try await run(["config", "set", "--profile=\(name)"])
    }

    public func removeProfile(_ name: String) async throws {
        try await run(["config", "remove-profile", "--", name])
    }

    public func serviceStatus() async throws -> ServiceStatus {
        try JSONDecoder.core.decode(ServiceStatus.self, from: await run(["service", "status", "--json"]))
    }

    /// Installs the login service, or installs it again; settings that are not
    /// passed come from the config file each time it starts.
    public func installService(profile: String, replace: Bool) async throws {
        try await run(["service", "install"] + (profile.isEmpty ? [] : ["--profile=\(profile)"]) + (replace ? ["--replace"] : []))
    }

    public func startService(replace: Bool) async throws { try await run(["service", "start"] + (replace ? ["--replace"] : [])) }
    public func restartService() async throws { try await run(["service", "restart"]) }
    public func uninstallService() async throws { try await run(["service", "uninstall"]) }

    /// Where the log goes when it is on.
    public var logFile: URL {
        URL(filePath: environment["HOME"] ?? NSHomeDirectory()).appending(path: "Library/Caches/keepalive/keepalive.log")
    }

    /// The checks of doctor; probe also moves the pointer once.
    public func doctor(probe: Bool = false) async throws -> DoctorReport {
        let data = try await run(["doctor", "--json"] + (probe ? ["--probe"] : []), okStatuses: [0, 1])
        return try JSONDecoder.core.decode(DoctorReport.self, from: data)
    }
}

extension FileHandle {
    func readAll() async -> Data {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: (try? self.readToEnd()) ?? Data())
            }
        }
    }
}

/// Splits what arrives in pieces into lines.
struct LineBuffer {
    private var rest = Data()

    mutating func add(_ data: Data) -> [Data] {
        rest.append(data)
        var lines = rest.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map { Data($0) }
        rest = lines.removeLast()
        return lines.filter { !$0.isEmpty }
    }
}

/// The long-running `keepalive bridge`. It ends, and its session with it,
/// when its standard input closes: at the latest when this app is gone.
@MainActor
final class Bridge {
    enum Output {
        case message(BridgeMessage)
        case ended(status: Int32)
    }

    private let process: Process
    private let input = Pipe()
    private var nextID = 1
    private var waiting: [Int: CheckedContinuation<Void, Error>] = [:]
    private var reader: Task<Void, Never>?

    init(_ core: CoreBinary, handle: @escaping @MainActor (Output) -> Void) throws {
        process = core.process(["bridge"])
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // Writing to a core that has just ended must fail, not end the app.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do {
            try process.run()
        } catch {
            throw CoreError("cannot run the keepalive inside the app: \(error.localizedDescription)", hint: "install the app again")
        }
        let chunks = output.fileHandleForReading.chunkStream()
        reader = Task { [weak self] in
            var lines = LineBuffer()
            for await chunk in chunks {
                for line in lines.add(chunk) {
                    guard let self else { return }
                    guard let message = try? BridgeMessage(line: line) else { continue }
                    if case .reply(let id, let error) = message {
                        self.resolve(id, error)
                    } else {
                        handle(.message(message))
                    }
                }
            }
            guard let self else { return }
            let process = self.process
            let status = await Task.detached { process.waitUntilExit(); return process.terminationStatus }.value
            for id in self.waiting.keys { self.resolve(id, CoreError("keepalive ended unexpectedly")) }
            handle(.ended(status: status))
        }
    }

    func request(_ request: BridgeRequest) async throws {
        var r = request
        r.id = nextID
        nextID += 1
        var line = try JSONEncoder().encode(r)
        line.append(UInt8(ascii: "\n"))
        try await withCheckedThrowingContinuation { continuation in
            waiting[r.id] = continuation
            do {
                try input.fileHandleForWriting.write(contentsOf: line)
            } catch {
                resolve(r.id, CoreError("keepalive ended unexpectedly"))
            }
        }
    }

    private func resolve(_ id: Int, _ error: CoreError?) {
        guard let continuation = waiting.removeValue(forKey: id) else { return }
        if let error {
            continuation.resume(throwing: error)
        } else {
            continuation.resume()
        }
    }

    /// Ends the core and waits until it has let the Mac sleep again.
    func close(timeout: TimeInterval = 3) {
        try? input.fileHandleForWriting.close()
        let deadline = Date.now.addingTimeInterval(timeout)
        while process.isRunning, Date.now < deadline { usleep(10_000) }
        if process.isRunning { process.terminate() }
    }
}
