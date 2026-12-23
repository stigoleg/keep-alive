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
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(title: "Login Service", note: "Keeps this Mac awake from the moment you log in, also when this app is closed.",
                       orb: Orb(content: .symbol("power"), isFilled: status?.running == true, size: 64)) {
                mainButton.controlSize(.large)
            }
            Form {
                Section {
                    ProblemRow(problem: problem)
                    if !system.locationProblem.isEmpty { Notice(title: system.locationProblem) }
                    if let status {
                        LabeledContent("Status") {
                            HStack(spacing: 6) {
                                Circle().fill(status.running ? .green : status.installed ? .orange : .gray).frame(width: 8, height: 8)
                                Text(status.running ? "Running" : status.installed ? "Installed, not running" : "Not installed")
                            }
                        }
                        if status.installed {
                            LabeledContent("Runs", value: status.executable.abbreviated)
                            if status.restarts > 0 { LabeledContent("Restarts since login", value: "\(status.restarts)") }
                        }
                    } else if problem == nil {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                } footer: {
                    Footnote("Use it with work hours, so that this Mac sleeps outside them.")
                }
                if let status {
                    Section {
                        Picker("Keep awake with", selection: $profile) {
                            Text("Session defaults").tag("")
                            ForEach(profiles, id: \.self) { Text("Profile \($0)").tag($0) }
                        }
                        if status.installed {
                            if profile != status.profile ?? "" {
                                LabeledContent {
                                    Button("Install Again") { ask(.install) }.disabled(!system.locationProblem.isEmpty)
                                } label: {
                                    Text("Change the installed service")
                                    Text("It now uses \(status.profile.map { "the profile \($0)" } ?? "the session defaults").")
                                }
                            }
                            LabeledContent {
                                Button("Remove…") { confirming = .uninstall }
                            } label: {
                                Text("Remove the login service")
                                Text("Do this before you delete the app.")
                            }
                        }
                    } footer: {
                        Footnote("To simulate activity, the service needs its own permission: macOS asks for “keepalive” under Privacy & Security → Accessibility.")
                    }
                }
            }
            .formStyle(.grouped)
        }
        .disabled(busy)
        .confirmationDialog(title, isPresented: Binding { confirming != nil } set: { if !$0 { confirming = nil } }, presenting: confirming) { action in
            switch action {
            case .install, .start: Button("End It and Continue") { run(action, replace: true) }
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

    @ViewBuilder
    private var mainButton: some View {
        if let status {
            if status.running {
                Button("Restart") { perform { try await $0.restartService() } }
                    .help("Applies changed settings, and a new version of the app")
            } else if status.installed {
                Button("Start") { ask(.start) }.buttonStyle(MainButtonStyle())
            } else {
                Button("Install and Start") { ask(.install) }.buttonStyle(MainButtonStyle()).disabled(!system.locationProblem.isEmpty)
            }
        }
    }

    /// The profiles, with the installed one even when it is gone from the file.
    private var profiles: [String] {
        let names = model.config?.profiles ?? []
        guard let own = status?.profile, !names.contains(own) else { return names }
        return names + [own]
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
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(title: "Run Command", note: "Keeps this Mac awake until the command ends, with the switches from the panel.")
            VStack(alignment: .leading, spacing: 14) {
                Card(spacing: 12) {
                    HStack(spacing: 10) {
                        Image(systemName: "chevron.right").fontWeight(.semibold).foregroundStyle(theme.tint.color).accessibilityHidden(true)
                        TextField("Command", text: $preferences.command, prompt: Text("rsync -a ~/Photos nas:/backup"))
                            .font(.body.monospaced())
                            .textFieldStyle(.plain)
                            .labelsHidden()
                            .onSubmit(start)
                            .disabled(runner.isRunning)
                        if runner.isRunning {
                            Button(runner.status == .stopping ? "End Now" : "Stop") { runner.stop() }
                        } else {
                            Button("Run", action: start).buttonStyle(MainButtonStyle()).keyboardShortcut(.defaultAction)
                                .disabled(command.isEmpty)
                        }
                    }
                    Divider()
                    HStack(spacing: 10) {
                        Image(systemName: "folder").foregroundStyle(theme.tint.color).accessibilityHidden(true)
                        Text(preferences.folder.abbreviated).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Choose…", action: chooseFolder).disabled(runner.isRunning)
                            .accessibilityLabel("Choose the folder it runs in")
                    }
                }
                if let problem { Card { ProblemRow(problem: problem) } }
                Card(spacing: 8) {
                    HStack {
                        Text("Output").font(.friendly(.headline))
                        Spacer()
                        statusText
                    }
                    ScrollViewReader { proxy in
                        ScrollView {
                            Text(runner.output.isEmpty ? " " : runner.output)
                                .font(.callout.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                            Color.clear.frame(height: 1).id("end")
                        }
                        .onChange(of: runner.output) { proxy.scrollTo("end", anchor: .bottom) }
                    }
                }
            }
            .padding(20)
        }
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
    @Environment(\.theme) private var theme

    init(core: CoreBinary, report: DoctorReport? = nil) {
        self.core = core
        _report = State(initialValue: report)
    }

    var body: some View {
        let problems = report?.sections.flatMap(\.checks).filter(\.needsAttention) ?? []
        Form {
            Section {
                ProblemRow(problem: problem)
                HStack(spacing: 12) {
                    Image(systemName: report == nil ? "stethoscope" : problems.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(report == nil ? Color.secondary : problems.isEmpty ? .green : .orange)
                        .font(.largeTitle)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(summary(problems.count)).font(.headline)
                        Text("Checks sleep prevention, activity simulation, the battery and notifications on this Mac.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if busy { ProgressView().controlSize(.small) }
                    Button("Check Again") { check(probe: false) }
                }
            }
            if !problems.isEmpty {
                Section("Needs Attention") {
                    ForEach(problems.indices, id: \.self) { CheckRow(check: problems[$0]) }
                }
            }
            ForEach(report?.sections ?? []) { section in
                let rest = section.checks.filter { !$0.needsAttention }
                if !rest.isEmpty {
                    Section(section.title.sentence) {
                        ForEach(rest.indices, id: \.self) { CheckRow(check: rest[$0]) }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom, spacing: 0) { buttons }
        .disabled(busy)
        .task { if report == nil { check(probe: false) } }
    }

    private func summary(_ problems: Int) -> String {
        if report == nil { return problem == nil ? "Checking…" : "Not checked" }
        return problems == 0 ? "Everything works" : problems == 1 ? "One thing needs attention" : "\(problems) things need attention"
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Button("Privacy Settings…") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
            }
            Button("Show Log") { NSWorkspace.shared.open(core.logFile) }
                .disabled(!FileManager.default.fileExists(atPath: core.logFile.path))
            Button("Copy Report") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(report?.text ?? "", forType: .string)
            }
            .disabled(report == nil)
            Spacer()
            Button("Test the Pointer") { check(probe: true) }.help("Moves the pointer once, to see whether activity simulation works")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(theme.page.color)
        .overlay(alignment: .top) { Divider() }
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

extension DoctorReport.Check {
    var needsAttention: Bool { status == "warn" || status == "fail" }
}

private struct CheckRow: View {
    var check: DoctorReport.Check

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(color).accessibilityLabel(check.status)
            VStack(alignment: .leading, spacing: 2) {
                Text(check.name.sentence)
                Text(check.detail).font(.subheadline).foregroundStyle(.secondary)
                if !check.fix.isEmpty { Text(check.fix.sentence).font(.subheadline) }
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
