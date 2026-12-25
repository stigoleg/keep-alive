import Foundation
import Testing
@testable import KeepAliveCore

/// These run the real keepalive binary: KEEPALIVE_TEST_CORE is its path.
/// Every test has its own runtime directory and config file, so a keepalive
/// that runs on this Mac is neither seen nor touched.
private let binary = ProcessInfo.processInfo.environment["KEEPALIVE_TEST_CORE"]

@MainActor
private final class Sandbox {
    let directory: URL
    let core: CoreBinary
    private var models: [KeepAliveModel] = []

    init(config: String = "") throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "ka-\(UInt32.random(in: 0...(.max)))")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = directory.appending(path: "keepalive/config.toml")
        if !config.isEmpty {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(config.utf8).write(to: file)
        }
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("KEEPALIVE_") }
        environment["KEEPALIVE_RUNTIME_DIR"] = directory.path
        environment["XDG_CONFIG_HOME"] = directory.path
        environment["HOME"] = directory.path // the log
        core = CoreBinary(url: URL(filePath: binary!), environment: environment)
    }

    func model() async throws -> KeepAliveModel {
        let m = KeepAliveModel(core: core)
        models.append(m)
        m.launch()
        try await wait("the core") { m.config != nil }
        return m
    }

    func close() {
        models.forEach { $0.quit() }
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
private func wait(_ what: String, _ done: () -> Bool) async throws {
    for _ in 0..<500 {
        if done() { return }
        try await Task.sleep(for: .milliseconds(20))
    }
    throw CoreError("timed out waiting for \(what)")
}

@MainActor
@Suite(.enabled(if: binary != nil, "set KEEPALIVE_TEST_CORE to a keepalive binary"))
struct CoreTests {
    private func with(_ config: String = "", _ body: (Sandbox) async throws -> Void) async throws {
        let box = try Sandbox(config: config)
        defer { box.close() }
        try await body(box)
    }

    @Test func aSession() async throws {
        try await with("active_keys = true\n") { box in
            let m = try await box.model()
            #expect(!m.version.isEmpty)
            #expect(m.options.shiftKey && !m.options.active)

            await m.start(.duration(seconds: 7200))
            #expect(m.problem == nil)
            try await wait("the session") { m.state.isRunning }
            #expect(m.state.own && m.state.snapshot?.mode == "duration" && m.canChangeOptions)

            await m.extend(minutes: 15)
            try await wait("the later end") { (m.state.snapshot?.remaining ?? 0) > 7200 }
            await m.pause(minutes: nil)
            try await wait("the pause") { m.state.snapshot?.paused == "user" }
            #expect(!m.canChangeOptions)
            await m.resume()
            try await wait("the end of the pause") { m.state.snapshot?.paused == "" }

            // Another switch starts it again, with the same end.
            let end = try #require(m.state.snapshot?.end)
            await m.change { $0.keepDisplay = false }
            try await wait("the new switch") { m.state.snapshot?.keepDisplay == false }
            #expect(abs(try #require(m.state.snapshot?.end).timeIntervalSince(end)) < 3)
            #expect(m.problem == nil)

            await m.stop()
            try await wait("the stop") { !m.state.isRunning }
            #expect(m.problem == nil && m.lastEnding == nil)
        }
    }

    /// Another switch starts the session again; its limits stay.
    @Test func changesKeepTheLimits() async throws {
        try await with { box in
            let m = try await box.model()
            let sleep = try Process.run(URL(filePath: "/bin/sleep"), arguments: ["600"])
            defer { sleep.terminate() }
            await m.start(.process(pid: sleep.processIdentifier))
            try await wait("the session") { m.state.isRunning }
            await m.extend(minutes: 30)
            try await wait("the end") { m.state.snapshot?.end != nil }
            for keepDisplay in [false, true] {
                await m.change { $0.keepDisplay = keepDisplay }
                try await wait("the switch") { m.state.snapshot?.keepDisplay == keepDisplay }
                #expect(m.problem == nil && m.state.snapshot?.end != nil)
            }
            sleep.terminate()
            try await wait("the end of the process") { !m.state.isRunning }
        }
    }

    @Test func whyItEnded() async throws {
        try await with { box in
            let m = try await box.model()
            let sleep = try Process.run(URL(filePath: "/bin/sleep"), arguments: ["1"])
            await m.start(.process(pid: sleep.processIdentifier))
            #expect(m.problem == nil)
            try await wait("the end") { m.lastEnding != nil }
            #expect(m.lastEnding?.hasPrefix("Ended: ") == true)
            #expect(!m.state.isRunning)
        }
    }

    @Test func errorsAreShown() async throws {
        try await with { box in
            let m = try await box.model()
            await m.start(.workHours("Foo 08:00"))
            #expect(m.problem?.message.contains("Foo") == true)
            await m.start(.untilStopped)
            #expect(m.problem == nil)
            await m.setEnd(clock: "25:99")
            #expect(m.problem != nil)
        }
    }

    @Test func anotherSession() async throws {
        try await with { box in
            let (first, second) = (try await box.model(), try await box.model())
            await first.start(.untilStopped)
            try await wait("the other one") { second.state.isRunning }
            #expect(!second.state.own && !second.canChangeOptions)
            await second.start(.duration(seconds: 3600))
            #expect(second.pendingReplace != nil && second.problem == nil)
            await second.replaceOther()
            #expect(second.problem == nil)
            try await wait("the replacement") { second.state.own && second.state.isRunning && !first.state.own }
        }
    }

    @Test func aSessionFromATerminal() async throws {
        try await with { box in
            let terminal = box.core.process(["--plain"])
            (terminal.standardInput, terminal.standardOutput, terminal.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice, FileHandle.nullDevice)
            try terminal.run()
            defer { terminal.terminate() }
            let m = try await box.model() // opened later
            try await wait("the session") { m.state.isRunning }
            #expect(!m.state.own && m.state.pid == Int(terminal.processIdentifier))
            #expect(Wording.startedBy(m.state) == "Started in a terminal")
            await m.stop()
            #expect(m.problem == nil)
            try await wait("its end") { !m.state.isRunning && !terminal.isRunning }
        }
    }

    @Test func quittingEndsTheSession() async throws {
        try await with { box in
            let (first, second) = (try await box.model(), try await box.model())
            await first.start(.untilStopped)
            try await wait("the session") { second.state.isRunning }
            first.quit()
            try await wait("its end") { !second.state.isRunning }
        }
    }

    @Test func configFile() async throws {
        try await with { box in
            let core = box.core
            var config = try await core.config()
            #expect(!config.found && config.profiles.isEmpty && config.bool("keep_display") == true)
            try await core.setConfig("active", "true")
            try await core.setConfig("active_idle", "5m")
            try await core.addProfile("work")
            try await core.setConfig("schedule", "Mon-Fri 08:00-16:00", profile: "work")
            config = try await core.config()
            #expect(config.found && config.profiles == ["work"])
            #expect(config.bool("active") == true && config.isSet("active") && config.string("active_idle") == "5m")
            #expect(config.string("schedule") == nil && !config.isSet("schedule"))
            config = try await core.config(profile: "work")
            #expect(config.isSet("schedule") && !config.isSet("active"))
            try await core.unsetConfig("active")
            #expect(try await core.config().bool("active") == false)
            await #expect(throws: CoreError.self) { try await core.setConfig("battery", "500") }
            try await core.removeProfile("work")
            #expect(try await core.config().profiles.isEmpty)
        }
    }

    /// Off in a profile is not the same as not set there.
    @Test func limitsAreOffInAProfile() async throws {
        try await with("battery = 30\nschedule = \"daily 08:00-16:00\"\nduration = \"2h\"\n[profiles.trip]\n") { box in
            for key in ["battery", "schedule", "duration"] {
                #expect(try await box.core.config(profile: "trip").settings[key]?.value != nil)
                try await box.core.saveConfig(key, "", profile: "trip")
                var config = try await box.core.config(profile: "trip")
                #expect(config.isSet(key) && config.int(key) == nil && config.string(key) == nil, "\(key)")
                try await box.core.saveConfig(key, nil, profile: "trip")
                config = try await box.core.config(profile: "trip")
                #expect(!config.isSet(key) && (config.int(key) != nil || config.string(key) != nil), "\(key)")
                try await box.core.saveConfig(key, "") // outside the profiles there is nothing to turn off
                #expect(try await !box.core.config().isSet(key))
            }
        }
    }

    @Test func editsAtTheSameTime() async throws {
        try await with { box in
            let m = try await box.model()
            // The last change of a setting stays, whatever else is saved.
            let edits = (10...30).map { level in m.edit { try await $0.saveConfig("battery", String(level)) } }
            async let a: Void = box.core.saveConfig("active", "true")
            async let b: Void = box.core.saveConfig("active_keys", "true")
            async let c: Void = box.core.addProfile("work")
            for edit in edits { try await edit.value }
            _ = try await (a, b, c)
            let config = try await box.core.config()
            #expect(config.int("battery") == 30 && config.bool("active") == true && config.bool("active_keys") == true)
            #expect(config.profiles == ["work"])
        }
    }

    @Test func aCommand() async throws {
        try await with { box in
            let runner = CommandRunner(core: box.core)
            try runner.start("echo out; echo err >&2; pwd; exit 3", in: "/", options: SessionOptions())
            try await wait("the command") { !runner.isRunning }
            #expect(runner.status == .ended(3))
            #expect(runner.output.contains("out\n") && runner.output.contains("err\n") && runner.output.contains("\n/\n"))
            #expect(throws: CoreError.self) { try runner.start("true", in: "/no/such/folder", options: SessionOptions()) }
        }
    }

    @Test func stoppingACommand() async throws {
        try await with { box in
            let runner = CommandRunner(core: box.core)
            // Two commands: the shell and what it runs both have to end.
            let polite = 5_000_000 + Int.random(in: 0..<1_000_000)
            try runner.start("sleep \(polite); echo not here", in: "/", options: SessionOptions())
            try await wait("the sleep") { isRunning("sleep \(polite)") }
            runner.stop()
            try await wait("its end") { !runner.isRunning }
            #expect(!isRunning("sleep \(polite)") && !runner.output.contains("not here\n"))

            let stubborn = polite + 1_000_000
            try runner.start("trap '' TERM; sleep \(stubborn); sleep \(stubborn)", in: "/", options: SessionOptions())
            try await wait("the sleep") { isRunning("sleep \(stubborn)") }
            runner.close(timeout: 0.5)
            try await wait("its end") { !runner.isRunning && !isRunning("sleep \(stubborn)") }
        }
    }

    /// Shells that go on with their next command when one is killed: none of
    /// them may get to start it.
    @Test func stoppingAStubbornCommand() async throws {
        try await with { box in
            let runner = CommandRunner(core: box.core)
            let nap = "sleep \(7_000_000 + Int.random(in: 0..<1_000_000))"
            try runner.start("trap '' TERM; for i in $(seq 20); do (while :; do \(nap); done) & done; wait", in: "/", options: SessionOptions())
            try await wait("the loops") { isRunning(nap) }
            runner.stop()
            runner.stop()
            try await wait("their end") { !runner.isRunning && !isRunning(nap) }
        }
    }

    private func isRunning(_ command: String) -> Bool {
        let p = Process()
        p.executableURL = URL(filePath: "/usr/bin/pgrep")
        p.arguments = ["-fx", command]
        p.standardOutput = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    @Test func reports() async throws {
        try await with { box in
            // Reads the real login service and checks; changes nothing.
            _ = try await box.core.serviceStatus()
            let report = try await box.core.doctor()
            #expect(!report.sections.isEmpty && report.sections.allSatisfy { !$0.checks.isEmpty })
        }
    }
}
