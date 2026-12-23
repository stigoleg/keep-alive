import KeepAliveCore
import SwiftUI

public enum SettingsPage: String, CaseIterable, Identifiable, Sendable {
    case general, defaults, profiles, service, command, health

    public var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .defaults: "Session defaults"
        case .profiles: "Profiles"
        case .service: "Login service"
        case .command: "Run a command"
        case .health: "Health check"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .defaults: "slider.horizontal.3"
        case .profiles: "rectangle.stack"
        case .service: "power"
        case .command: "terminal"
        case .health: "stethoscope"
        }
    }
}

/// Which page the window shows; the panel changes it too.
@MainActor
@Observable
public final class SettingsNavigation {
    public var page: SettingsPage

    public init(_ page: SettingsPage = .general) { self.page = page }
}

public struct SettingsView: View {
    let model: KeepAliveModel
    let preferences: Preferences
    let runner: CommandRunner
    @Bindable var navigation: SettingsNavigation
    let system: SystemServices

    public init(model: KeepAliveModel, preferences: Preferences, runner: CommandRunner, navigation: SettingsNavigation, system: SystemServices) {
        (self.model, self.preferences, self.runner, self.navigation, self.system) = (model, preferences, runner, navigation, system)
    }

    public var body: some View {
        NavigationSplitView {
            List(SettingsPage.allCases, selection: Binding { navigation.page } set: { navigation.page = $0 ?? navigation.page }) { page in
                Label(page.title, systemImage: page.symbol).tag(page)
            }
            .navigationSplitViewColumnWidth(190)
        } detail: {
            detail(navigation.page).navigationTitle(navigation.page.title)
        }
        .frame(minWidth: 680, minHeight: 460)
    }

    @ViewBuilder
    func detail(_ page: SettingsPage) -> some View {
        switch page {
        case .general: GeneralPage(model: model, preferences: preferences, system: system)
        case .defaults: DefaultsPage(model: model)
        case .profiles: ProfilesPage(model: model)
        case .service: ServicePage(model: model, system: system)
        case .command: CommandPage(model: model, preferences: preferences, runner: runner)
        case .health: HealthPage(core: model.core)
        }
    }
}

/// What the app asks of macOS; previews and tests use a stand-in.
@MainActor
public struct SystemServices {
    public var opensAtLogin: () -> Bool
    public var setOpensAtLogin: (Bool) throws -> Void
    /// Why macOS would lose track of the app where it is now, or empty.
    public var locationProblem: String

    public init(opensAtLogin: @escaping () -> Bool = { false }, setOpensAtLogin: @escaping (Bool) throws -> Void = { _ in },
                locationProblem: String = "") {
        (self.opensAtLogin, self.setOpensAtLogin, self.locationProblem) = (opensAtLogin, setOpensAtLogin, locationProblem)
    }
}

/// The text under a section.
struct Footnote: View {
    var text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).foregroundStyle(.secondary).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Shows a failure of the page's last action.
struct ProblemRow: View {
    var problem: CoreError?

    var body: some View {
        if let problem { Callout(title: problem.message.sentence, detail: problem.hint.sentence) }
    }
}

struct GeneralPage: View {
    let model: KeepAliveModel
    @Bindable var preferences: Preferences
    let system: SystemServices
    @State private var opensAtLogin = false
    @State private var problem: CoreError?

    var body: some View {
        Form {
            Section {
                Toggle("Open KeepAlive when you log in", isOn: Binding { opensAtLogin } set: { on in
                    do {
                        try system.setOpensAtLogin(on)
                        problem = nil
                    } catch {
                        problem = CoreError("macOS did not change the login item: \(error.localizedDescription)")
                    }
                    opensAtLogin = system.opensAtLogin()
                })
                .disabled(!system.locationProblem.isEmpty)
                Picker("When KeepAlive opens", selection: $preferences.onOpen) {
                    Text("Do nothing").tag(Preferences.OnOpen.nothing)
                    Text("Keep awake until stopped").tag(Preferences.OnOpen.untilStopped)
                    Text("Start the last session again").tag(Preferences.OnOpen.last)
                    ForEach(profiles, id: \.self) { Text("Start the profile \($0)").tag(Preferences.OnOpen.profile($0)) }
                }
                ProblemRow(problem: problem)
                if !system.locationProblem.isEmpty { Callout(title: system.locationProblem) }
            } footer: {
                Footnote("To keep this Mac awake without the app, use the login service.")
            }
            Section("Menu bar") {
                Toggle("Show the time left next to the icon", isOn: $preferences.showsTime)
            }
            Section("About") {
                LabeledContent("Version", value: model.version.isEmpty ? "–" : model.version)
                LabeledContent("Project") { Link("github.com/stigoleg/keep-alive", destination: URL(string: "https://github.com/stigoleg/keep-alive")!) }
            }
        }
        .formStyle(.grouped)
        .onAppear { opensAtLogin = system.opensAtLogin() }
    }

    /// The profiles, with the chosen one even when it is gone from the file.
    private var profiles: [String] {
        var names = model.config?.profiles ?? []
        if case .profile(let name) = preferences.onOpen, !names.contains(name) { names.append(name) }
        return names
    }
}

struct DefaultsPage: View {
    let model: KeepAliveModel

    var body: some View {
        ConfigForm(model: model, profile: "") {}
    }
}

struct ProfilesPage: View {
    let model: KeepAliveModel
    @State private var selected: String?
    @State private var newName = ""
    @State private var adding = false
    @State private var removing = false
    @State private var problem: CoreError?

    init(model: KeepAliveModel, selected: String? = nil) {
        self.model = model
        _selected = State(initialValue: selected)
    }

    var body: some View {
        let profiles = model.config?.profiles ?? []
        Group {
            if let name = current(profiles) {
                ConfigForm(model: model, profile: name) { toolbar(profiles) }.id(name)
            } else {
                ContentUnavailableView {
                    Label("No profiles", systemImage: "rectangle.stack")
                } description: {
                    Text("A profile is a set of settings with a name, such as work hours with activity simulation. Start it with one click, or in a terminal with keepalive --profile.")
                } actions: {
                    Button("New profile…") { adding = true }
                    ProblemRow(problem: problem)
                }
            }
        }
        .alert("New profile", isPresented: $adding) {
            TextField("Name", text: $newName)
            Button("Create") { add() }
            Button("Cancel", role: .cancel) { newName = "" }
        } message: {
            Text("Give it a short name, such as work.")
        }
        .confirmationDialog("Remove the profile \(current(profiles) ?? "")?", isPresented: $removing) {
            Button("Remove", role: .destructive) { if let name = current(profiles) { remove(name) } }
        } message: {
            Text("Its settings are deleted from the config file.")
        }
        .task { await model.reloadConfig() }
    }

    @ViewBuilder
    private func toolbar(_ profiles: [String]) -> some View {
        Section {
            Picker("Profile", selection: Binding { current(profiles) ?? "" } set: { selected = $0 }) {
                ForEach(profiles, id: \.self) { Text($0).tag($0) }
            }
            HStack {
                Button("Start it") { if let name = current(profiles) { Task { await model.start(.profile(name)) } } }
                    .disabled(model.state.isRunning && !model.state.own)
                Spacer()
                Button("New profile…") { adding = true }
                Button("Remove…") { removing = true }
            }
            ProblemRow(problem: problem)
        }
    }

    private func current(_ profiles: [String]) -> String? {
        selected.flatMap { profiles.contains($0) ? $0 : nil } ?? profiles.first
    }

    private func add() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        newName = ""
        guard !name.isEmpty else { return }
        attempt {
            try await model.core.addProfile(name)
            selected = name
        }
    }

    private func remove(_ name: String) {
        attempt {
            try await model.core.removeProfile(name)
            selected = nil
        }
    }

    private func attempt(_ work: @escaping () async throws -> Void) {
        Task {
            do {
                try await work()
                problem = nil
            } catch {
                problem = CoreError(error)
            }
            await model.reloadConfig()
        }
    }
}

extension CoreError {
    init(_ error: Error) { self = error as? CoreError ?? CoreError(error.localizedDescription) }
}

/// Edits the config file: a profile, or what every session starts from.
/// Every change is saved at once; the core checks and writes it.
struct ConfigForm<Header: View>: View {
    let model: KeepAliveModel
    let profile: String
    let header: Header
    @State private var config: CoreConfig?
    @State private var problem: CoreError?

    init(model: KeepAliveModel, profile: String, @ViewBuilder header: () -> Header) {
        (self.model, self.profile, self.header) = (model, profile, header())
    }

    var body: some View {
        Form {
            header
            if let problem { ProblemRow(problem: problem) }
            if let config {
                Section {
                    entry("duration", "Duration", "such as 90 or 2h30m; empty for no limit", config)
                    HoursRow(text: config.string("schedule") ?? "", set: { save("schedule", $0) }).modifier(reset("schedule", config))
                    BatteryRow(level: config.int("battery"), set: { save("battery", $0) }).modifier(reset("battery", config))
                    toggle("keep_display", "Keep the display on", config)
                } header: {
                    Text("Session")
                } footer: {
                    if profile.isEmpty {
                        Footnote("The panel uses its own duration, work hours and battery limit. These apply in a terminal and to the login service.")
                    } else {
                        Footnote("What this profile does not set comes from the session defaults.")
                    }
                }
                Section("Activity simulation") {
                    toggle("active", "Simulate activity", config)
                    toggle("active_keys", "Also tap Shift", config)
                    entry("active_idle", "Start when away for", "at least 10s", config)
                    entry("active_interval", "Time between moves", "on average; at least 5s", config)
                }
                Section("Reports") {
                    toggle("notify", "Notify when a session ends on its own", config, whenUnset: true)
                    toggle("log", "Write a log file", config)
                    entry("log_file", "Log file", model.core.logFile.path.abbreviated, config)
                }
                Section {
                    LabeledContent("Config file") {
                        HStack {
                            Text(config.path.abbreviated).textSelection(.enabled)
                            Button("Show") { reveal(config) }.disabled(!config.found)
                        }
                    }
                }
            } else if problem == nil {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .formStyle(.grouped)
        .task(id: profile) { await load() }
    }

    private func entry(_ key: String, _ title: String, _ prompt: String, _ config: CoreConfig) -> some View {
        EntryRow(title: title, prompt: prompt, text: config.string(key) ?? "", set: { save(key, $0) }).modifier(reset(key, config))
    }

    private func toggle(_ key: String, _ title: String, _ config: CoreConfig, whenUnset: Bool = false) -> some View {
        Toggle(title, isOn: Binding { config.bool(key) ?? whenUnset } set: { save(key, String($0)) }).modifier(reset(key, config))
    }

    private func reset(_ key: String, _ config: CoreConfig) -> ResetMenu {
        ResetMenu(isSet: config.isSet(key), profile: !profile.isEmpty) { save(key, nil) }
    }

    private func load() async {
        do {
            config = try await model.core.config(profile: profile)
        } catch {
            problem = CoreError(error)
        }
    }

    /// nil and an empty text take the setting out of the file.
    private func save(_ key: String, _ value: String?) {
        Task {
            do {
                if let value, !value.isEmpty {
                    try await model.core.setConfig(key, value, profile: profile)
                } else {
                    try await model.core.unsetConfig(key, profile: profile)
                }
                problem = nil
            } catch {
                problem = CoreError(error)
            }
            await load()
            await model.reloadConfig(resetOptions: profile.isEmpty)
        }
    }

    private func reveal(_ config: CoreConfig) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: config.path)])
    }
}

extension String {
    var abbreviated: String { (self as NSString).abbreviatingWithTildeInPath }
}

/// Marks a setting that is set here, with a button that takes it out.
private struct ResetMenu: ViewModifier {
    var isSet: Bool
    var profile: Bool
    var reset: () -> Void

    func body(content: Content) -> some View {
        HStack(spacing: 6) {
            content
            Button(action: reset) { Image(systemName: "arrow.uturn.backward") }
                .buttonStyle(.borderless)
                .help(profile ? "Use the session default" : "Use the built-in default")
                .accessibilityLabel(profile ? "Use the session default" : "Use the built-in default")
                .opacity(isSet ? 1 : 0)
                .disabled(!isSet)
        }
    }
}

/// A text that is saved when the user is done with it.
private struct EntryRow: View {
    var title: String
    var prompt: String
    var text: String
    var set: (String) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: $draft, prompt: Text(prompt))
            .focused($focused)
            .onSubmit(commit)
            .onChange(of: focused) { if !focused { commit() } }
            .onChange(of: text, initial: true) { draft = text }
    }

    private func commit() {
        let new = draft.trimmingCharacters(in: .whitespaces)
        if new != text { set(new) }
    }
}

private struct BatteryRow: View {
    var level: Int?
    var set: (String) -> Void

    var body: some View {
        LabeledContent("Stop at low battery") {
            HStack {
                if let level {
                    Stepper("\(level)%", value: Binding { level } set: { set(String($0)) }, in: 5...95, step: 5)
                }
                Toggle("Stop at low battery", isOn: Binding { level != nil } set: { set($0 ? "20" : "") }).labelsHidden().toggleStyle(.switch).controlSize(.mini)
            }
        }
    }
}

/// Work hours: the picker when it can show them, else their text.
private struct HoursRow: View {
    var text: String
    var set: (String) -> Void
    @State private var draft = SimpleHours()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Only during work hours", isOn: Binding { !text.isEmpty } set: { set($0 ? SimpleHours().text : "") })
            if let hours = SimpleHours(text) {
                HoursPicker(hours: $draft)
                    .onAppear { draft = hours }
                    .onChange(of: text) { if let new = SimpleHours(text) { draft = new } }
                    .onChange(of: draft) { if draft.text != SimpleHours(text)?.text { set(draft.text) } }
            }
            if !text.isEmpty {
                EntryRow(title: "As text", prompt: "Mon-Fri 08:00-16:00; Sat 10:00-12:00", text: text, set: set).font(.callout)
            }
        }
    }
}
