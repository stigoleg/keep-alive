package cli

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"os/signal"
	"sync"
	"time"

	"github.com/spf13/cobra"

	"github.com/stigoleg/keep-alive/v2/internal/cli/output"
	"github.com/stigoleg/keep-alive/v2/internal/ipc"
	"github.com/stigoleg/keep-alive/v2/internal/logging"
	"github.com/stigoleg/keep-alive/v2/internal/session"
	"github.com/stigoleg/keep-alive/v2/internal/util"
)

// bridgeProtocol is the version of the messages below; the menu bar app
// ships with the keepalive it runs, so it only guards against a mix-up.
const bridgeProtocol = 1

// bridgePoll is how often the bridge looks for a keepalive that something
// else started; a variable so tests can shorten it.
var bridgePoll = 2 * time.Second

// bridgeCommand is what the menu bar app runs: one process for as long as
// the app is open, which hosts the session the app starts and follows and
// controls any other one.
//
// Messages are JSON objects, one per line. On stdout:
//
//	{"type":"hello","protocol":1,"version":"2.1.0"}
//	{"type":"state","state":{…}}                   the running session changed, or there is none
//	{"type":"state","state":{…},"event":{…}}       and what happened
//	{"type":"notify","title":"…","body":"…"}       a notification for the app to show
//	{"type":"reply","id":1,"ok":true}              one per request
//	{"type":"reply","id":1,"ok":false,"error":"…","hint":"…","code":"running"}
//
// Requests on stdin, answered in order:
//
//	{"id":1,"cmd":"start","args":["--duration=2h","--active"],"replace":false}
//	{"id":2,"cmd":"stop"}
//	{"id":3,"cmd":"pause","seconds":3600}          without "seconds" until resume
//	{"id":4,"cmd":"resume"}
//	{"id":5,"cmd":"extend","seconds":-900}
//	{"id":6,"cmd":"set_end","clock":"17:00"}
//	{"id":7,"cmd":"set_active","active":true}
//
// start takes the session flags of the command line. It ends an earlier
// session of the app; when another keepalive runs, it fails with the code
// "running" unless "replace" is true. The session ends when stdin closes,
// so it never outlives the app.
func (a *App) bridgeCommand() *cobra.Command {
	return &cobra.Command{
		Use:    "bridge",
		Short:  "Serve the menu bar app over stdin and stdout",
		Long:   `Used by the KeepAlive menu bar app; not meant to be run by hand.`,
		Hidden: true,
		Args:   cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			ctx, stop := signal.NotifyContext(cmd.Context(), stopSignals()...)
			defer stop()
			b := &bridge{app: a, ctx: ctx, enc: json.NewEncoder(a.Stdout), kick: make(chan struct{}, 1)}
			if path, explicit, err := a.configPath(cmd); err == nil && explicit {
				b.configFile = path
			}
			b.enc.SetEscapeHTML(false)
			return b.run()
		},
	}
}

type bridgeRequest struct {
	ID      int64    `json:"id"`
	Cmd     string   `json:"cmd"`
	Args    []string `json:"args"`
	Replace bool     `json:"replace"`
	Seconds int64    `json:"seconds"`
	Clock   string   `json:"clock"`
	Active  *bool    `json:"active"`
}

type bridgeHello struct {
	Type     string `json:"type"`
	Protocol int    `json:"protocol"`
	Version  string `json:"version"`
}

type bridgeReply struct {
	Type  string `json:"type"`
	ID    int64  `json:"id"`
	OK    bool   `json:"ok"`
	Error string `json:"error,omitempty"`
	Hint  string `json:"hint,omitempty"`
	Code  string `json:"code,omitempty"`
}

type bridgeNotice struct {
	Type  string `json:"type"`
	Title string `json:"title"`
	Body  string `json:"body"`
}

type bridgeStateMessage struct {
	Type  string       `json:"type"`
	State bridgeState  `json:"state"`
	Event *bridgeEvent `json:"event,omitempty"`
}

// bridgeState is the running keepalive. Own says that this process hosts
// it; PID is 0 when there is none, and Snapshot.Running false when an
// interactive UI is open without a session.
type bridgeState struct {
	Own      bool                 `json:"own"`
	PID      int                  `json:"pid"`
	Version  string               `json:"version"`
	Origin   string               `json:"origin"`
	Snapshot *output.JSONSnapshot `json:"snapshot"`
}

type bridgeEvent struct {
	Time    string `json:"time"`
	Type    string `json:"type"`
	Message string `json:"message"`
	Reason  string `json:"reason"`
}

type bridge struct {
	app        *App
	ctx        context.Context
	configFile string        // --config of the bridge, for its sessions
	kick       chan struct{} // look for the running keepalive now

	mu  sync.Mutex // guards enc
	enc *json.Encoder

	own *ownSession // only used by the goroutine that handles requests
}

// ownSession is the session this process hosts; done closes once it has
// ended and given up the control socket.
type ownSession struct {
	*session.Session
	done chan struct{}
}

func (b *bridge) run() error {
	_, _, _ = b.app.logSetup(logging.Options{}) // stderr is the app's
	if err := b.send(bridgeHello{Type: "hello", Protocol: bridgeProtocol, Version: b.app.Version}); err != nil {
		return runtimeErr(err, "")
	}
	ctx, cancel := context.WithCancel(b.ctx)
	followed := make(chan struct{})
	go func() {
		defer close(followed)
		b.follow(ctx)
	}()

	requests := make(chan []byte)
	go func() {
		defer close(requests)
		in := bufio.NewScanner(b.app.Stdin)
		in.Buffer(nil, ipc.MaxRequestSize)
		for in.Scan() {
			select {
			case requests <- append([]byte(nil), in.Bytes()...):
			case <-ctx.Done():
				return
			}
		}
	}()
	for open := true; open; {
		var line []byte
		select {
		case <-ctx.Done():
			open = false
		case line, open = <-requests:
			if open {
				b.answer(line)
			}
		}
	}
	b.stopOwn(session.ReasonUser)
	cancel()
	<-followed
	return nil
}

func (b *bridge) send(message any) error {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.enc.Encode(message)
}

// Notify hands a notification to the app, which shows it under its own name.
func (b *bridge) Notify(_ context.Context, title, body string) error {
	return b.send(bridgeNotice{Type: "notify", Title: title, Body: body})
}

func (b *bridge) answer(line []byte) {
	var req bridgeRequest
	err := json.Unmarshal(line, &req)
	if err != nil {
		err = fmt.Errorf("malformed request: %w", err)
	} else {
		err = b.handle(req)
	}
	reply := bridgeReply{Type: "reply", ID: req.ID, OK: err == nil}
	if err != nil {
		reply.Error = err.Error()
		var ee *ExitError
		if errors.As(err, &ee) {
			reply.Hint = ee.Hint
		}
		if errors.Is(err, ipc.ErrAlreadyRunning) {
			reply.Code = "running"
		}
	}
	_ = b.send(reply)
}

func (b *bridge) handle(req bridgeRequest) error {
	ctx := b.ctx
	switch req.Cmd {
	case "start":
		return b.start(req.Args, req.Replace)
	case "stop":
		if b.stopOwn(session.ReasonUser) {
			return nil
		}
		c, err := dial(ctx)
		if err != nil {
			return err
		}
		return remote(c.Stop(ctx))
	}
	c, _, err := dialSession(ctx)
	if err != nil {
		return err
	}
	seconds := time.Duration(req.Seconds) * time.Second
	switch req.Cmd {
	case "pause":
		return remote(c.Pause(ctx, seconds))
	case "resume":
		return remote(c.Resume(ctx))
	case "extend":
		_, err := moveEnd(ctx, c, seconds, time.Time{})
		return err
	case "set_end":
		until, err := util.NextClockTime(req.Clock, b.app.Now())
		if err != nil {
			return usageErr(err, "")
		}
		_, err = moveEnd(ctx, c, 0, until)
		return err
	case "set_active":
		if req.Active == nil {
			return usageErr(errors.New(`set_active needs "active"`), "")
		}
		return remote(c.SetActive(ctx, *req.Active))
	}
	return usageErr(fmt.Errorf("unknown command %q", req.Cmd), "")
}

func remote(err error) error {
	if err != nil {
		return controlErr(err)
	}
	return nil
}

// start runs a session with the flags in args and returns once it keeps the
// machine awake, or with the reason why it does not.
func (b *bridge) start(args []string, replace bool) error {
	a := b.app
	var sf sessionFlags
	cmd := &cobra.Command{Use: "keepalive"}
	a.addSessionFlags(cmd, &sf)
	cmd.Flags().String("config", "", "")
	if b.configFile != "" {
		_ = cmd.Flags().Set("config", b.configFile)
	}
	if err := cmd.ParseFlags(args); err != nil {
		return usageErr(err, "")
	}
	if rest := cmd.Flags().Args(); len(rest) > 0 {
		return usageErr(fmt.Errorf("unexpected argument %q", rest[0]), "")
	}
	sf.replace = replace
	p, err := a.plan(cmd, &sf, ipc.OriginApp)
	if err != nil {
		return err
	}
	b.stopOwn(session.ReasonUser)
	closeLog, err := a.startLogging(p)
	if err != nil {
		return err
	}
	srv, err := a.claimInstance(b.ctx, p)
	if err != nil {
		closeLog()
		return err
	}
	deps := a.deps(p)
	if deps.Notifier != nil {
		deps.Notifier = b
	}
	own := &ownSession{Session: session.New(p.Session, deps), done: make(chan struct{})}
	events, unsubscribe := own.Subscribe()
	defer unsubscribe()
	var res session.Result
	go func() {
		defer close(own.done)
		stopServing := serve(context.WithoutCancel(b.ctx), srv, own)
		res = own.Run(context.WithoutCancel(b.ctx))
		stopServing()
		closeLog()
		_, _, _ = a.logSetup(logging.Options{})
	}()
	for ev := range events {
		if ev.Type == session.EventStarted {
			b.own = own
			b.lookNow()
			return nil
		}
	}
	<-own.done
	if err := resultError(res); err != nil {
		return err
	}
	return runtimeErr(errors.New("the session ended at once"), "")
}

// stopOwn ends the session of this process and reports whether there was one.
func (b *bridge) stopOwn(r session.Reason) bool {
	if b.own == nil {
		return false
	}
	select {
	case <-b.own.done: // ended earlier on its own
		b.own = nil
		return false
	default:
	}
	b.own.Stop(r)
	<-b.own.done
	b.own = nil
	return true
}

func (b *bridge) lookNow() {
	select {
	case b.kick <- struct{}{}:
	default:
	}
}

// follow reports the running keepalive, whoever started it, until ctx ends.
func (b *bridge) follow(ctx context.Context) {
	reported := -1 // the pid of the keepalive without a session reported last, 0 for none
	for ctx.Err() == nil {
		pid, followed := b.followOne(ctx)
		if followed {
			reported = -1
			continue
		}
		if ctx.Err() == nil && pid != reported {
			reported = pid
			_ = b.send(bridgeStateMessage{Type: "state", State: bridgeState{PID: pid}})
		}
		select {
		case <-ctx.Done():
		case <-b.kick:
		case <-time.After(bridgePoll):
		}
	}
}

// followOne reports the running session until it ends. Without one it
// returns at once, with the pid of a keepalive that is open but idle.
func (b *bridge) followOne(ctx context.Context) (pid int, followed bool) {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	c, err := ipc.Dial(ctx)
	if err != nil {
		return 0, false
	}
	events, err := c.Subscribe(ctx) // first, so that nothing is missed
	if err != nil {
		return 0, false
	}
	st, err := c.Status(ctx)
	if err != nil {
		return 0, false
	}
	if !st.Snapshot.Running {
		return st.PID, false
	}
	state := bridgeState{Own: st.PID == os.Getpid(), PID: st.PID, Version: st.Version, Origin: st.Origin, Snapshot: &st.Snapshot}
	if b.send(bridgeStateMessage{Type: "state", State: state}) != nil {
		return 0, false
	}
	for ev := range events {
		snap := ev.Snapshot
		state.Snapshot = &snap
		err := b.send(bridgeStateMessage{Type: "state", State: state,
			Event: &bridgeEvent{Time: ev.Time, Type: ev.Type, Message: ev.Message, Reason: ev.Reason}})
		if err != nil {
			slog.Debug("bridge: the app is gone", "err", err)
			return 0, false
		}
	}
	select { // it may still be closing its socket
	case <-ctx.Done():
	case <-time.After(100 * time.Millisecond):
	}
	return 0, true
}
