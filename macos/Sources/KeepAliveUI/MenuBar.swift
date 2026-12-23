import AppKit
import KeepAliveCore
import SwiftUI

/// The icon in the menu bar and the panel under it. SwiftUI's own menu bar
/// window can't be closed by the app, and has the system's look.
@MainActor
final class MenuBar: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let panel = Panel()
    /// Makes the panel's content, given what follows its size. It is there
    /// only while the panel is open, so that nothing ticks behind a closed one.
    private let content: (_ resize: @escaping @MainActor (CGSize) -> Void) -> AnyView
    /// The panel hangs from here, also when its height changes.
    private var topLeft = CGPoint.zero
    private var outsideClicks: Any?
    private var lostFocusAt: TimeInterval = 0
    private var timer: Timer?

    init(content: @escaping (_ resize: @escaping @MainActor (CGSize) -> Void) -> AnyView) {
        self.content = content
        super.init()
        panel.onClose = { [weak self] in
            guard let self, panel.isVisible else { return }
            lostFocusAt = ProcessInfo.processInfo.systemUptime
            close()
        }
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        item.button?.imagePosition = .imageLeading
        if let size = item.button?.font?.pointSize { item.button?.font = .monospacedDigitSystemFont(ofSize: size, weight: .regular) }
    }

    // MARK: The icon

    /// Shows a state: its icon, with the time left when there is an end.
    func show(_ state: CoreState, showsTime: Bool, now: Date = .now) {
        timer?.invalidate()
        var time = ""
        if showsTime, let s = state.snapshot, s.running, let end = s.paused == "user" ? s.pauseEnd : s.end {
            let left = end.timeIntervalSince(now)
            time = Wording.short(left)
            if left > 0 { // look again when the shown minute is over
                let next = left - (left / 60).rounded(.up) * 60 + 60
                let timer = Timer(timeInterval: max(0.5, next + 0.05), repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated { self?.show(state, showsTime: showsTime) }
                }
                timer.tolerance = 0.5
                RunLoop.main.add(timer, forMode: .common)
                self.timer = timer
            }
        }
        // States come often; the menu bar changes only when it has to.
        let symbol = Wording.mood(state).symbol
        if symbol != shown.symbol {
            item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        }
        if time != shown.time { item.button?.title = time.isEmpty ? "" : " \(time)" }
        shown = (symbol, time)
        let text = [Wording.headline(state), Wording.subline(state, now: now)].filter { !$0.isEmpty }.joined(separator: " ")
        item.button?.setAccessibilityLabel("KeepAlive: \(text)")
    }

    private var shown = (symbol: "", time: "")

    @objc private func clicked() {
        // A click on the icon can take the focus first, which already closed it.
        let justClosed = ProcessInfo.processInfo.systemUptime - lostFocusAt < 0.2
        if panel.isVisible { close() } else if !justClosed { open() }
    }

    // MARK: The panel

    private func open() {
        let icon = item.button.flatMap { button in button.window?.convertToScreen(button.convert(button.bounds, to: nil)) }
        topLeft = Self.place(below: icon ?? .zero, pointer: NSEvent.mouseLocation, screens: NSScreen.screens.map { ($0.frame, $0.visibleFrame) })
        let host = NSHostingView(rootView: content { [weak self] in self?.resize(to: $0) })
        host.sizingOptions = []
        panel.contentView = host
        resize(to: host.fittingSize)
        item.button?.highlight(true)
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    func close() {
        outsideClicks.map(NSEvent.removeMonitor)
        outsideClicks = nil
        item.button?.highlight(false)
        panel.orderOut(nil)
        panel.contentView = nil
    }

    private func resize(to size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        panel.setContentSize(size)
        panel.setFrameTopLeftPoint(topLeft)
        panel.invalidateShadow()
    }

    /// Apps that tidy the menu bar hide icons, and then macOS doesn't say where
    /// ours is. The pointer is on it after a click.
    static func place(below icon: CGRect, pointer: CGPoint, screens: [(frame: CGRect, visible: CGRect)]) -> CGPoint {
        func isInMenuBar(_ point: CGPoint, _ screen: CGRect) -> Bool {
            screen.insetBy(dx: 0, dy: -1).contains(point) && point.y > screen.maxY - 60
        }
        var x = icon.minX
        var screen = screens.first { icon.height > 0 && isInMenuBar(CGPoint(x: icon.midX, y: icon.midY), $0.frame) }
        if screen == nil {
            x = pointer.x - 20
            screen = screens.first { $0.frame.contains(pointer) } ?? screens.first
        }
        guard let screen else { return .zero }
        // A menu bar that hides itself is not counted in the visible part.
        let top = min(screen.visible.maxY, screen.frame.maxY - 24)
        return CGPoint(x: max(screen.frame.minX + 8, min(x, screen.frame.maxX - PanelView.width - 8)), y: top - 5)
    }
}

private final class Panel: NSPanel {
    /// Escape, or another window got the keyboard.
    var onClose: () -> Void = {}

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: PanelView.width, height: 300), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        setAccessibilityLabel("KeepAlive")
    }

    override var canBecomeKey: Bool { true }

    override func resignKey() {
        super.resignKey()
        onClose()
    }

    override func cancelOperation(_: Any?) { onClose() }
}
