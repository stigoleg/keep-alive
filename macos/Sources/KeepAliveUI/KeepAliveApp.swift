import AppKit
import KeepAliveCore
import ServiceManagement
import SwiftUI
import UserNotifications

public enum KeepAliveApp {
    @MainActor
    public static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    let model = KeepAliveModel(core: .bundled())
    let preferences = Preferences()
    private(set) lazy var runner = CommandRunner(core: model.core)
    private let navigation = WindowNavigation()
    private var menuBar: MenuBar?
    private var window: NSWindow?

    func applicationDidFinishLaunching(_: Notification) {
        if Bundle.main.bundleIdentifier != nil { UNUserNotificationCenter.current().delegate = self }
        model.notify = { [weak self] in self?.notify($0, $1) }
        model.onReady = { [weak self] in self?.startOnOpen() }
        NSApp.mainMenu = makeMenu()
        menuBar = MenuBar { [unowned self] resize in
            AnyView(PanelView(model: model, preferences: preferences, actions: PanelActions(
                open: { [unowned self] in open($0) },
                quit: { [unowned self] in
                    menuBar?.close()
                    NSApp.terminate(nil)
                },
                resize: resize)))
        }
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
            menuBar?.show(model.state, showsTime: preferences.showsTime)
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

    func open(_ page: WindowPage) {
        menuBar?.close()
        navigation.page = page
        if window == nil {
            let new = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 660),
                               styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
            new.title = "KeepAlive"
            new.titleVisibility = .hidden
            new.titlebarAppearsTransparent = true
            new.isReleasedWhenClosed = false
            let content = NSHostingView(rootView: MainWindow(model: model, preferences: preferences, runner: runner, navigation: navigation, system: .real))
            content.sizingOptions = [.minSize]
            new.contentView = content
            new.delegate = self
            new.center()
            new.setFrameAutosaveName("main")
            window = new
        }
        // With a window the app is one to switch to, like any other.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_: Notification) { NSApp.setActivationPolicy(.accessory) }

    /// A sheet would keep the app from quitting, and the Mac from logging out.
    func windowWillBeginSheet(_: Notification) {
        Task { window?.attachedSheet?.preventsApplicationTerminationWhenModal = false }
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        open(navigation.page)
        return false
    }

    /// Seen while the window is open. It is also what makes the shortcuts
    /// work, in text fields too.
    private func makeMenu() -> NSMenu {
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = NSMenu(title: title)
            item.submenu?.items = items
            return item
        }
        func item(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            return item
        }
        let settings = item("Settings…", #selector(openSettings), ",")
        settings.target = self
        let menu = NSMenu()
        menu.items = [
            submenu("KeepAlive", [
                item("About KeepAlive", #selector(NSApplication.orderFrontStandardAboutPanel(_:))), .separator(),
                settings, .separator(),
                item("Hide KeepAlive", #selector(NSApplication.hide(_:)), "h"),
                item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
                item("Show All", #selector(NSApplication.unhideAllApplications(_:))), .separator(),
                item("Quit KeepAlive", #selector(NSApplication.terminate(_:)), "q"),
            ]),
            submenu("Edit", [
                item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "z", [.command, .shift]), .separator(),
                item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"),
                item("Paste", #selector(NSText.paste(_:)), "v"), item("Select All", #selector(NSText.selectAll(_:)), "a"),
            ]),
            submenu("Window", [
                item("Close", #selector(NSWindow.performClose(_:)), "w"), item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            ]),
        ]
        return menu
    }

    @objc private func openSettings() { open(.general) }

    // MARK: Quitting

    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        guard runner.isRunning else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "A command is still running"
        alert.informativeText = "Quitting KeepAlive ends it."
        alert.addButton(withTitle: "Quit and End It")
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
