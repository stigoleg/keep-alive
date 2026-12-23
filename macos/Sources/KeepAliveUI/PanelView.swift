import AppKit
import KeepAliveCore
import SwiftUI

/// What the panel cannot do itself.
public struct PanelActions {
    public var open: @MainActor (SettingsPage) -> Void
    public var quit: @MainActor () -> Void

    public init(open: @escaping @MainActor (SettingsPage) -> Void = { _ in }, quit: @escaping @MainActor () -> Void = {}) {
        (self.open, self.quit) = (open, quit)
    }
}

/// The window under the menu bar icon.
public struct PanelView: View {
    let model: KeepAliveModel
    let preferences: Preferences
    let actions: PanelActions
    /// The time to show, for previews; nil shows the real one.
    let now: Date?
    @State private var editor: LengthEditor.Kind?

    public init(model: KeepAliveModel, preferences: Preferences, actions: PanelActions, now: Date? = nil, editor: LengthEditor.Kind? = nil) {
        (self.model, self.preferences, self.actions, self.now) = (model, preferences, actions, now)
        _editor = State(initialValue: editor)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let now {
                HeaderView(model: model, now: now)
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { HeaderView(model: model, now: $0.date) }
            }
            if let request = model.pendingReplace {
                replace(request)
            } else if let problem = model.problem ?? model.configProblem {
                Callout(title: problem.message.sentence, detail: problem.hint.sentence) {
                    if model.problem == nil {
                        Button("Edit the file") { actions.open(.defaults) }
                    } else {
                        Button("Dismiss") { model.dismissProblem() }
                    }
                }
            } else if let snapshot = model.state.snapshot, snapshot.activity.state == "degraded" {
                Callout(title: snapshot.activity.reason.sentence, detail: snapshot.activity.hint) {
                    Button("Check…") { actions.open(.health) }
                }
            }
            if model.state.isRunning {
                RunningControls(model: model, preferences: preferences)
            } else {
                StartControls(model: model, preferences: preferences, editor: $editor)
            }
            Divider()
            SwitchesView(model: model, now: now)
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 320)
        .disabled(model.busy)
        .onChange(of: model.state.isRunning) { editor = nil }
        .task { await model.reloadConfig() }
    }

    private func replace(_ request: SessionRequest) -> some View {
        Callout(title: "Another keepalive is running",
                detail: model.state.isService
                    ? "The login service keeps this Mac awake. If you replace it, it stays stopped until you log in again or start it in Settings."
                    : "Replace it with this session?") {
            Button("Replace") { Task { await model.replaceOther() } }
            Button("Cancel") { model.cancelReplace() }
        }
    }

    private var footer: some View {
        HStack {
            Button("Settings…") { actions.open(.general) }.keyboardShortcut(",")
            Button("Run a command…") { actions.open(.command) }
            Spacer()
            Button("Quit") { actions.quit() }.keyboardShortcut("q")
                .help(model.state.isRunning && model.state.own ? "Quit and end this session" : "Quit KeepAlive")
        }
        .buttonStyle(.link)
        .foregroundStyle(.secondary)
        .font(.callout)
    }
}

extension String {
    /// Messages of the core start in lower case.
    var sentence: String { prefix(1).uppercased() + dropFirst() }
}

struct HeaderView: View {
    let model: KeepAliveModel
    let now: Date

    var body: some View {
        let state = model.state, mood = Wording.mood(state)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: mood.symbol)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(mood.color)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(Wording.headline(state)).font(.headline)
                    let line = subline(state)
                    if !line.isEmpty { Text(line).font(.callout).foregroundStyle(.secondary) }
                    let by = Wording.startedBy(state)
                    if !by.isEmpty { Text(by).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
                if let end = countdownEnd(state) {
                    Text(Wording.countdown(end.timeIntervalSince(now)))
                        .font(.system(size: 22, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .accessibilityLabel("Time left")
                }
            }
            if let start = state.snapshot?.start, let end = state.snapshot?.end, state.isRunning {
                ProgressView(value: min(1, max(0, end.timeIntervalSince(now) / max(1, end.timeIntervalSince(start)))))
                    .tint(mood.color)
                    .accessibilityHidden(true)
            }
        }
    }

    private func subline(_ state: CoreState) -> String {
        state.isRunning ? Wording.subline(state, now: now) : model.lastEnding ?? "This Mac sleeps as usual"
    }

    /// The session's end; in a pause, the end of the pause.
    private func countdownEnd(_ state: CoreState) -> Date? {
        guard let s = state.snapshot, s.running else { return nil }
        return s.paused == "user" ? s.pauseEnd : s.end
    }
}

struct RunningControls: View {
    let model: KeepAliveModel
    let preferences: Preferences
    @State private var settingEnd = false
    @State private var clock = ""

    var body: some View {
        let snapshot = model.state.snapshot
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                if snapshot?.paused == "user" {
                    Button { Task { await model.resume() } } label: { Label("Resume", systemImage: "play.fill") }
                        .buttonStyle(TileStyle(prominent: true))
                } else {
                    Menu {
                        Button("For 15 minutes") { Task { await model.pause(minutes: 15) } }
                        Button("For 1 hour") { Task { await model.pause(minutes: 60) } }
                        Button("For 2 hours") { Task { await model.pause(minutes: 120) } }
                        Button("Until I resume") { Task { await model.pause(minutes: nil) } }
                    } label: {
                        Label("Pause", systemImage: "pause.fill")
                    }
                    .menuStyle(.button)
                    .buttonStyle(TileStyle())
                    .help("Let this Mac sleep for a while")
                }
                Button { Task { await model.stop() } } label: { Label("Stop", systemImage: "stop.fill") }
                    .buttonStyle(TileStyle())
                    .help(model.state.isService ? "Stop the login service until you log in again" : "End this session")
            }
            if !model.state.isService { // it has no end time
                HStack(spacing: 8) {
                    Button("−15 min") { Task { await model.extend(minutes: -15) } }
                        .disabled(snapshot?.end == nil)
                        .accessibilityLabel("End 15 minutes earlier")
                    Button("+15 min") { Task { await model.extend(minutes: 15) } }
                        .accessibilityLabel("End 15 minutes later")
                    Button("End at…") {
                        clock = snapshot?.end.map { Wording.clock($0) }.flatMap { $0.count == 5 ? $0 : nil } ?? preferences.clock
                        settingEnd.toggle()
                    }
                    .buttonStyle(TileStyle(selected: settingEnd))
                }
                .buttonStyle(TileStyle())
                if settingEnd {
                    HStack {
                        ClockPicker(label: "End at", clock: $clock)
                        Spacer()
                        Button("Set") {
                            settingEnd = false
                            Task { await model.setEnd(clock: clock) }
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
    }
}

struct StartControls: View {
    let model: KeepAliveModel
    let preferences: Preferences
    @Binding var editor: LengthEditor.Kind?

    private static let quick = [("30 min", 30), ("1 hour", 60), ("2 hours", 120), ("4 hours", 240)]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { start(.untilStopped) } label: { Label("Keep awake until I stop it", systemImage: "play.fill") }
                .buttonStyle(TileStyle(prominent: true))
            HStack(spacing: 8) {
                ForEach(Self.quick, id: \.1) { name, minutes in
                    Button(name) { start(.duration(seconds: minutes * 60)) }
                }
            }
            .buttonStyle(TileStyle())
            kindRow([.duration, .clock, .hours])
            kindRow(model.config?.profiles.isEmpty == false ? [.app, .profile] : [.app])
            if let editor {
                LengthEditor(kind: editor, preferences: preferences, profiles: model.config?.profiles ?? [], start: start)
            }
        }
    }

    private func kindRow(_ kinds: [LengthEditor.Kind]) -> some View {
        HStack(spacing: 8) {
            ForEach(kinds, id: \.self) { kind in
                Button(kind.title) { editor = editor == kind ? nil : kind }
                    .buttonStyle(TileStyle(selected: editor == kind))
                    .accessibilityAddTraits(editor == kind ? .isSelected : [])
            }
        }
    }

    private func start(_ length: SessionLength) {
        preferences.remember(length)
        Task { await model.start(length) }
    }
}

/// The form for a length that needs more than a click.
public struct LengthEditor: View {
    public enum Kind: CaseIterable, Sendable {
        case duration, clock, hours, app, profile

        var title: String {
            switch self {
            case .duration: "For…"
            case .clock: "Until…"
            case .hours: "Work hours…"
            case .app: "While an app runs…"
            case .profile: "Profile…"
            }
        }
    }

    let kind: Kind
    @Bindable var preferences: Preferences
    let profiles: [String]
    let start: (SessionLength) -> Void
    @State private var process = ""

    public var body: some View {
        Group {
            switch kind {
            case .duration:
                row {
                    TextField("1h30m", text: $preferences.duration)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { startTyped() }
                        .accessibilityLabel("How long, such as 90 or 1h30m")
                    startButton(!preferences.duration.isEmpty) { startTyped() }
                }
            case .clock:
                row {
                    ClockPicker(label: "Until", clock: $preferences.clock)
                    Spacer()
                    startButton { start(.until(clock: preferences.clock)) }
                }
            case .hours:
                HStack(alignment: .bottom) {
                    HoursPicker(hours: $preferences.hours)
                    Spacer()
                    startButton { start(.workHours(preferences.hours.text)) }
                }
            case .app:
                row {
                    TextField("Program name or process id", text: $process).textFieldStyle(.roundedBorder).onSubmit { startProcess() }
                    Menu("Apps") {
                        ForEach(RunningApp.all()) { app in
                            Button { process = app.executable } label: {
                                if let icon = app.icon { Image(nsImage: icon) }
                                Text(app.name)
                            }
                        }
                    }
                    .fixedSize()
                    startButton(!process.trimmingCharacters(in: .whitespaces).isEmpty) { startProcess() }
                }
            case .profile:
                VStack(spacing: 6) {
                    ForEach(profiles, id: \.self) { name in
                        Button { start(.profile(name)) } label: { Label(name, systemImage: "play.fill") }.buttonStyle(TileStyle())
                    }
                }
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 8))
    }

    private func row(@ViewBuilder _ content: () -> some View) -> some View { HStack { content() } }

    private func startButton(_ enabled: Bool = true, _ action: @escaping () -> Void) -> some View {
        Button("Start", action: action).buttonStyle(.borderedProminent).disabled(!enabled)
    }

    private func startTyped() {
        let text = preferences.duration.filter { !$0.isWhitespace }
        if !text.isEmpty { start(.typed(text)) }
    }

    private func startProcess() {
        let name = process.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        start(Int32(name).map { .process(pid: $0) } ?? .whileRunning(name: name))
    }
}

/// An app with windows, named as keepalive looks for it.
struct RunningApp: Identifiable {
    var id: pid_t
    var name: String
    var executable: String
    var icon: NSImage?

    @MainActor
    static func all() -> [RunningApp] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, let name = app.localizedName, let file = app.executableURL?.lastPathComponent,
                  app.processIdentifier != getpid() else { return nil }
            let icon = app.icon?.copy() as? NSImage
            icon?.size = NSSize(width: 16, height: 16)
            return RunningApp(id: app.processIdentifier, name: name, executable: file, icon: icon)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// The settings that go with a session.
struct SwitchesView: View {
    let model: KeepAliveModel
    var now: Date?

    var body: some View {
        let snapshot = model.state.snapshot
        let running = model.state.isRunning
        VStack(alignment: .leading, spacing: 10) {
            row("Simulate activity", detail: running && snapshot?.active == true ? Wording.activity(snapshot!) : "Shows you as active in Teams and Slack",
                isOn: running ? snapshot?.active ?? false : model.options.active) { on in Task { await model.setActive(on) } }
            if running, snapshot?.active == true, snapshot?.activity.state != "degraded" {
                if let now {
                    ActivityGraph(bursts: model.bursts, now: now)
                } else {
                    TimelineView(.periodic(from: .now, by: 30)) { ActivityGraph(bursts: model.bursts, now: $0.date) }
                }
            }
            if running, !model.canChangeOptions {
                fixedOptions(snapshot)
            } else {
                row("Also tap Shift", detail: "For apps that ignore the pointer", isOn: model.options.shiftKey) { on in change { $0.shiftKey = on } }
                    .disabled(!(running ? snapshot?.active ?? false : model.options.active))
                row("Keep the display on", detail: "", isOn: model.options.keepDisplay) { on in change { $0.keepDisplay = on } }
                row("Stop at low battery", detail: "", isOn: model.options.batteryLimit) { on in change { $0.batteryLimit = on } }
                if model.options.batteryLimit {
                    HStack {
                        Text("At \(model.options.batteryLevel)%").foregroundStyle(.secondary)
                        Spacer()
                        Stepper("Battery limit", value: Binding { model.options.batteryLevel } set: { level in
                            change { $0.batteryLevel = level }
                        }, in: 5...95, step: 5)
                        .labelsHidden()
                    }
                    .font(.callout)
                }
            }
        }
    }

    /// What a session that this app cannot start again is set to.
    private func fixedOptions(_ s: Snapshot?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            fact("Display", s?.keepDisplay == true ? "stays on" : "may turn off")
            if let b = s?.battery, b.threshold > 0 {
                fact("Battery", "\(b.pause ? "pauses" : "stops") at \(b.threshold)%" + (b.available ? ", now \(b.percent)%" : ""))
            }
            if let hours = s?.schedule, !hours.isEmpty { fact("Work hours", hours) }
        }
        .font(.callout)
    }

    private func fact(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name)
            Spacer()
            Text(value).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func change(_ edit: @escaping (inout SessionOptions) -> Void) { Task { await model.change(edit) } }

    private func row(_ title: String, detail: String, isOn: Bool, set: @escaping (Bool) -> Void) -> some View {
        Toggle(isOn: Binding { isOn } set: { set($0) }) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
    }
}
