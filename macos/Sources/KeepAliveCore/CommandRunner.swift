import Foundation
import Observation

/// Runs a shell command with `keepalive run`, which keeps the Mac awake until
/// the command ends, also beside a session.
@MainActor
@Observable
public final class CommandRunner {
    public enum Status: Equatable, Sendable {
        case ready, running, stopping
        case ended(Int32)
    }

    public private(set) var status = Status.ready
    /// What the command and keepalive print; only the end of a long output.
    public private(set) var output = ""
    public static let outputLimit = 200_000

    private let core: CoreBinary
    @ObservationIgnored private var process: Process?

    public init(core: CoreBinary) { self.core = core }

    public var isRunning: Bool { process != nil }

    public func start(_ command: String, in folder: String, options: SessionOptions) throws {
        guard process == nil else { return }
        // A login shell, so that the command finds what it finds in a terminal.
        let shell = core.environment["SHELL"] ?? "/bin/zsh"
        let p = core.process(["run"] + options.arguments + ["--", shell, "-lc", command])
        p.currentDirectoryURL = URL(filePath: folder)
        let pipe = Pipe()
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = pipe
        p.standardError = pipe
        do {
            try p.run()
        } catch {
            throw CoreError("cannot run the command: \(error.localizedDescription)", hint: "check that the folder exists")
        }
        process = p
        status = .running
        output = ""
        let chunks = pipe.fileHandleForReading.chunkStream()
        Task { [weak self] in
            var decoder = UTF8Decoder()
            for await chunk in chunks { self?.append(decoder.decode(chunk)) }
            await Task.detached { p.waitUntilExit() }.value
            self?.process = nil
            self?.status = .ended(p.terminationStatus)
        }
    }

    private func append(_ text: String) {
        output += text
        if output.utf8.count > Self.outputLimit { output = String(output.suffix(Self.outputLimit / 2)) }
    }

    /// Asks the command to end; a second call ends it at once.
    public func stop() {
        guard let process else { return }
        if status == .stopping {
            killCommand(of: process.processIdentifier)
        } else {
            status = .stopping
            process.terminate() // keepalive passes it on to the command
        }
    }

    /// Ends the command before the app quits.
    public func close(timeout: TimeInterval = 3) {
        guard let process else { return }
        stop()
        let deadline = Date.now.addingTimeInterval(timeout)
        while process.isRunning, Date.now < deadline { usleep(10_000) }
        if process.isRunning { stop() }
    }

    /// Ends everything the command started. keepalive ends with its command,
    /// so it is only killed when there is none: without it, nothing would find
    /// the command any more.
    private func killCommand(of keepalive: pid_t) {
        let command = descendants(of: keepalive)
        guard !command.isEmpty else {
            kill(keepalive, SIGKILL)
            return
        }
        var groups = Set(command.map { getpgid($0) }.filter { $0 > 1 && $0 != getpgrp() })
        command.forEach { kill($0, SIGKILL) }
        // A shell can start its next command before the signal reaches it,
        // and that one is missed: again, until the groups are empty.
        for _ in 0..<100 where !groups.isEmpty {
            groups = groups.filter { kill(-$0, SIGKILL) == 0 }
            usleep(2_000)
        }
    }

    /// Parents come before their children.
    private func descendants(of pid: pid_t) -> [pid_t] {
        var children = [pid_t](repeating: 0, count: 512)
        let n = Int(proc_listchildpids(pid, &children, Int32(children.count * MemoryLayout<pid_t>.size)))
        return children.prefix(max(0, min(n, children.count))).filter { $0 > 0 }.flatMap { [$0] + descendants(of: $0) }
    }
}

/// Decodes UTF-8 that arrives in pieces.
struct UTF8Decoder {
    private var rest = Data()

    mutating func decode(_ data: Data) -> String {
        rest.append(data)
        // Keep back at most three bytes of a character that is not whole yet.
        var keep = 0
        for back in 1...3 where back <= rest.count {
            let byte = rest[rest.endIndex - back]
            if byte & 0xC0 == 0x80 { continue }
            let length = byte >= 0xF0 ? 4 : byte >= 0xE0 ? 3 : byte >= 0xC0 ? 2 : 1
            keep = length > back ? back : 0
            break
        }
        let text = String(decoding: rest.dropLast(keep), as: UTF8.self)
        rest = Data(rest.suffix(keep))
        return text
    }
}

extension FileHandle {
    /// What is read until the other end closes.
    func chunkStream() -> AsyncStream<Data> {
        AsyncStream { continuation in
            Thread.detachNewThread {
                while true {
                    let chunk = self.availableData
                    if chunk.isEmpty { break }
                    continuation.yield(chunk)
                }
                continuation.finish()
            }
        }
    }
}
