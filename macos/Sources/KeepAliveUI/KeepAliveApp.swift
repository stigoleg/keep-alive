import AppKit
import KeepAliveCore
import ServiceManagement
import SwiftUI
import UserNotifications

public struct KeepAliveApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    public init() {}

    public var body: some Scene {
        MenuBarExtra {
            PanelView(model: delegate.model, preferences: delegate.preferences,
                      actions: PanelActions(open: { [delegate] in delegate.open($0) }, quit: { NSApp.terminate(nil) }))
        } label: {
            MenuBarLabel(status: delegate.status)
        }
        .menuBarExtraStyle(.window)
    }
}

/// The icon, with the time left when there is an end.
struct MenuBarLabel: View {
    let status: MenuBarStatus

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: status.mood.symbol)
            if !status.time.isEmpty { Text(status.time).monospacedDigit() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("KeepAlive: \(status.text)")
    }
}

/// What the menu bar shows. It changes at most once a minute, unlike the
/// state it comes from, so that an idle app stays idle.
@MainActor
@Observable
final class MenuBarStatus {
    private(set) var mood = Wording.Mood.idle
    private(set) var time = ""
    private(set) var text = ""
    @ObservationIgnored private var timer: Timer?

    func update(_ state: CoreState, showsTime: Bool, now: Date = .now) {
        timer?.invalidate()
        var time = ""
        if showsTime, let s = state.snapshot, s.running, let end = s.paused == "user" ? s.pauseEnd : s.end {
            let left = end.timeIntervalSince(now)
            time = Wording.short(left)
            if left > 0 { // look again when the shown minute is over
                let next = left - (left / 60).rounded(.up) * 60 + 60
                let timer = Timer(timeInterval: max(0.5, next + 0.05), repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated { self?.update(state, showsTime: showsTime) }
                }
                timer.tolerance = 0.5
                RunLoop.main.add(timer, forMode: .common)
                self.timer = timer
            }
        }
        let mood = Wording.mood(state)
        let text = [Wording.headline(state), Wording.subline(state, now: now)].filter { !$0.isEmpty }.joined(separator: " ")
        if self.mood != mood { self.mood = mood }
        if self.time != time { self.time = time }
        if self.text != text { self.text = text }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    let model = KeepAliveModel(core: .bundled())
    let preferences = Preferences()
    let status = MenuBarStatus()
    private(set) lazy var runner = CommandRunner(core: model.core)
    private let navigation = SettingsNavigation()
    private var window: NSWindow?

    func applicationDidFinishLaunching(_: Notification) {
        if Bundle.main.bundleIdentifier != nil { UNUserNotificationCenter.current().delegate = self }
        model.notify = { [weak self] in self?.notify($0, $1) }
        model.onReady = { [weak self] in self?.startOnOpen() }
        followStatus()
        // Logging out and shutting down must end the core too.
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        source.resume()
        terminateSignal = source
        model.launch()
    }

    private var terminateSignal: DispatchSourceSignal?

    /// Updates the menu bar now and whenever something it shows changes.
    private func followStatus() {
        withObservationTracking {
            status.update(model.state, showsTime: preferences.showsTime)
        } onChange: { [weak self] in
            Task { @MainActor in self?.followStatus() }
        }
    }

    /// Only the first time: the core says hello again when it had to restart.
    private var opened = false

    private func startOnOpen() {
        guard !opened else { return }
        opened = true
        guard !model.state.isRunning else { return }
        switch preferences.onOpen {
        case .nothing: break
        case .untilStopped: Task { await model.start(.untilStopped) }
        case .last: Task { await model.start(preferences.last) }
        case .profile(let name): Task { await model.start(.profile(name)) }
        }
    }

    // MARK: The window

    func open(_ page: SettingsPage) {
        navigation.page = page
        if window == nil {
            let view = SettingsView(model: model, preferences: preferences, runner: runner, navigation: navigation, system: .real)
            let new = NSWindow(contentViewController: NSHostingController(rootView: view))
            new.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            new.title = "KeepAlive"
            new.setContentSize(NSSize(width: 760, height: 560))
            new.isReleasedWhenClosed = false
            new.delegate = self
            new.center()
            new.setFrameAutosaveName("settings")
            window = new
        }
        // With a window the app is one to switch to, like any other.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_: Notification) { NSApp.setActivationPolicy(.accessory) }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        open(.general)
        return false
    }

    // MARK: Quitting

    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        guard runner.isRunning else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "A command is still running"
        alert.informativeText = "Quitting KeepAlive ends it."
        alert.addButton(withTitle: "Quit and end it")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_: Notification) {
        runner.close()
        model.quit()
    }

    // MARK: Notifications

    private func notify(_ title: String, _ body: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        (content.title, content.body, content.sound) = (title, body, .default)
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        Task {
            // Asks the first time there is something to say.
            guard (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) == true else { return }
            try? await UNUserNotificationCenter.current().add(request)
        }
    }

    nonisolated func userNotificationCenter(_: UNUserNotificationCenter, willPresent _: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}

extension SystemServices {
    static var real: SystemServices {
        let path = Bundle.main.bundlePath
        // macOS runs a downloaded app from a random place until it is moved.
        let moved = path.contains("/AppTranslocation/") || path.hasPrefix("/Volumes/")
        return SystemServices(
            opensAtLogin: { SMAppService.mainApp.status == .enabled },
            setOpensAtLogin: { on in
                if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                if on, SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            },
            locationProblem: moved ? "Move KeepAlive to the Applications folder first" : "")
    }
}
