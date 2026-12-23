import AppKit
import KeepAliveCore
import SwiftUI

/// Edits the config file: a profile, or what every session starts from.
/// Every change is saved at once; the core checks and writes it.
struct ConfigPage: View {
    let model: KeepAliveModel
    let navigation: WindowNavigation
    /// Empty for the defaults.
    let profile: String
    @State private var config: CoreConfig?
    @State private var problem: CoreError?
    @State private var confirmsRemoval = false

    init(model: KeepAliveModel, navigation: WindowNavigation, profile: String) {
        (self.model, self.navigation, self.profile) = (model, navigation, profile)
        _config = State(initialValue: profile.isEmpty ? model.config : nil) // shown until it is read again
    }

    private var isRunning: Bool { model.state.isRunning && model.runningProfile == profile }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if profile.isEmpty {
                PageHeader(title: "Session Defaults", note: "What a session starts with when nothing else is chosen.")
            } else {
                PageHeader(title: profile, note: status, orb: Orb(content: .letter(profile), isFilled: isRunning, size: 64)) {
                    Group {
                        if isRunning {
                            Button("Stop") { Task { await model.stop() } }
                        } else {
                            Button("Start") { Task { await model.start(.profile(profile)) } }
                                .buttonStyle(MainButtonStyle())
                                .disabled(model.state.isRunning && !model.state.own)
                                .keyboardShortcut(.return, modifiers: .command)
                        }
                    }
                    .controlSize(.large)
                }
            }
            Form {
                if let problem = problem ?? model.problem { ProblemRow(problem: problem) }
                if let config {
                    rows(config)
                } else if problem == nil {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .formStyle(.grouped)
        }
        .task(id: profile) { await load() }
        .confirmationDialog("Remove the profile “\(profile)”?", isPresented: $confirmsRemoval) {
            Button("Remove", role: .destructive, action: remove)
        } message: {
            Text("Its settings are deleted from the config file.")
        }
    }

    private var status: String {
        if isRunning { return "\(Wording.headline(model.state)) \(Wording.subline(model.state))" }
        if model.state.isRunning, !model.state.own { return "Not running. Stop the other session first to start it." }
        return "Not running"
    }

    @ViewBuilder
    private func rows(_ config: CoreConfig) -> some View {
        Section {
            entry("duration", "Duration", "90 or 2h30m; empty for no limit", config)
            HoursRow(label: label("schedule", "Only during work hours", config), text: config.string("schedule") ?? "") { save("schedule", $0) }
            BatteryRow(label: label("battery", "Stop at low battery", config), level: config.int("battery")) { save("battery", $0) }
            toggle("keep_display", "Keep the display on", config)
        } footer: {
            Footnote(profile.isEmpty
                ? "The switches in the panel start from these settings. Duration and work hours apply in a terminal and to the login service."
                : "What this profile does not set comes from the session defaults.")
        }
        Section("Activity Simulation") {
            toggle("active", "Simulate activity", note: "Shows you as active in Teams and Slack.", config)
            toggle("active_keys", "Also tap Shift", note: "For apps that ignore the pointer.", config)
            entry("active_idle", "Start when away for", "at least 10s", config)
            entry("active_interval", "Time between moves", "on average; at least 5s", config)
        }
        Section("Reports") {
            toggle("notify", "Notify when a session ends on its own", config, whenUnset: true)
            toggle("log", "Write a log file", config)
            entry("log_file", "Log file", model.core.logFile.path.abbreviated, config)
        }
        Section(profile.isEmpty ? "File" : "This Profile") {
            LabeledContent {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: config.path)]) }
                    .disabled(!config.found)
            } label: {
                Text("Config file")
                Text(config.path.abbreviated).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            }
            if !profile.isEmpty {
                LabeledContent {
                    Button("Remove…") { confirmsRemoval = true }.disabled(isRunning)
                } label: {
                    Text("Remove this profile")
                    Text(isRunning ? "Stop it first." : "In a terminal, it is keepalive --profile \(profile).")
                }
            }
        }
    }

    private func label(_ key: String, _ title: String, note: String = "", _ config: CoreConfig) -> SettingLabel {
        SettingLabel(title: title, note: note, reset: config.isSet(key) ? { save(key, nil) } : nil,
                     help: profile.isEmpty ? "Use the built-in default" : "Use the session default")
    }

    private func entry(_ key: String, _ title: String, _ prompt: String, _ config: CoreConfig) -> some View {
        LabeledContent {
            EntryField(title: title, prompt: prompt, text: config.string(key) ?? "") { save(key, $0) }
        } label: {
            label(key, title, config)
        }
    }

    private func toggle(_ key: String, _ title: String, note: String = "", _ config: CoreConfig, whenUnset: Bool = false) -> some View {
        Toggle(isOn: Binding { config.bool(key) ?? whenUnset } set: { save(key, String($0)) }) { label(key, title, note: note, config) }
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

    private func remove() {
        Task {
            do {
                try await model.core.removeProfile(profile)
                navigation.page = .defaults
            } catch {
                problem = CoreError(error)
            }
            await model.reloadConfig()
        }
    }
}

/// The name of a setting, with a button that takes it out of the file when it
/// is set there.
private struct SettingLabel: View {
    var title: String
    var note = ""
    var reset: (() -> Void)?
    var help: String
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Text(title)
                if let reset {
                    Button(action: reset) {
                        Image(systemName: "arrow.uturn.backward").font(.caption.weight(.semibold)).foregroundStyle(theme.tint.color)
                            .padding(.horizontal, 3).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(help)
                    .accessibilityLabel("\(title): \(help)")
                }
            }
            if !note.isEmpty { Text(note).font(.subheadline).foregroundStyle(.secondary) }
        }
    }
}

/// A text that is saved when the user is done with it.
private struct EntryField: View {
    var title: String
    var prompt: String
    var text: String
    var set: (String) -> Void
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(title, text: $draft, prompt: Text(prompt))
            .labelsHidden()
            .multilineTextAlignment(.trailing)
            .focused($isFocused)
            .onSubmit(commit)
            .onChange(of: isFocused) { if !isFocused { commit() } }
            .onChange(of: text, initial: true) { draft = text }
    }

    private func commit() {
        let new = draft.trimmingCharacters(in: .whitespaces)
        if new != text { set(new) }
    }
}

private struct BatteryRow: View {
    var label: SettingLabel
    var level: Int?
    var set: (String) -> Void

    var body: some View {
        LabeledContent {
            HStack(spacing: 10) {
                if let level {
                    Stepper("\(level)%", value: Binding { level } set: { set(String($0)) }, in: 5...95, step: 5)
                }
                FlatSwitch(isOn: Binding { level != nil } set: { set($0 ? "20" : "") }).accessibilityLabel(label.title)
            }
        } label: {
            label
        }
    }
}

/// Work hours: the picker when it can show them, else their text.
private struct HoursRow: View {
    var label: SettingLabel
    var text: String
    var set: (String) -> Void
    @State private var draft = SimpleHours()

    var body: some View {
        Toggle(isOn: Binding { !text.isEmpty } set: { set($0 ? SimpleHours().text : "") }) { label }
        if let hours = SimpleHours(text) {
            HoursPicker(hours: $draft)
                .onAppear { draft = hours }
                .onChange(of: text) { if let new = SimpleHours(text) { draft = new } }
                .onChange(of: draft) { if draft.text != SimpleHours(text)?.text { set(draft.text) } }
        }
        if !text.isEmpty {
            LabeledContent("As text") { EntryField(title: "As text", prompt: "Mon-Fri 08:00-16:00; Sat 10:00-12:00", text: text, set: set) }
        }
    }
}
