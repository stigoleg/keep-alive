import KeepAliveCore
import SwiftUI

public enum WindowPage: Hashable, Sendable {
    /// What every session starts from, and one profile.
    case defaults, profile(String)
    case command, service
    /// The parts of Settings.
    case general, health
}

/// Which page the window shows; the panel changes it too.
@MainActor
@Observable
public final class WindowNavigation {
    public var page: WindowPage
    public var addsProfile = false

    public init(_ page: WindowPage = .defaults) { self.page = page }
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

/// The app's window: a page on a frame that has the color of the session.
public struct MainWindow: View {
    let model: KeepAliveModel
    let preferences: Preferences
    let runner: CommandRunner
    @Bindable var navigation: WindowNavigation
    let system: SystemServices

    public init(model: KeepAliveModel, preferences: Preferences, runner: CommandRunner, navigation: WindowNavigation, system: SystemServices) {
        (self.model, self.preferences, self.runner, self.navigation, self.system) = (model, preferences, runner, navigation, system)
    }

    public var body: some View {
        HStack(spacing: 0) {
            Sidebar(model: model, navigation: navigation, page: page).frame(width: 212)
            content.modifier(Paper()).padding([.vertical, .trailing], 8)
        }
        .ignoresSafeArea()
        .frame(minWidth: 760, minHeight: 520)
        .framed(Theme.hex(for: model.state))
        .sheet(isPresented: $navigation.addsProfile) {
            // A sheet doesn't get the window's colors by itself.
            NewProfileSheet(model: model, navigation: navigation).themed(Theme.hex(for: model.state))
        }
        .task { await model.reloadConfig() }
    }

    /// The defaults stand in for a profile that is gone.
    private var page: WindowPage {
        if case .profile(let name) = navigation.page, let config = model.config, !config.profiles.contains(name) { return .defaults }
        return navigation.page
    }

    private var content: some View {
        Group {
            switch page {
            case .defaults: ConfigPage(model: model, navigation: navigation, profile: "")
            // Its own state for each profile, such as an unfinished text.
            case .profile(let name): ConfigPage(model: model, navigation: navigation, profile: name).id(name)
            case .command: CommandPage(model: model, preferences: preferences, runner: runner)
            case .service: ServicePage(model: model, system: system)
            case .general, .health: SettingsPage(model: model, preferences: preferences, navigation: navigation, system: system)
            }
        }
        .scrollContentBackground(.hidden)
        .toggleStyle(FlatSwitchStyle())
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
    }
}

/// The settings of sessions, and below them the rest.
private struct Sidebar: View {
    let model: KeepAliveModel
    let navigation: WindowNavigation
    let page: WindowPage

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            // Whoever started the session; the marks below are only for the app's own.
            HeroView(model: model, now: .now, isSmall: true)
                .help("Click the KeepAlive icon in the menu bar to start, pause or stop")
                .padding(.leading, 10)
            FrameDivider().padding(.horizontal, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    let running = model.runningProfile
                    item("Session Defaults", .defaults, isRunning: model.state.isRunning && model.state.own && running == nil)
                    ForEach(model.config?.profiles ?? [], id: \.self) { name in
                        item(name, .profile(name), isRunning: running == name)
                    }
                }
                .padding(.horizontal, 10)
            }
            .scrollBounceBehavior(.basedOnSize)

            Group {
                FrameButton("New Profile", symbol: "plus") { navigation.addsProfile = true }.keyboardShortcut("n")
                FrameButton("Run Command", symbol: "terminal", isSelected: page == .command) { navigation.page = .command }
                FrameButton("Login Service", symbol: "power", isSelected: page == .service) { navigation.page = .service }
                FrameButton("Settings", symbol: "gearshape", isSelected: page == .general || page == .health) {
                    if page != .health { navigation.page = .general }
                }
                .keyboardShortcut(",")
            }
            .padding(.horizontal, 10)
        }
        // Below the window's own buttons.
        .padding(.top, 46)
        .padding(.bottom, 12)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pages")
    }

    private func item(_ title: String, _ to: WindowPage, isRunning: Bool) -> some View {
        Button { navigation.page = to } label: {
            HStack(spacing: 10) {
                Orb(content: .letter(title), isFilled: isRunning && model.state.snapshot?.paused.isEmpty == true, size: 18, onFrame: true)
                Text(title).lineLimit(1).truncationMode(.tail)
            }
        }
        .buttonStyle(FrameButtonStyle(isSelected: page == to))
        .accessibilityValue(isRunning ? "Running" : "")
        .accessibilityAddTraits(page == to ? .isSelected : [])
    }
}

private struct NewProfileSheet: View {
    let model: KeepAliveModel
    let navigation: WindowNavigation
    @State private var name = ""
    @State private var problem: CoreError?
    @FocusState private var isFocused: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Orb(content: .letter(trimmed), size: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text("New Profile").font(.friendly(.title3, .bold)).accessibilityAddTraits(.isHeader)
                    Text("A set of settings with a name, such as work hours with activity simulation.").foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding([.horizontal, .top], 20)
            Form {
                TextField("Name", text: $name, prompt: Text("work")).focused($isFocused).onSubmit(create)
                if let problem { Notice(title: problem.message.sentence, detail: problem.hint.sentence) }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .scrollContentBackground(.hidden)
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel", role: .cancel) { navigation.addsProfile = false }.keyboardShortcut(.cancelAction)
                Button("Create", action: create).buttonStyle(MainButtonStyle()).keyboardShortcut(.defaultAction).disabled(trimmed.isEmpty)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .presentationBackground(theme.sheet.color)
        .onAppear { isFocused = true }
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }

    private func create() {
        let name = trimmed
        guard !name.isEmpty else { return }
        Task {
            do {
                try await model.core.addProfile(name)
                await model.reloadConfig()
                navigation.page = .profile(name)
                navigation.addsProfile = false
            } catch {
                problem = CoreError(error)
            }
        }
    }
}

// MARK: Settings

/// What is not about sessions.
struct SettingsPage: View {
    let model: KeepAliveModel
    let preferences: Preferences
    let navigation: WindowNavigation
    let system: SystemServices

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(title: "Settings") {
                HStack(spacing: 2) {
                    section("General", .general)
                    section("Health Check", .health)
                }
            }
            if navigation.page == .health {
                HealthPage(core: model.core)
            } else {
                GeneralPage(model: model, preferences: preferences, system: system)
            }
        }
    }

    private func section(_ title: String, _ page: WindowPage) -> some View {
        Button(title) { navigation.page = page }
            .buttonStyle(SectionButtonStyle(isSelected: navigation.page == page))
            .accessibilityAddTraits(navigation.page == page ? .isSelected : [])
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
                Toggle(isOn: Binding { opensAtLogin } set: { on in
                    do {
                        try system.setOpensAtLogin(on)
                        problem = nil
                    } catch {
                        problem = CoreError("macOS did not change the login item: \(error.localizedDescription)")
                    }
                    opensAtLogin = system.opensAtLogin()
                }) {
                    Text("Open at login")
                    Text("To keep this Mac awake without the app, use the login service.")
                }
                .disabled(!system.locationProblem.isEmpty)
                ProblemRow(problem: problem)
                if !system.locationProblem.isEmpty { Notice(title: system.locationProblem) }
                Picker("When KeepAlive opens", selection: $preferences.onOpen) {
                    Text("Do nothing").tag(Preferences.OnOpen.nothing)
                    Text("Keep awake until stopped").tag(Preferences.OnOpen.untilStopped)
                    Text("Start the last session again").tag(Preferences.OnOpen.last)
                    ForEach(profiles, id: \.self) { Text("Start the profile \($0)").tag(Preferences.OnOpen.profile($0)) }
                }
            }
            Section("Menu Bar") {
                Toggle(isOn: $preferences.showsTime) {
                    Text("Show the time left")
                    Text("Next to the icon, while a session has an end.")
                }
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

/// Shows a failure of the page's last action.
struct ProblemRow: View {
    var problem: CoreError?

    var body: some View {
        if let problem { Notice(title: problem.message.sentence, detail: problem.hint.sentence) }
    }
}

extension CoreError {
    init(_ error: Error) { self = error as? CoreError ?? CoreError(error.localizedDescription) }
}
