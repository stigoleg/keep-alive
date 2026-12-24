// Draws the screens of the app to PNG files, to look at them without using
// the app:
//
//   swift run Snapshots OUTPUT_FOLDER KEEPALIVE_BINARY
//
// The binary answers for the settings pages, with a config file and a home
// folder of its own.
import AppKit
import KeepAliveCore
import KeepAliveUI
import SwiftUI

guard CommandLine.arguments.count == 3 else {
    print("usage: Snapshots OUTPUT_FOLDER KEEPALIVE_BINARY")
    exit(2)
}
let output = URL(filePath: CommandLine.arguments[1])
let files = FileManager.default
try files.createDirectory(at: output, withIntermediateDirectories: true)

let home = files.temporaryDirectory.appending(path: "ka-shots-\(getpid())")
try files.createDirectory(at: home.appending(path: "keepalive"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
try """
active = true
battery = 20
[profiles.work]
schedule = "Mon-Fri 08:00-16:00"
[profiles.presentation]
duration = "2h"
""".write(to: home.appending(path: "keepalive/config.toml"), atomically: true, encoding: .utf8)
// Answers for the login service itself, so that the picture does not depend
// on this Mac.
let script = home.appending(path: "keepalive.sh")
try """
#!/bin/sh
if [ "$1 $2" = "service status" ]; then
  echo '{"installed":true,"running":true,"restarts":0,"detail":"","path":"","executable":"/Applications/KeepAlive.app/Contents/Helpers/keepalive","args":["--plain","--profile=work"]}'
else
  exec '\(CommandLine.arguments[2])' "$@"
fi
""".write(to: script, atomically: true, encoding: .utf8)
try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("KEEPALIVE_") }
for key in ["HOME", "XDG_CONFIG_HOME", "KEEPALIVE_RUNTIME_DIR"] { environment[key] = home.path }
let core = CoreBinary(url: script, environment: environment)

let now = Timestamp.parse("2026-03-02T10:47:56Z")!
func at(_ minutes: Double) -> String { now.addingTimeInterval(minutes * 60).formatted(.iso8601) }

func state(own: Bool = true, origin: String = "app", _ change: (inout Snapshot) -> Void = { _ in }) -> CoreState {
    var s = Snapshot()
    (s.running, s.powerHold, s.mode, s.startedAt) = (true, "IOPMAssertion", "indefinite", at(-48))
    s.battery.available = true
    s.battery.percent = 81
    change(&s)
    var c = CoreState()
    (c.own, c.origin, c.pid, c.snapshot) = (own, origin, 4711, s)
    return c
}

@MainActor
func shoot(_ name: String, size: NSSize? = nil, _ view: some View) {
    // The panel needs its own corners, a window has none here.
    let host = NSHostingView(rootView: view.environment(\.controlActiveState, .key).frame(width: size?.width, height: size?.height))
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size ?? host.fittingSize), styleMask: [.borderless], backing: .buffered, defer: false)
    (window.isOpaque, window.backgroundColor, window.contentView) = (false, .clear, host)
    // Far outside every screen: drawn, but never seen.
    window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
    window.orderFrontRegardless()
    if size != nil { RunLoop.main.run(until: .now + 1) } // the pages ask the core
    for dark in [false, true] {
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        RunLoop.main.run(until: .now + 0.1)
        window.setContentSize(size ?? host.fittingSize)
        host.layoutSubtreeIfNeeded()
        guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
        host.cacheDisplay(in: host.bounds, to: image)
        let file = output.appending(path: "\(name)-\(dark ? "dark" : "light").png")
        try? image.representation(using: .png, properties: [:])?.write(to: file)
    }
    window.orderOut(nil)
}

@MainActor
func shootAll() {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let preferences = Preferences(store: UserDefaults(suiteName: "keepalive-snapshots")!)
    let config = CoreConfig(profiles: ["presentation", "work"], settings: [:])
    let bursts = stride(from: -14.0, to: -0.5, by: 0.61).filter { !(-9 ... -6).contains($0) }.map { now.addingTimeInterval($0 * 60) }
    var options = SessionOptions()
    options.active = true
    options.batteryLimit = true

    @MainActor func panel(_ name: String, _ model: KeepAliveModel, editor: LengthEditor.Kind? = nil) {
        shoot("panel-\(name)", PanelView(model: model, preferences: preferences, actions: PanelActions(), now: now, editor: editor))
    }
    @MainActor func model(_ state: CoreState = CoreState(), bursts: [Date] = [], problem: CoreError? = nil, ending: String? = nil, replace: Bool = false) -> KeepAliveModel {
        KeepAliveModel(preview: state, config: config, bursts: bursts, problem: problem, ending: ending, options: options,
                       current: state.own ? SessionRequest(.untilStopped, options) : nil,
                       pendingReplace: replace ? SessionRequest(.untilStopped, options) : nil, core: core)
    }

    panel("idle", model())
    panel("idle-ended", model(ending: "Ended: battery low"))
    for kind in LengthEditor.Kind.allCases { panel("idle-\(kind)", model(), editor: kind) }
    panel("running", model(state { $0.endsAt = at(72.07); $0.active = true; $0.activity.state = "simulating"; $0.battery.threshold = 20 }, bursts: bursts))
    panel("indefinite", model(state()))
    panel("paused", model(state { $0.endsAt = at(72.07); $0.paused = "user"; $0.pausedUntil = at(14.2) }))
    panel("degraded", model(state {
        $0.active = true
        $0.activity.state = "degraded"
        $0.activity.reason = "Accessibility permission is missing"
        $0.activity.hint = "Grant Accessibility to “KeepAlive” in System Settings → Privacy & Security → Accessibility, then keep keepalive running (it rechecks every 60 s)"
    }))
    panel("service", model(state(own: false, origin: "service") {
        $0.schedule = "Mon-Fri 08:00-16:00"
        $0.nextChange = at(312)
        $0.battery.threshold = 20
        $0.battery.pause = true
    }))
    panel("terminal", model(state(own: false, origin: "terminal")))
    panel("replace", model(state(own: false, origin: "service"), replace: true))
    panel("problem", model(problem: CoreError("invalid argument \"1s\" for \"-d, --duration\" flag: duration must be at least 1m (got 1s)")))

    let idle = model()
    let awake = model(state { $0.endsAt = at(72.07) })
    let terminal = model(state(own: false, origin: "terminal"))
    let runner = CommandRunner(core: core)
    preferences.command = "for i in 1 2 3; do echo \"file $i copied\"; done"
    try? runner.start(preferences.command, in: "/", options: SessionOptions())
    let pages: [(String, WindowPage, KeepAliveModel)] = [
        ("defaults", .defaults, idle), ("defaults-awake", .defaults, awake), ("defaults-terminal", .defaults, terminal), ("profile", .profile("work"), awake), ("command", .command, awake),
        ("service", .service, idle), ("general", .general, idle), ("health", .health, idle),
    ]
    for (name, page, model) in pages {
        shoot("window-\(name)", size: NSSize(width: 860, height: 660),
              MainWindow(model: model, preferences: preferences, runner: runner, navigation: WindowNavigation(page), system: SystemServices()))
    }
    UserDefaults.standard.removePersistentDomain(forName: "keepalive-snapshots")
}

shootAll()
try? files.removeItem(at: home)
