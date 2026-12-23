package cli

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/stigoleg/keep-alive/v2/internal/ipc"
	"github.com/stigoleg/keep-alive/v2/internal/logging"
	"github.com/stigoleg/keep-alive/v2/internal/power"
	"github.com/stigoleg/keep-alive/v2/internal/session"
)

// countedPower counts the holds that are not released yet.
type countedPower struct{ held atomic.Int32 }

func (*countedPower) Name() string { return "counted" }

func (p *countedPower) Acquire(context.Context, power.Options) (power.Hold, error) {
	p.held.Add(1)
	return countedHold{p}, nil
}

type countedHold struct{ p *countedPower }

func (h countedHold) Release() error { h.p.held.Add(-1); return nil }
func (countedHold) Describe() string { return "counted" }

// bridgeClient plays the menu bar app.
type bridgeClient struct {
	t        *testing.T
	in       *io.PipeWriter
	messages chan bridgeAnything
	exit     chan int
	id       int
	last     bridgeAnything // the last state
	power    *countedPower
	app      *testApp
}

type bridgeAnything struct {
	Type, Error, Hint, Code, Title, Version string
	Protocol, ID                            int
	OK                                      bool
	State                                   bridgeState
	Event                                   *bridgeEvent
}

func startBridge(t *testing.T, args ...string) *bridgeClient {
	t.Helper()
	poll := bridgePoll
	bridgePoll = 20 * time.Millisecond
	t.Cleanup(func() { bridgePoll = poll }) // after quit
	ta := newTestApp(t)
	ta.Now = time.Now
	inR, inW := io.Pipe()
	outR, outW := io.Pipe()
	ta.Stdin, ta.Stdout = inR, outW
	ta.Notifier = &recordingNotifier{}
	ta.logSetup = func(logging.Options) (string, func() error, error) { return "", func() error { return nil }, nil }
	c := &bridgeClient{t: t, in: inW, messages: make(chan bridgeAnything, 1000), exit: make(chan int, 1), power: &countedPower{}, app: ta}
	ta.newPower = func() power.Inhibitor { return c.power }
	go func() {
		defer close(c.messages)
		sc := bufio.NewScanner(outR)
		for sc.Scan() {
			var m bridgeAnything
			if err := json.Unmarshal(sc.Bytes(), &m); err != nil {
				t.Errorf("not JSON: %q", sc.Text())
			}
			c.messages <- m
		}
	}()
	go func() {
		c.exit <- ta.run(append(args, "bridge")...)
		outW.Close()
	}()
	t.Cleanup(c.quit)
	if m := c.next(); m.Type != "hello" || m.Protocol != bridgeProtocol || m.Version != "1.5.3" {
		t.Fatalf("first message %+v", m)
	}
	return c
}

// quit closes stdin, as the app does when it ends, however it ends.
func (c *bridgeClient) quit() {
	c.in.Close()
	select {
	case code := <-c.exit:
		c.exit <- code
		if code != ExitOK {
			c.t.Errorf("exit %d: %s", code, c.app.stderr)
		}
	case <-time.After(10 * time.Second):
		c.t.Fatal("the bridge did not end")
	}
	if n := c.power.held.Load(); n != 0 {
		c.t.Errorf("%d power holds left", n)
	}
}

func (c *bridgeClient) next() bridgeAnything {
	c.t.Helper()
	select {
	case m, ok := <-c.messages:
		if !ok {
			c.t.Fatal("the bridge ended")
		}
		if m.Type == "state" {
			c.last = m
		}
		return m
	case <-time.After(10 * time.Second):
		c.t.Fatal("no message")
	}
	return bridgeAnything{}
}

func (c *bridgeClient) until(what string, is func(bridgeAnything) bool) bridgeAnything {
	c.t.Helper()
	for range 200 {
		if m := c.next(); is(m) {
			return m
		}
	}
	c.t.Fatalf("no %s", what)
	return bridgeAnything{}
}

// state waits until the state, as the app would show it, is as described.
func (c *bridgeClient) state(what string, is func(bridgeState) bool) bridgeAnything {
	c.t.Helper()
	if c.last.Type != "" && is(c.last.State) {
		return c.last
	}
	return c.until(what, func(m bridgeAnything) bool { return m.Type == "state" && is(m.State) })
}

// request sends one request and returns its reply.
func (c *bridgeClient) request(fields string) bridgeAnything {
	c.t.Helper()
	c.id++
	fmt.Fprintf(c.in, `{"id":%d,%s}`+"\n", c.id, fields)
	return c.until("reply", func(m bridgeAnything) bool { return m.Type == "reply" && m.ID == c.id })
}

func (c *bridgeClient) ok(fields string) {
	c.t.Helper()
	if r := c.request(fields); !r.OK {
		c.t.Fatalf("%s: %+v", fields, r)
	}
}

func running(s bridgeState) bool { return s.Snapshot != nil && s.Snapshot.Running }
func idle(s bridgeState) bool    { return s.Snapshot == nil && s.PID == 0 }

func TestBridgeRunsASession(t *testing.T) {
	c := startBridge(t)
	c.state("empty state", idle)
	c.ok(`"cmd":"start","args":["--duration=2h","--battery=20","--keep-display=false"]`)
	m := c.state("session", running)
	s := m.State
	if !s.Own || s.PID != os.Getpid() || s.Origin != ipc.OriginApp || s.Snapshot.KeepDisplay || s.Snapshot.Battery.Threshold != 20 || s.Snapshot.EndsAt == nil {
		t.Fatalf("state %+v, %+v", s, s.Snapshot)
	}
	ta := newTestApp(t) // the command line sees and controls it
	if code := ta.run("status"); code != ExitOK || !strings.Contains(ta.stdout.String(), "started by the menu bar app") {
		t.Fatalf("status: exit %d: %s%s", code, ta.stdout, ta.stderr)
	}

	c.ok(`"cmd":"pause","seconds":3600`)
	c.state("pause", func(s bridgeState) bool {
		return running(s) && s.Snapshot.Paused == "user" && s.Snapshot.PausedUntil != nil
	})
	if n := c.power.held.Load(); n != 0 {
		t.Errorf("%d holds while paused", n)
	}
	c.ok(`"cmd":"resume"`)
	c.state("resume", func(s bridgeState) bool { return running(s) && s.Snapshot.Paused == "" })
	c.ok(`"cmd":"extend","seconds":900`)
	c.state("later end", func(s bridgeState) bool { return *s.Snapshot.Remaining > 2*3600 })
	c.ok(`"cmd":"set_end","clock":"` + time.Now().Add(30*time.Minute).Format("15:04") + `"`)
	c.state("new end", func(s bridgeState) bool { return *s.Snapshot.Remaining < 3600 })

	c.ok(`"cmd":"stop"`)
	if m = c.last; m.Event == nil || m.Event.Type != "stopped" {
		m = c.until("stop", func(m bridgeAnything) bool { return m.Event != nil && m.Event.Type == "stopped" })
	}
	if m.Event.Reason != "user" || running(m.State) {
		t.Fatalf("stopped: %+v %+v", m.Event, m.State.Snapshot)
	}
	c.state("empty state", idle)
	if r := c.request(`"cmd":"pause"`); r.OK || r.Error != "no keepalive is running" {
		t.Fatalf("pause without a session: %+v", r)
	}
}

func TestBridgeStartsAgainWithOtherSettings(t *testing.T) {
	c := startBridge(t)
	c.ok(`"cmd":"start"`)
	if r := c.request(`"cmd":"start","args":["--battery=500"]`); r.OK || !strings.Contains(r.Error, "between 1 and 100") {
		t.Fatalf("bad flag: %+v", r)
	}
	if n := c.power.held.Load(); n != 1 {
		t.Fatalf("a bad flag ended the running session (%d holds)", n)
	}
	c.ok(`"cmd":"start","args":["--duration=1h"]`)
	c.state("the new session", func(s bridgeState) bool { return running(s) && s.Snapshot.EndsAt != nil })
	if n := c.power.held.Load(); n != 1 {
		t.Fatalf("%d holds", n)
	}
	for args, want := range map[string]string{
		`["--nope"]`: "unknown flag", `["now"]`: `unexpected argument "now"`, `["--profile=home"]`: "no profile",
		`["--duration=1h","--clock=17:00"]`: "cannot be used together",
	} {
		if r := c.request(`"cmd":"start","args":` + args); r.OK || !strings.Contains(r.Error, want) {
			t.Errorf("%s: %+v", args, r)
		}
	}
}

// TestBridgeEndsWithTheApp: the app may crash; its session must not go on.
func TestBridgeEndsWithTheApp(t *testing.T) {
	c := startBridge(t)
	c.ok(`"cmd":"start"`)
	c.quit() // checks the holds
	ta := newTestApp(t)
	if code := ta.run("status"); code != ExitNoInstance {
		t.Fatalf("status after quitting: exit %d", code)
	}
}

func TestBridgeFollowsAndReplacesAnother(t *testing.T) {
	c := startBridge(t)
	c.state("empty state", idle)
	other := startInstanceFrom(t, timedSnap(), ipc.OriginService)
	s := c.state("the other session", running).State
	if s.Own && s.PID != os.Getpid() || s.Origin != ipc.OriginService || s.Version != "2.0.0" {
		t.Fatalf("state %+v", s)
	}
	r := c.request(`"cmd":"start"`)
	if r.OK || r.Code != "running" || !strings.Contains(r.Error, "started by service") {
		t.Fatalf("start next to another: %+v", r)
	}
	if r := c.request(`"cmd":"extend","seconds":60`); r.OK || !strings.Contains(r.Error, "the login service has no end time") {
		t.Fatalf("extend: %+v", r)
	}
	c.ok(`"cmd":"set_active","active":true`)
	c.ok(`"cmd":"start","replace":true`)
	c.state("the app's session", func(s bridgeState) bool { return running(s) && s.Origin == ipc.OriginApp })
	if got := strings.Join(other.recorded(), ","); !strings.HasPrefix(got, "active on") || !strings.Contains(got, "stop") {
		t.Fatalf("the other one was asked %q", got)
	}
}

func TestBridgeReportsAnIdleUI(t *testing.T) {
	startInstance(t, session.Snapshot{})
	c := startBridge(t)
	c.state("the open UI", func(s bridgeState) bool { return s.PID == os.Getpid() && s.Snapshot == nil })
	if r := c.request(`"cmd":"pause"`); r.OK || !strings.Contains(r.Error, "no session is running") {
		t.Fatalf("%+v", r)
	}
}

func TestBridgeRefusesNonsense(t *testing.T) {
	c := startBridge(t)
	fmt.Fprintln(c.in, "nonsense")
	if r := c.until("reply", func(m bridgeAnything) bool { return m.Type == "reply" }); r.OK || !strings.Contains(r.Error, "malformed request") {
		t.Fatalf("%+v", r)
	}
	c.ok(`"cmd":"start"`)
	for fields, want := range map[string]string{
		`"cmd":"dance"`: `unknown command "dance"`, `"cmd":"set_active"`: "needs", `"cmd":"set_end","clock":"25:00"`: "25:00",
	} {
		if r := c.request(fields); r.OK || !strings.Contains(r.Error, want) {
			t.Errorf("%s: %+v", fields, r)
		}
	}
}

func TestBridgeReportsWhyNothingStarted(t *testing.T) {
	c := startBridge(t)
	c.app.newPower = func() power.Inhibitor { return failingPower{} }
	r := c.request(`"cmd":"start"`)
	if r.OK || !strings.Contains(r.Error, "no inhibitor answered") || r.Hint != "start a desktop session" {
		t.Fatalf("%+v", r)
	}
}

// TestBridgeUsesItsConfigFile: --config of the bridge counts for its sessions.
func TestBridgeUsesItsConfigFile(t *testing.T) {
	path := t.TempDir() + "/c.toml"
	if err := os.WriteFile(path, []byte("battery = 44\nduration = 90\nactive_idle = \"5m\"\n[profiles.work]\nbattery = 33\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	c := startBridge(t, "--config", path)
	c.ok(`"cmd":"start","args":["--profile=work"]`)
	c.state("the profile", func(s bridgeState) bool {
		return running(s) && s.Snapshot.Battery.Threshold == 33 && s.Snapshot.EndsAt != nil
	})
	// Without a profile the app's own choices are all there is to a limit.
	c.ok(`"cmd":"start"`)
	c.state("no limits", func(s bridgeState) bool {
		return running(s) && s.Snapshot.Battery.Threshold == 0 && s.Snapshot.EndsAt == nil
	})
}
