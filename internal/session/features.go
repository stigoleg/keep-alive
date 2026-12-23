package session

import (
	"context"
	"fmt"
	"log/slog"
	"os"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/stigoleg/keep-alive/v2/internal/activity"
	"github.com/stigoleg/keep-alive/v2/internal/proc"
)

// ---- work hours ----

// local is t in the time zone the user is in now.
func (l *loop) local(t time.Time) time.Time {
	if zone := l.s.deps.Zone; zone != nil {
		return t.In(zone())
	}
	return t
}

// armSchedule records the next schedule change and arms its timer.
func (l *loop) armSchedule(now time.Time) {
	sched := l.s.cfg.Schedule
	if sched == nil {
		return
	}
	next, _ := sched.Next(now)
	next = next.Round(0) // wall clock, like EndsAt
	l.snap.NextChange = next
	switch {
	case next.IsZero(): // always on: nothing ever changes
		if l.schedTimer != nil {
			l.schedTimer.Stop()
		}
	case l.schedTimer == nil:
		l.schedTimer = l.clk.NewTimer(next.Sub(now))
	default:
		l.schedTimer.Reset(next.Sub(now))
	}
}

// checkSchedule enters or leaves the work hours when the clock says so. It
// runs on the transition timer and on every heartbeat, so a missed timer
// (sleep, a changed clock or time zone) corrects itself.
func (l *loop) checkSchedule() {
	sched := l.s.cfg.Schedule
	if sched == nil {
		return
	}
	now := l.local(l.clk.Now().Round(0)) // wall clock, like EndsAt
	in := sched.In(now)
	changed := in != l.inWindow
	if changed {
		wasAwake := l.awake()
		l.inWindow, l.snap.InWindow = in, in
		l.wake(wasAwake)
	}
	l.armSchedule(now)
	if changed {
		msg := l.scheduleMessage(now)
		slog.Info("session: " + msg)
		l.emit(EventSchedule, "", msg)
	}
}

// awake reports whether the session keeps the machine awake now: inside
// the work hours and paused neither by the battery nor by the user.
func (l *loop) awake() bool { return l.inWindow && !l.batteryLow && !l.userPaused }

// paused is Snapshot.Paused.
func (l *loop) paused() Pause {
	until, start := l.snap.PausedUntil, l.snap.NextChange
	switch {
	case l.userPaused && (l.inWindow || until.IsZero() || until.After(start)):
		return PauseUser
	case !l.inWindow:
		return PauseSchedule
	case l.batteryLow:
		return PauseBattery
	}
	return ""
}

// setBatteryLow pauses or resumes for the battery.
func (l *loop) setBatteryLow(low bool) {
	wasAwake := l.awake()
	l.batteryLow = low
	l.wake(wasAwake)
}

// pauseUser pauses for d, or until resumeUser when d is not positive.
func (l *loop) pauseUser(d time.Duration) {
	wasAwake := l.awake()
	l.userPaused = true
	l.snap.PausedUntil = time.Time{}
	msg := "paused until resumed"
	if d > 0 {
		now := l.clk.Now().Round(0) // wall clock, like EndsAt
		l.snap.PausedUntil = now.Add(d)
		if l.pauseTimer == nil {
			l.pauseTimer = l.clk.NewTimer(d)
		} else {
			l.pauseTimer.Reset(d)
		}
		msg = "paused until " + ClockText(l.local(now), l.snap.PausedUntil)
	} else if l.pauseTimer != nil {
		l.pauseTimer.Stop()
	}
	l.wake(wasAwake)
	slog.Info("session: " + msg)
	l.emit(EventSnapshot, "", msg)
}

// resumeUser ends the user's pause; the work hours or the battery may keep
// the session paused.
func (l *loop) resumeUser() {
	if !l.userPaused {
		return
	}
	wasAwake := l.awake()
	l.userPaused = false
	l.snap.PausedUntil = time.Time{}
	if l.pauseTimer != nil {
		l.pauseTimer.Stop()
	}
	l.wake(wasAwake)
	msg := "resumed"
	switch l.paused() {
	case PauseSchedule:
		msg += "; " + l.scheduleMessage(l.local(l.clk.Now()))
	case PauseBattery:
		msg += "; still paused by the battery"
	}
	slog.Info("session: " + msg)
	l.emit(EventSnapshot, "", msg)
}

// checkPause ends the user's pause when the wall clock says so. Like the
// work hours it runs on its timer and on every heartbeat.
func (l *loop) checkPause() {
	if l.snap.PausedUntil.IsZero() {
		return
	}
	if left := l.snap.PausedUntil.Sub(l.clk.Now().Round(0)); left > 0 {
		l.pauseTimer.Reset(left)
		return
	}
	l.resumeUser()
}

// wake resumes or pauses after the work hours, the battery or the user
// changed what awake reports.
func (l *loop) wake(wasAwake bool) {
	switch now := l.awake(); {
	case now && !wasAwake:
		l.resume()
	case !now && wasAwake:
		l.pause()
	}
}

// resume acquires the power hold and restarts simulated activity.
func (l *loop) resume() {
	hold, err := l.s.deps.Power.Acquire(l.ctx, l.powerOptions())
	if err != nil {
		l.powerFailed(err)
	} else {
		l.hold = hold
		l.watchPower()
		l.snap.PowerHold = hold.Describe()
	}
	if l.snap.Active {
		l.startActivity()
	}
}

// pause stops simulated activity and releases the power hold.
func (l *loop) pause() {
	l.stopActivity()
	l.snap.Activity = activity.Status{State: activity.StateOff}
	if l.powerRetry != nil {
		l.powerRetry.Stop()
	}
	_ = l.releaseHold()
}

// releaseHold releases the current hold, if any, and reports a failure as a
// warning.
func (l *loop) releaseHold() error {
	l.powerLost = nil
	l.snap.PowerHold = ""
	if l.hold == nil {
		return nil
	}
	err := l.hold.Release()
	l.hold = nil
	if err != nil {
		slog.Warn("session: releasing the power hold failed", "err", err)
		l.emit(EventWarning, "", fmt.Sprintf("could not release the power hold: %v", err))
	}
	return err
}

func (l *loop) scheduleMessage(now time.Time) string {
	next := l.snap.NextChange
	if l.inWindow {
		msg := "work hours started"
		if !next.IsZero() {
			msg = fmt.Sprintf("work hours started (until %s)", ClockText(now, next))
		}
		if l.userPaused {
			msg += "; still paused"
		}
		return msg
	}
	return fmt.Sprintf("outside work hours until %s", ClockText(now, next))
}

// ClockText formats t as "16:00" when it falls on now's day, else as
// "Mon 08:00".
func ClockText(now, t time.Time) string {
	t = t.In(now.Location())
	y1, m1, d1 := now.Date()
	y2, m2, d2 := t.Date()
	if y1 == y2 && m1 == m2 && d1 == d2 {
		return t.Format("15:04")
	}
	return t.Format("Mon 15:04")
}

// ---- process watch ----

// SystemProcesses is the system process list without this process, so
// "--while keepalive" does not watch itself.
func SystemProcesses() proc.Lister { return excludeSelf{proc.System()} }

type excludeSelf struct{ proc.Lister }

func (e excludeSelf) FindByName(name string) ([]proc.Process, error) {
	procs, err := e.Lister.FindByName(name)
	self := os.Getpid()
	return slices.DeleteFunc(slices.Clone(procs), func(p proc.Process) bool { return p.PID == self }), err
}

func (l *loop) startWatch() error {
	cfg := l.s.cfg
	if len(cfg.WatchPIDs) == 0 && cfg.WatchProcess == "" {
		return nil
	}
	ctx, cancel := context.WithCancel(l.ctx)
	w := proc.NewWatcher(l.clk, WatchInterval, l.s.deps.Processes)
	exits, err := w.Watch(ctx, cfg.WatchPIDs, cfg.WatchProcess)
	if err != nil {
		cancel()
		return err
	}
	l.watchExit, l.cancelWatch = exits, cancel
	return nil
}

func (l *loop) exitMessage(ex proc.Exit) string {
	if cfg := l.s.cfg; len(cfg.WatchPIDs) == 0 && cfg.WatchProcess != "" {
		return cfg.WatchProcess + " exited"
	}
	return ex.Reason
}

// watchDescription is Snapshot.Watching: "make", "zoom", "process 42",
// "processes 1, 2", "zoom and process 42".
func watchDescription(command string, pids []int, name string) string {
	var parts []string
	if command != "" {
		parts = append(parts, command)
	}
	if name != "" {
		parts = append(parts, name)
	}
	pids = slices.Compact(slices.Sorted(slices.Values(pids)))
	if len(pids) > 0 {
		s := make([]string, len(pids))
		for i, pid := range pids {
			s[i] = strconv.Itoa(pid)
		}
		label := "process "
		if len(pids) > 1 {
			label = "processes "
		}
		parts = append(parts, label+strings.Join(s, ", "))
	}
	if len(parts) < 2 {
		return strings.Join(parts, "")
	}
	return strings.Join(parts[:len(parts)-1], ", ") + " and " + parts[len(parts)-1]
}

// WatchingSeveral reports whether a Snapshot.Watching names more than one
// process ("processes 1, 2", "zoom and process 42"), for "run" or "runs".
func WatchingSeveral(watching string) bool {
	return strings.HasPrefix(watching, "processes ") || strings.Contains(watching, " and ")
}

// ---- notifications ----

// Notification kinds; each is rate-limited separately.
const (
	notifyStopped  = "stopped"
	notifyActivity = "activity"
	notifyPower    = "power"
)

// notify shows a desktop notification in the background, at most once per
// kind every NotifyInterval (or as Deps.NotifyLimiter decides). Failures are only logged; Run waits for
// pending notifications before it returns.
func (l *loop) notify(kind, title, body string) {
	n := l.s.deps.Notifier
	if n == nil {
		return
	}
	now := l.clk.Now().Round(0) // wall clock, so time asleep counts
	if lim := l.s.deps.NotifyLimiter; lim != nil {
		if !lim.Allow(kind, now) {
			return
		}
	} else {
		if last, ok := l.notified[kind]; ok && now.Sub(last) < NotifyInterval {
			return
		}
		l.notified[kind] = now
	}
	l.notifying.Add(1)
	go func() {
		defer l.notifying.Done()
		if err := n.Notify(context.Background(), title, body); err != nil {
			slog.Debug("session: notification failed", "kind", kind, "err", err)
		}
	}()
}

func (l *loop) notifyDegraded(st activity.Status) {
	body := st.Reason
	if st.Hint != "" {
		body += ". " + st.Hint
	}
	l.notify(notifyActivity, "Keep-Alive: activity simulation not working", body)
}
