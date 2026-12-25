import AppKit
import KeepAliveCore
import SwiftUI

/// What the panel cannot do itself.
public struct PanelActions {
    public var open: @MainActor (WindowPage) -> Void
    public var quit: @MainActor () -> Void
    /// The panel follows the size of its content.
    public var resize: @MainActor (CGSize) -> Void

    public init(open: @escaping @MainActor (WindowPage) -> Void = { _ in }, quit: @escaping @MainActor () -> Void = {},
                resize: @escaping @MainActor (CGSize) -> Void = { _ in }) {
        (self.open, self.quit, self.resize) = (open, quit, resize)
    }
}

/// The panel under the menu bar icon.
public struct PanelView: View {
    public static let width: CGFloat = 348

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
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(alignment: .leading, spacing: 2) {
            if let now {
                HeroView(model: model, now: now)
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { HeroView(model: model, now: $0.date) }
            }
            notice
            if model.state.isRunning {
                RunningControls(model: model, preferences: preferences)
            } else {
                StartControls(model: model, preferences: preferences, editor: $editor)
            }
            FrameDivider()
            SwitchesView(model: model, now: now)
            FrameDivider()
            footer
        }
        .padding(8)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .disabled(model.busy)
        .framed(Theme.hex(for: model.state))
        .clipShape(shape)
        .overlay { shape.strokeBorder(.primary.opacity(0.12), lineWidth: 0.5) }
        // It is only there while it is in use, whichever app is in front.
        .environment(\.controlActiveState, .key)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { actions.resize($0) }
        .onChange(of: model.state.isRunning) { editor = nil }
        .task { await model.reloadConfig() }
    }

    @ViewBuilder
    private var notice: some View {
        Group {
            if model.pendingReplace != nil {
                Notice(title: "Another keepalive is running",
                       detail: model.state.isService
                           ? "The login service keeps this Mac awake. If you replace it, it stays stopped until you log in again or start it in the app’s window."
                           : "Replace it with this session?",
                       onFrame: true) {
                    Button("Replace") { Task { await model.replaceOther() } }.buttonStyle(MainButtonStyle())
                    Button("Cancel") { model.cancelReplace() }
                }
            } else if let problem = model.problem ?? model.configProblem {
                Notice(title: problem.message.sentence, detail: problem.hint.sentence, onFrame: true) {
                    if model.problem == nil {
                        Button("Show Settings") { actions.open(.defaults) }
                    } else {
                        Button("Dismiss") { model.dismissProblem() }
                    }
                }
            } else if let activity = model.state.snapshot?.activity, activity.state == "degraded" {
                Notice(title: activity.reason.sentence, detail: activity.hint, onFrame: true) {
                    Button("Check…") { actions.open(.health) }
                }
            }
        }
        .padding(.bottom, 6)
    }

    private var footer: some View {
        HStack(spacing: 2) {
            FrameButton("Settings", symbol: "gearshape") { actions.open(.defaults) }.keyboardShortcut(",")
            FrameButton("Run Command", symbol: "terminal") { actions.open(.command) }
            Button(action: actions.quit) { Image(systemName: "power").frame(maxWidth: .infinity) }
                .buttonStyle(FrameButtonStyle())
                .frame(width: 40)
                .keyboardShortcut("q")
                .help(model.state.isRunning && model.state.own ? "Quit and end this session" : "Quit KeepAlive")
                .accessibilityLabel("Quit KeepAlive")
        }
    }
}

/// Whether the Mac stays awake, and for how long.
struct HeroView: View {
    let model: KeepAliveModel
    let now: Date
    /// For the window: small, and nothing in it changes with the seconds.
    var isSmall = false
    @Environment(\.theme) private var theme

    var body: some View {
        let state = model.state
        let end = isSmall ? nil : countdownEnd(state)
        HStack(spacing: isSmall ? 10 : 14) {
            Orb(content: .symbol(symbol(state)), isFilled: state.isRunning && state.snapshot?.paused.isEmpty == true, size: isSmall ? 34 : 64,
                ring: isSmall ? nil : left(state), onFrame: true)
                .isFrameOrigin()
            VStack(alignment: .leading, spacing: 1) {
                Group {
                    if let end {
                        Text(Wording.countdown(end.timeIntervalSince(now))).font(.friendly(.largeTitle, .bold)).monospacedDigit()
                            .accessibilityLabel("Time left")
                            .accessibilityValue(Wording.short(end.timeIntervalSince(now)))
                    } else {
                        Text(Wording.headline(state)).font(.friendly(isSmall ? .headline : .title2, .bold))
                    }
                }
                .foregroundStyle(theme.onFrame.color)
                Group {
                    let note = note(state, hasCountdown: end != nil)
                    if !note.isEmpty { Text(note).font(isSmall ? .subheadline : .body) }
                    let by = Wording.startedBy(state)
                    if !by.isEmpty { Text(by).font(.subheadline) }
                }
                .foregroundStyle(theme.onFrameSecondary.color)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .accessibilityElement(children: .combine)
    }

    private func symbol(_ state: CoreState) -> String {
        switch Wording.mood(state) {
        case .paused: "pause.fill"
        case .problem where state.snapshot?.powerHold.isEmpty == true: "exclamationmark"
        case .awake, .problem: "cup.and.saucer.fill"
        case .idle: "cup.and.saucer"
        }
    }

    private func note(_ state: CoreState, hasCountdown: Bool) -> String {
        guard state.isRunning else { return model.lastEnding ?? "This Mac sleeps as usual" }
        let line = Wording.subline(state, now: now)
        return hasCountdown ? "\(Wording.headline(state)) \(line)" : line.sentence
    }

    /// How much of the session is left, from 0 to 1.
    private func left(_ state: CoreState) -> Double? {
        guard let s = state.snapshot, s.running, let start = s.start, let end = s.end else { return nil }
        return end.timeIntervalSince(now) / max(1, end.timeIntervalSince(start))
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
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                if snapshot?.paused == "user" {
                    Button { Task { await model.resume() } } label: { TileLabel("Resume", "play.fill") }
                } else {
                    Menu {
                        Button("For 15 Minutes") { Task { await model.pause(minutes: 15) } }
                        Button("For 1 Hour") { Task { await model.pause(minutes: 60) } }
                        Button("For 2 Hours") { Task { await model.pause(minutes: 120) } }
                        Button("Until I Resume") { Task { await model.pause(minutes: nil) } }
                    } label: {
                        TileLabel("Pause", "pause.fill")
                    }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .help("Let this Mac sleep for a while")
                }
                Button { Task { await model.stop() } } label: { TileLabel("Stop", "stop.fill") }
                    .help(model.state.isService ? "Stop the login service until you log in again" : "End this session")
                if !model.state.isService { // it has no end time
                    Button { Task { await model.extend(minutes: -15) } } label: { TileLabel("15 min", "minus") }
                        .disabled(snapshot?.end == nil)
                        .accessibilityLabel("End 15 minutes earlier")
                        .help("End 15 minutes earlier")
                    Button { Task { await model.extend(minutes: 15) } } label: { TileLabel("15 min", "plus") }
                        .accessibilityLabel("End 15 minutes later")
                        .help("End 15 minutes later")
                    Button {
                        clock = snapshot?.end.map { Wording.clock($0) }.flatMap { $0.count == 5 ? $0 : nil } ?? preferences.clock
                        settingEnd.toggle()
                    } label: {
                        TileLabel("End at…", "clock")
                    }
                    .buttonStyle(TileStyle(isSelected: settingEnd, height: 50))
                }
            }
            .buttonStyle(TileStyle(height: 50))
            if settingEnd {
                Card(padding: 10, onFrame: true) {
                    HStack {
                        ClockPicker(label: "End at", clock: $clock)
                        Spacer()
                        Button("Set") {
                            settingEnd = false
                            Task { await model.setEnd(clock: clock) }
                        }
                        .buttonStyle(MainButtonStyle())
                        .keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .padding(.bottom, 2)
    }
}

/// A symbol above its name.
private struct TileLabel: View {
    let title: String
    let symbol: String

    init(_ title: String, _ symbol: String) { (self.title, self.symbol) = (title, symbol) }

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).frame(height: 16)
            Text(title).font(.friendly(.subheadline, .medium))
        }
        .accessibilityElement(children: .combine)
    }
}

struct StartControls: View {
    let model: KeepAliveModel
    let preferences: Preferences
    @Binding var editor: LengthEditor.Kind?

    private static let quick = [("30 min", 30), ("1 hour", 60), ("2 hours", 120), ("4 hours", 240)]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            VStack(spacing: 6) {
                Button("Keep Awake") { start(.untilStopped) }
                    .buttonStyle(MainButtonStyle(fills: true))
                    .help("Until you stop it")
                HStack(spacing: 6) {
                    ForEach(Self.quick, id: \.1) { name, minutes in
                        Button(name) { start(.duration(seconds: minutes * 60)) }
                    }
                }
                .buttonStyle(TileStyle())
            }
                .padding(.bottom, 4)
            kinds([.duration, .clock])
            kinds([.hours, .app])
            if let editor {
                LengthEditor(kind: editor, preferences: preferences, start: start).padding(.vertical, 4)
            }
            if let profiles = model.config?.profiles, !profiles.isEmpty {
                FrameDivider()
                list(profiles)
            }
        }
    }

    private func kinds(_ kinds: [LengthEditor.Kind]) -> some View {
        HStack(spacing: 2) {
            ForEach(kinds, id: \.self) { kind in
                FrameButton(kind.title, symbol: kind.symbol, isSelected: editor == kind) { editor = editor == kind ? nil : kind }
            }
        }
    }

    @ViewBuilder
    private func list(_ profiles: [String]) -> some View {
        let rows = VStack(spacing: 2) {
            ForEach(profiles, id: \.self) { name in
                Button { start(.profile(name)) } label: {
                    HStack(spacing: 10) {
                        Orb(content: .letter(name), size: 24, onFrame: true).padding(.horizontal, -3)
                        Text(name).lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "play.fill").font(.caption).opacity(0.6).accessibilityHidden(true)
                    }
                }
                .buttonStyle(FrameButtonStyle(height: 36))
                .help("Start the profile \(name)")
                .accessibilityLabel("Start the profile \(name)")
            }
        }
        if profiles.count > 4 {
            // Half a row shows that there are more.
            ScrollView { rows }.frame(height: 3.5 * 38)
        } else {
            rows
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
        case duration, clock, hours, app

        var title: String {
            switch self {
            case .duration: "For…"
            case .clock: "Until…"
            case .hours: "Work Hours…"
            case .app: "While App Runs…"
            }
        }

        var symbol: String {
            switch self {
            case .duration: "timer"
            case .clock: "clock"
            case .hours: "calendar"
            case .app: "app.dashed"
            }
        }
    }

    let kind: Kind
    @Bindable var preferences: Preferences
    let start: (SessionLength) -> Void
    @State private var process = ""

    public var body: some View {
        Card(padding: 10, onFrame: true) {
            switch kind {
            case .duration:
                HStack {
                    TextField("1h30m", text: $preferences.duration)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { startTyped() }
                        .accessibilityLabel("How long, such as 90 or 1h30m")
                    startButton(!preferences.duration.isEmpty) { startTyped() }
                }
            case .clock:
                HStack {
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
                HStack {
                    TextField("Program or process id", text: $process).textFieldStyle(.roundedBorder).onSubmit { startProcess() }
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
            }
        }
    }

    private func startButton(_ enabled: Bool = true, _ action: @escaping () -> Void) -> some View {
        Button("Start", action: action).buttonStyle(MainButtonStyle()).disabled(!enabled)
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
    @Environment(\.theme) private var theme

    var body: some View {
        let snapshot = model.state.snapshot
        let running = model.state.isRunning
        let active = running ? snapshot?.active ?? false : model.options.active
        VStack(alignment: .leading, spacing: 0) {
            row("Simulate activity", "cursorarrow.motionlines",
                note: running && active ? Wording.activity(snapshot!) : "Shows you as active in Teams and Slack",
                isOn: active) { on in Task { await model.setActive(on) } }
            if running, active, snapshot?.activity.state != "degraded" {
                Group {
                    if let now {
                        ActivityGraph(bursts: model.bursts, now: now)
                    } else {
                        TimelineView(.periodic(from: .now, by: 30)) { ActivityGraph(bursts: model.bursts, now: $0.date) }
                    }
                }
                .padding(.leading, 38)
                .padding(.trailing, 10)
                .padding(.vertical, 6)
            }
            if running, !model.canChangeOptions {
                facts(snapshot)
            } else {
                if active {
                    row("Also tap Shift", "shift", isOn: model.options.shiftKey) { on in change { $0.shiftKey = on } }
                        .help("For apps that ignore the pointer")
                }
                row("Keep the display on", "display", isOn: model.options.keepDisplay) { on in change { $0.keepDisplay = on } }
                row("Stop at low battery", "battery.25percent", isOn: model.options.batteryLimit, level: batteryLevel) { on in
                    change { $0.batteryLimit = on }
                }
            }
        }
    }

    private var batteryLevel: Binding<Int>? {
        guard model.options.batteryLimit else { return nil }
        return Binding { model.options.batteryLevel } set: { level in change { $0.batteryLevel = level } }
    }

    /// What a session that this app cannot start again is set to.
    @ViewBuilder
    private func facts(_ s: Snapshot?) -> some View {
        fact("Display", "display", s?.keepDisplay == true ? "Stays on" : "May turn off")
        if let b = s?.battery, b.threshold > 0 {
            fact("Battery", "battery.25percent", "\(b.pause ? "Pauses" : "Stops") at \(b.threshold)%" + (b.available ? ", now \(b.percent)%" : ""))
        }
        if let hours = s?.schedule, !hours.isEmpty { fact("Work hours", "calendar", hours) }
    }

    private func fact(_ name: String, _ symbol: String, _ value: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 18).accessibilityHidden(true)
            Text(name)
            Spacer(minLength: 8)
            Text(value).fontWeight(.regular).foregroundStyle(theme.onFrameSecondary.color)
        }
        .modifier(FrameRow())
        .accessibilityElement(children: .combine)
    }

    private func change(_ edit: @escaping (inout SessionOptions) -> Void) { Task { await model.change(edit) } }

    private func row(_ title: String, _ symbol: String, note: String = "", isOn: Bool, level: Binding<Int>? = nil,
                     set: @escaping (Bool) -> Void) -> some View {
        let isOn = Binding { isOn } set: { set($0) }
        return HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                if !note.isEmpty { Text(note).font(.subheadline).foregroundStyle(theme.onFrameSecondary.color) }
            }
            .accessibilityHidden(true)
            Spacer(minLength: 8)
            if let level {
                HStack(spacing: 4) {
                    Text("\(level.wrappedValue)%").fontWeight(.regular).monospacedDigit().foregroundStyle(theme.onFrameSecondary.color)
                    Stepper("Battery limit", value: level, in: 5...95, step: 5).labelsHidden().controlSize(.small)
                }
            }
            FlatSwitch(isOn: isOn, onFrame: true)
                .accessibilityRepresentation { Toggle("\(title). \(note)", isOn: isOn).toggleStyle(.switch) }
        }
        .modifier(FrameRow())
    }
}

/// Text on the frame, in line with the buttons on it.
private struct FrameRow: ViewModifier {
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content
            .font(.friendly(.body, .medium))
            .foregroundStyle(theme.onFrame.color)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .frame(minHeight: 34)
    }
}
