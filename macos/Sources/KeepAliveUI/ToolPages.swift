import AppKit
import KeepAliveCore
import SwiftUI

/// Keeps the Mac awake from login, without the app.
struct ServicePage: View {
    let model: KeepAliveModel
    let system: SystemServices
    @State private var status: ServiceStatus?
    @State private var problem: CoreError?
    @State private var profile = ""
    @State private var busy = false
    @State private var confirming: Action?

    enum Action: String, Identifiable {
        case install, start, uninstall
        var id: String { rawValue }
    }

    init(model: KeepAliveModel, system: SystemServices, status: ServiceStatus? = nil) {
        (self.model, self.system) = (model, system)
        _status = State(initialValue: status)
        _profile = State(initialValue: status?.profile ?? "")
    }

    var body: some View {
        Form {
            Section {
                if let status {
                    LabeledContent("Status") {
                        HStack(spacing: 6) {
                            Circle().fill(status.running ? .green : status.installed ? .orange : .gray).frame(width: 8, height: 8)
                            Text(status.running ? "Running" : status.installed ? "Installed, not running" : "Not installed")
                        }
                    }
                    if status.installed {
                        LabeledContent("Settings", value: status.profile.map { "Profile \($0)" } ?? "Session defaults")
                        LabeledContent("Runs", value: status.executable.abbreviated)
                        if status.restarts > 0 { LabeledContent("Restarts since login", value: "\(status.restarts)") }
                    }
                } else if problem == nil {
                    ProgressView()
                }
                ProblemRow(problem: problem)
            } footer: {
                Footnote("The login service starts keepalive each time you log in and keeps it running, also when this app is closed. Use it with work hours, so that this Mac sleeps outside them.")
            }
            if let status {
                Section {
                    if status.installed {
                        HStack {
                            if status.running {
                                Button("Restart") { perform { try await $0.restartService() } }
                                    .help("Applies changed settings, and a new version of the app")
                            } else {
                                Button("Start") { ask(.start) }
                            }
                            Spacer()
                            Button("Remove…", role: .destructive) { confirming = .uninstall }
                        }
                    }
                    Picker("Install with", selection: $profile) {
                        Text("Session defaults").tag("")
                        ForEach(model.config?.profiles ?? [], id: \.self) { Text("Profile \($0)").tag($0) }
                    }
                    HStack {
                        Spacer()
                        Button(status.installed ? "Install again" : "Install and start") { ask(.install) }
                    }
                    .disabled(!system.locationProblem.isEmpty)
                    if !system.locationProblem.isEmpty { Callout(title: system.locationProblem) }
                } header: {
                    Text(status.installed ? "Manage" : "Install")
                } footer: {
                    Footnote("To simulate activity, the service needs its own permission: macOS asks for “keepalive” under Privacy & Security → Accessibility.")
                }
            }
        }
        .formStyle(.grouped)
        .disabled(busy)
        .confirmationDialog(title, isPresented: Binding { confirming != nil } set: { if !$0 { confirming = nil } }, presenting: confirming) { action in
            switch action {
            case .install, .start: Button("End it and continue") { run(action, replace: true) }
            case .uninstall: Button("Remove", role: .destructive) { run(action, replace: false) }
            }
        } message: { action in
            Text(action == .uninstall ? "This Mac is no longer kept awake from login. Your settings stay in the config file."
                : "Only one keepalive runs at a time, so the running session ends first.")
        }
        .task {
            await model.reloadConfig()
            await load()
        }
    }

    private var title: String {
        confirming == .uninstall ? "Remove the login service?" : "End the running session?"
    }

    private func ask(_ action: Action) {
        if model.state.isRunning, !model.state.isService { confirming = action } else { run(action, replace: false) }
    }

    private func run(_ action: Action, replace: Bool) {
        let profile = profile
        perform { core in
            switch action {
            case .install: try await core.installService(profile: profile, replace: replace)
            case .start: try await core.startService(replace: replace)
            case .uninstall: try await core.uninstallService()
            }
        }
    }

    private func perform(_ work: @escaping @Sendable (CoreBinary) async throws -> Void) {
        busy = true
        Task {
            do {
                try await work(model.core)
                problem = nil
            } catch {
                problem = CoreError(error)
            }
            await load()
            busy = false
        }
    }

    private func load() async {
        do {
            let new = try await model.core.serviceStatus()
            if new.installed, status?.profile != new.profile { profile = new.profile ?? "" }
            status = new
        } catch {
            problem = CoreError(error)
        }
    }
}

struct CommandPage: View {
    let model: KeepAliveModel
    @Bindable var preferences: Preferences
    let runner: CommandRunner
    @State private var problem: CoreError?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Footnote("Keeps this Mac awake until the command ends, with the switches from the panel.")
            HStack {
                TextField("Command", text: $preferences.command, prompt: Text("rsync -a ~/Photos nas:/backup"))
                    .font(.body.monospaced())
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .onSubmit(start)
                    .disabled(runner.isRunning)
                if runner.isRunning {
                    Button(runner.status == .stopping ? "End now" : "Stop") { runner.stop() }
                } else {
                    Button("Run", action: start).keyboardShortcut(.defaultAction).disabled(command.isEmpty)
                }
            }
            HStack {
                Text("In \(preferences.folder.abbreviated)").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Button("Choose…", action: chooseFolder).controlSize(.small).disabled(runner.isRunning)
                Spacer()
                statusText
            }
            .font(.callout)
            ProblemRow(problem: problem)
            ScrollViewReader { proxy in
                ScrollView {
                    Text(runner.output.isEmpty ? " " : runner.output)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(8)
                    Color.clear.frame(height: 1).id("end")
                }
                .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 8))
                .onChange(of: runner.output) { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
        .padding(20)
    }

    private var command: String { preferences.command.trimmingCharacters(in: .whitespacesAndNewlines) }

    @ViewBuilder
    private var statusText: some View {
        switch runner.status {
        case .ready: EmptyView()
        case .running: Text("Running").foregroundStyle(.green)
        case .stopping: Text("Stopping").foregroundStyle(.orange)
        case .ended(0): Text("Done").foregroundStyle(.secondary)
        case .ended(let code): Text("Ended with exit status \(code)").foregroundStyle(.red)
        }
    }

    private func start() {
        guard !command.isEmpty, !runner.isRunning else { return }
        do {
            try runner.start(command, in: preferences.folder, options: model.options)
            problem = nil
        } catch {
            problem = CoreError(error)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles) = (true, false)
        panel.directoryURL = URL(filePath: preferences.folder)
        if panel.runModal() == .OK, let url = panel.url { preferences.folder = url.path }
    }
}

/// `keepalive doctor`.
struct HealthPage: View {
    let core: CoreBinary
    @State private var report: DoctorReport?
    @State private var problem: CoreError?
    @State private var busy = false

    init(core: CoreBinary, report: DoctorReport? = nil) {
        self.core = core
        _report = State(initialValue: report)
    }

    var body: some View {
        Form {
            ProblemRow(problem: problem)
            if let report {
                ForEach(report.sections) { section in
                    Section(section.title) {
                        ForEach(section.checks.indices, id: \.self) { CheckRow(check: section.checks[$0]) }
                    }
                }
            } else if problem == nil {
                ProgressView("Checking…").frame(maxWidth: .infinity)
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button("Privacy settings…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                }
                Button("Show the log") { NSWorkspace.shared.open(core.logFile) }
                    .disabled(!FileManager.default.fileExists(atPath: core.logFile.path))
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(report?.text ?? "", forType: .string)
                }
                .disabled(report == nil)
                Button("Test the pointer") { check(probe: true) }.help("Moves the pointer once, to see whether activity simulation works")
                Button("Check again") { check(probe: false) }
            }
            .disabled(busy)
            .padding(12)
            .background(.bar)
        }
        .task { if report == nil { check(probe: false) } }
    }

    private func check(probe: Bool) {
        busy = true
        Task {
            do {
                report = try await core.doctor(probe: probe)
                problem = nil
            } catch {
                problem = CoreError(error)
            }
            busy = false
        }
    }
}

private struct CheckRow: View {
    var check: DoctorReport.Check

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(color).accessibilityLabel(check.status)
            VStack(alignment: .leading, spacing: 2) {
                Text(check.name.sentence)
                Text(check.detail).font(.callout).foregroundStyle(.secondary)
                if !check.fix.isEmpty { Text(check.fix.sentence).font(.callout) }
            }
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var symbol: String {
        switch check.status {
        case "ok": "checkmark.circle.fill"
        case "fail": "xmark.octagon.fill"
        case "warn": "exclamationmark.triangle.fill"
        default: "info.circle"
        }
    }

    private var color: Color {
        switch check.status {
        case "ok": .green
        case "fail": .red
        case "warn": .orange
        default: .secondary
        }
    }
}
