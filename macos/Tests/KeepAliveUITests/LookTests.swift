import AppKit
@testable import KeepAliveCore
@testable import KeepAliveUI
import Testing

@Test(arguments: [Theme.awake, Theme.asleep, Theme.problem], [false, true])
func textIsReadable(hex: String, dark: Bool) {
    for contrast in [false, true] {
        let theme = Theme(hex: hex, dark: dark, increasedContrast: contrast)
        for frame in [theme.frameTop, theme.frameBottom, theme.selection] {
            #expect(theme.onFrame.contrast(with: frame) >= 7)
            #expect(theme.onFrameSecondary.contrast(with: frame) >= (contrast ? 7 : 4.5))
            #expect(theme.frameMark.contrast(with: frame) >= (contrast ? 4.5 : 2.2))
        }
        #expect(theme.onButton.contrast(with: theme.button) >= (contrast ? 7 : 4))
        #expect(theme.onMark.contrast(with: theme.mark) >= 3)
        #expect(theme.tint.contrast(with: theme.page) >= (contrast ? 7 : 4.5))
    }
}

@Test func colorSaysWhetherTheMacStaysAwake() {
    func hex(_ change: (inout Snapshot) -> Void) -> String {
        var (state, s) = (CoreState(), Snapshot())
        (s.running, s.powerHold) = (true, "IOPMAssertion")
        change(&s)
        state.snapshot = s
        return Theme.hex(for: state)
    }
    #expect(Theme.hex(for: CoreState()) == Theme.asleep)
    #expect(hex { _ in } == Theme.awake)
    #expect(hex { $0.activity.state = "degraded" } == Theme.awake)
    #expect(hex { ($0.paused, $0.powerHold) = ("schedule", "") } == Theme.asleep)
    #expect(hex { $0.powerHold = "" } == Theme.problem)
}

@MainActor
@Test func panelHangsUnderTheIcon() {
    let main = (frame: CGRect(x: 0, y: 0, width: 1512, height: 982), visible: CGRect(x: 0, y: 70, width: 1512, height: 879))
    let right = (frame: CGRect(x: 1512, y: 0, width: 1920, height: 1080), visible: CGRect(x: 1512, y: 0, width: 1920, height: 1080))
    func place(_ icon: CGRect, pointer: CGPoint = .zero) -> CGPoint { MenuBar.place(below: icon, pointer: pointer, screens: [main, right]) }

    #expect(place(CGRect(x: 900, y: 955, width: 40, height: 24)) == CGPoint(x: 900, y: 944))
    // Never past the edge of its screen.
    #expect(place(CGRect(x: 1480, y: 955, width: 30, height: 24)).x == 1512 - PanelView.width - 8)
    // On another screen, whose menu bar hides itself.
    #expect(place(CGRect(x: 2000, y: 1056, width: 40, height: 24)) == CGPoint(x: 2000, y: 1051))
    // Where the click was, when macOS does not say where the icon is.
    #expect(place(.zero, pointer: CGPoint(x: 700, y: 970)) == CGPoint(x: 680, y: 944))
}

@MainActor
@Test func graphCountsMovesPerStep() {
    let now = Date(timeIntervalSinceReferenceDate: 9000)
    let counts = ActivityGraph.counts([-1000, -31, -29, -1, 5].map { now.addingTimeInterval($0) }, now: now)
    #expect(counts.count == ActivityGraph.bars)
    #expect(counts.suffix(3) == [1, 2, 1])
    #expect(counts.reduce(0, +) == 4)
}
