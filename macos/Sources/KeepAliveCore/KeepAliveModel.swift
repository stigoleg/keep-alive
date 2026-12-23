import Foundation
import Observation

/// Everything the panel shows and does.
@MainActor
@Observable
public final class KeepAliveModel {
    public private(set) var state = CoreState()
    /// What happened last, for "Ended: battery low".
    public private(set) var lastEnding: String?
    /// When the pointer moved, newest last, for the graph.
    public private(set) var bursts: [Date] = []
    public private(set) var busy = false
    /// The last failure, until it is dismissed or something else works.
    public var problem: CoreError?
    /// A session that did not start because another keepalive runs.
    public private(set) var pendingReplace: SessionRequest?
    public private(set) var config: CoreConfig?
    public private(set) var configProblem: CoreError?
    public private(set) var version = ""
    public var options = SessionOptions()

    public let core: CoreBinary
    /// Shows a notification of the core.
    @ObservationIgnored public var notify: (_ title: String, _ body: String) -> Void = { _, _ in }
    /// Called once the core is up, for starting something at launch.
    @ObservationIgnored public var onReady: () -> Void = {}

    @ObservationIgnored private var bridge: Bridge?
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var restarts = 0
    /// How the app's own session was started, to start it again with other
    /// switches.
    private var current: SessionRequest?

    public init(core: CoreBinary) { self.core = core }

    /// A model that shows a state and starts no session, for pictures.
    public init(preview state: CoreState, config: CoreConfig? = nil, bursts: [Date] = [], problem: CoreError? = nil, ending: String? = nil,
                options: SessionOptions = SessionOptions(), current: SessionRequest? = nil, pendingReplace: SessionRequest? = nil,
                core: CoreBinary = CoreBinary(url: URL(filePath: "/usr/bin/false"))) {
        self.core = core
        closed = true
        (self.state, self.config, self.bursts, self.problem, lastEnding) = (state, config, bursts, problem, ending)
        (self.options, self.current, self.pendingReplace) = (options, current, pendingReplace)
        version = "2.1.0"
    }

    // MARK: The core

    public func launch() {
        guard bridge == nil, !closed else { return }
        do {
            bridge = try Bridge(core) { [weak self] output in self?.receive(output) }
        } catch {
            fail(error)
        }
    }

    /// Ends the app's own session, if any; the app is about to quit.
    public func quit() {
        closed = true
        bridge?.close()
        bridge = nil
    }

    private func receive(_ output: Bridge.Output) {
        switch output {
        case .message(.hello(let protocolVersion, let version)):
            self.version = version
            if protocolVersion != BridgeMessage.protocolVersion {
                problem = CoreError("the keepalive inside the app does not belong to it", hint: "install the app again")
            }
            Task {
                await reloadConfig(resetOptions: true)
                onReady()
            }
        case .message(.state(let state, let event)):
            receive(state, event)
        case .message(.notice(let title, let body)):
            notify(title, body)
        case .message(.reply):
            break
        case .ended:
            bridge = nil
            state = CoreState()
            guard !closed else { return }
            problem = CoreError("keepalive ended unexpectedly", hint: restarts < 3 ? "" : "see its log, or quit and open the app again")
            guard restarts < 3 else { return }
            restarts += 1
            Task {
                try? await Task.sleep(for: .seconds(restarts))
                launch()
            }
        }
    }

    private func receive(_ new: CoreState, _ event: SessionEvent?) {
        let old = state
        state = new
        if new.isRunning {
            lastEnding = nil
            if !old.isRunning || old.pid != new.pid || old.snapshot?.startedAt != new.snapshot?.startedAt { bursts = [] }
        } else {
            current = nil
        }
        if let burst = new.snapshot?.activity.lastBurst.flatMap(Timestamp.parse), burst != bursts.last {
            bursts = (bursts + [burst]).suffix(200)
        }
        // "stopping" comes first and always, and "stopped" says more.
        if let event, event.type == "stopped" || event.type == "stopping" {
            lastEnding = Wording.ending(event)
        }
    }

    /// The profile that the app's own session runs with, or nil.
    public var runningProfile: String? {
        guard state.isRunning, state.own, case .profile(let name)? = current?.length else { return nil }
        return name
    }

    // MARK: Actions

    public func start(_ length: SessionLength, replace: Bool = false) async {
        await start(SessionRequest(length, options), replace: replace)
    }

    public func replaceOther() async {
        guard let request = pendingReplace else { return }
        await start(request, replace: true)
    }

    public func cancelReplace() { pendingReplace = nil }

    private func start(_ request: SessionRequest, replace: Bool) async {
        pendingReplace = nil
        do {
            busy = true
            defer { busy = false }
            try await send(BridgeRequest(cmd: "start", args: request.arguments, replace: replace))
            current = request
            problem = nil
        } catch let error as CoreError where error.isRunningElsewhere {
            pendingReplace = request
        } catch {
            fail(error)
        }
    }

    public func stop() async { await act(BridgeRequest(cmd: "stop")) }
    /// nil pauses until resume.
    public func pause(minutes: Int?) async { await act(BridgeRequest(cmd: "pause", seconds: minutes.map { $0 * 60 })) }
    public func resume() async { await act(BridgeRequest(cmd: "resume")) }
    public func extend(minutes: Int) async { await act(BridgeRequest(cmd: "extend", seconds: minutes * 60)) }
    public func setEnd(clock: String) async { await act(BridgeRequest(cmd: "set_end", clock: clock)) }

    /// Whether the switches of the running session, other than activity, can
    /// change: the core takes them at the start, so the session starts again,
    /// which only makes sense for the app's own one.
    public var canChangeOptions: Bool {
        guard state.isRunning else { return true }
        guard state.own, let current, state.snapshot?.paused.isEmpty == true else { return false }
        if case .profile = current.length { return false }
        return true
    }

    public func setActive(_ on: Bool) async {
        if state.own || !state.isRunning { options.active = on }
        if state.isRunning { await act(BridgeRequest(cmd: "set_active", active: on)) }
    }

    /// Changes the switches, and starts the running session again with them.
    public func change(_ edit: (inout SessionOptions) -> Void) async {
        guard canChangeOptions else { return }
        edit(&options)
        guard state.isRunning, let current else { return }
        // Keep the end, also when it was moved.
        let left = state.snapshot?.end.map { max(60, Int($0.timeIntervalSinceNow.rounded(.up))) }
        await start(SessionRequest(current.length, options, endsIn: left), replace: false)
    }

    public func dismissProblem() { problem = nil }

    private func act(_ request: BridgeRequest) async {
        do {
            try await send(request)
            problem = nil
        } catch {
            fail(error)
        }
    }

    private func send(_ request: BridgeRequest) async throws {
        guard let bridge else { throw CoreError("keepalive is not running inside the app", hint: "quit and open the app again") }
        try await bridge.request(request)
    }

    func fail(_ error: Error) {
        problem = error as? CoreError ?? CoreError(error.localizedDescription)
    }

    // MARK: Config file

    @ObservationIgnored private var lastEdit: Task<Void, Error>?

    /// Changes the config file once the edits before this one are done, so
    /// that the last change of a setting is the one that stays.
    public func edit(_ change: @escaping @Sendable (CoreBinary) async throws -> Void) -> Task<Void, Error> {
        let (core, before) = (core, lastEdit)
        let edit = Task {
            _ = await before?.result
            try await change(core)
        }
        lastEdit = edit
        return edit
    }

    /// Reads the config file again; resetOptions takes the switches from it.
    public func reloadConfig(resetOptions: Bool = false) async {
        do {
            let config = try await core.config()
            self.config = config
            configProblem = nil
            if resetOptions, !state.isRunning { options = SessionOptions(config) }
        } catch {
            configProblem = error as? CoreError ?? CoreError(error.localizedDescription)
        }
    }
}
