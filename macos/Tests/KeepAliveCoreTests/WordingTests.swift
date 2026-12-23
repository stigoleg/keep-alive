import Foundation
import Testing
@testable import KeepAliveCore

private let utc: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}()
private let now = Timestamp.parse("2026-03-02T10:00:00Z")! // a Monday

private func state(_ change: (inout Snapshot) -> Void) -> CoreState {
    var s = Snapshot()
    (s.running, s.powerHold) = (true, "IOPMAssertion")
    change(&s)
    var c = CoreState()
    c.snapshot = s
    return c
}

@Test func timestamps() {
    #expect(Timestamp.parse("2026-12-23T17:24:03.674446+01:00") == Timestamp.parse("2026-12-23T16:24:03.674446Z"))
    #expect(Timestamp.parse("2026-12-23T16:24:03.5Z")!.timeIntervalSince(Timestamp.parse("2026-12-23T16:24:03Z")!) == 0.5)
    #expect(Timestamp.parse("soon") == nil)
}

@Test func durations() {
    #expect(Wording.countdown(4324) == "1:12:04")
    #expect(Wording.countdown(59.2) == "1:00")
    #expect(Wording.countdown(-3) == "0:00")
    #expect([4324.0, 3600, 3601, 60, 1, 0].map(Wording.short) == ["1h13m", "1h", "1h1m", "1m", "1m", "<1m"])
    #expect(GoDuration.seconds("1h30m0.5s") == 5400.5)
    #expect(GoDuration.seconds("90") == nil)
    #expect(["2h0m0s", "2h30m0s", "3m0s", "1m30s", "30s", "10h0m0s"].map(GoDuration.short) == ["2h", "2h30m", "3m", "1m30s", "30s", "10h"])
}

@Test func clocks() {
    let clock = { Wording.clock(Timestamp.parse($0)!, now: now, calendar: utc) }
    #expect(clock("2026-03-02T17:00:00Z") == "17:00")
    #expect(clock("2026-03-03T08:00:00Z") == "Tue 08:00")
    #expect(clock("2026-03-09T08:00:00Z") == "9 Mar 08:00")
}

@Test func sublines() {
    let line = { Wording.subline($0, now: now, calendar: utc) }
    #expect(line(CoreState()) == "")
    #expect(line(state { _ in }) == "until you stop it")
    #expect(line(state { $0.endsAt = "2026-03-02T17:00:00Z" }) == "until 17:00")
    #expect(line(state { $0.watching = "zoom" }) == "while zoom runs")
    #expect(line(state { ($0.schedule, $0.nextChange) = ("Mon-Fri 08:00-16:00", "2026-03-02T16:00:00Z") }) == "until 16:00")
    #expect(line(state { ($0.paused, $0.nextChange) = ("schedule", "2026-03-03T08:00:00Z") }) == "sleeps until Tue 08:00")
    #expect(line(state { $0.paused = "user" }) == "until you resume")
    #expect(line(state { ($0.paused, $0.pausedUntil) = ("user", "2026-03-02T11:30:00Z") }) == "until 11:30")
}

@Test func moods() {
    #expect(Wording.mood(CoreState()) == .idle)
    #expect(Wording.mood(state { _ in }) == .awake)
    #expect(Wording.mood(state { ($0.paused, $0.powerHold) = ("battery", "") }) == .paused)
    #expect(Wording.mood(state { $0.powerHold = "" }) == .problem)
    #expect(Wording.mood(state { $0.activity.state = "degraded" }) == .problem)
}

@Test func simpleHours() {
    let round = { SimpleHours($0)?.text }
    #expect(round("Mon-Fri 08:00-16:00") == "Mon-Fri 08:00-16:00")
    #expect(round("weekdays 08:00-16:00") == "Mon-Fri 08:00-16:00")
    #expect(round("daily 22:00-06:00") == "Mon-Sun 22:00-06:00")
    #expect(round("Fri-Mon 09:00-10:00") == "Mon,Fri-Sun 09:00-10:00")
    #expect(round("monday,WED 09:00-10:00") == "Mon,Wed 09:00-10:00")
    #expect(round("Mon-Tue 09:00-10:00") == "Mon,Tue 09:00-10:00")
    for text in ["", "Mon", "Mon 08:00-11:00,12:00-16:00", "Mon 08:00-16:00; Sat 10:00-12:00", "Foo 08:00-16:00", "Mon 8-16"] {
        #expect(SimpleHours(text) == nil, "\(text)")
    }
}

@Test func arguments() {
    var o = SessionOptions()
    (o.active, o.batteryLimit, o.batteryLevel) = (true, true, 15)
    #expect(SessionRequest(.duration(seconds: 5400), o).arguments
        == ["--duration=5400s", "--active=true", "--active-keys=false", "--keep-display=true", "--battery=15"])
    #expect(SessionRequest(.profile("my work"), o).arguments == ["--profile=my work"])
    o.batteryLimit = false
    #expect(SessionRequest(.untilStopped, o).arguments == ["--active=true", "--active-keys=false", "--keep-display=true"])
    // An end that was set later replaces a time, and nothing else.
    let limits: [(SessionLength, [String])] = [
        (.untilStopped, []), (.duration(seconds: 60), []), (.typed("2h"), []), (.until(clock: "17:00"), []),
        (.workHours("daily 08:00-16:00"), ["--schedule=daily 08:00-16:00"]), (.whileRunning(name: "Zoom"), ["--while=Zoom"]), (.process(pid: 7), ["--pid=7"]),
    ]
    for (length, limit) in limits {
        #expect(SessionRequest(length, o, endsIn: 900).arguments == limit + ["--duration=900s"] + o.arguments)
    }
}

@Test func errorsFromTheCommandLine() {
    let e = CoreError(output: "keepalive: warning: x\nkeepalive: error: battery: too much\nhint: use less\n", status: 2)
    #expect(e == CoreError("battery: too much", hint: "use less"))
    let flag = CoreError(#"invalid argument "1s" for "-d, --duration" flag: duration must be at least 1m"#, hint: "run 'keepalive --help' for usage")
    #expect(flag == CoreError("duration must be at least 1m"))
    #expect(CoreError(output: "", status: 9).message == "keepalive ended with exit status 9")
}

@Test func messages() throws {
    let line = #"{"type":"state","state":{"own":true,"pid":7,"version":"2.1.0","origin":"app","snapshot":{"running":true,"started_at":"2026-03-02T10:00:00Z","ends_at":null,"remaining":null,"remaining_text":"","mode":"indefinite","active":true,"activity":{"state":"simulating","method":"CoreGraphics","reason":"","hint":"","last_burst":"2026-03-02T10:03:00.123456789Z","idle":4,"idle_text":"4s"},"battery":{"percent":80,"available":true,"threshold":20,"pause":false},"keep_display":true,"power_hold":"x","schedule":"","in_window":true,"next_change":null,"watching":"","paused":"","paused_until":null}},"event":{"time":"t","type":"stopped","message":"stopped: battery low","reason":"battery"}}"#
    guard case .state(let state, let event)? = try BridgeMessage(line: Data(line.utf8)) else { Issue.record("not a state"); return }
    #expect(state.own && state.isRunning && state.snapshot?.battery.threshold == 20 && state.snapshot?.activity.lastBurst != nil)
    #expect(event.flatMap(Wording.ending) == "Ended: battery low")
    #expect(try BridgeMessage(line: Data(#"{"type":"state","state":{"own":false,"pid":0,"version":"","origin":"","snapshot":null}}"#.utf8)) == .state(CoreState(), nil))
    #expect(try BridgeMessage(line: Data(#"{"type":"news"}"#.utf8)) == nil)
}

@Test func pieces() {
    var lines = LineBuffer()
    #expect(lines.add(Data("ab".utf8)).isEmpty)
    #expect(lines.add(Data("c\n\nde\nf".utf8)) == [Data("abc".utf8), Data("de".utf8)])
    #expect(lines.add(Data("\n".utf8)) == [Data("f".utf8)])

    var decoder = UTF8Decoder()
    var text = ""
    for byte in "aø€😀z".utf8 { text += decoder.decode(Data([byte])) }
    #expect(text == "aø€😀z")
}
