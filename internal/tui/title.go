package tui

import (
	"time"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/stigoleg/keep-alive/v2/internal/session"
)

// title is the text for the terminal's title: the state first, because tabs
// cut the end off. It changes at most once a minute while nothing happens.
func (m Model) title() string {
	const app = "keepalive"
	d, now := m.dash, m.now()
	s := d.snap
	state := "awake"
	switch {
	case m.screen != screenDashboard:
		return app
	case d.ended != "":
		state = "stopped"
	case !s.Running:
		return app
	case s.Paused == session.PauseUser && !s.PausedUntil.IsZero():
		state = "paused until " + session.ClockText(now, s.PausedUntil)
	case s.Paused == session.PauseUser, s.Paused == session.PauseBattery:
		state = "paused"
	case !s.InWindow:
		state = "paused"
		if !s.NextChange.IsZero() {
			state += " until " + session.ClockText(now, s.NextChange)
		}
	case problem(s):
		state = "action needed"
	case !s.EndsAt.IsZero():
		left := max(s.EndsAt.Sub(now), time.Second)
		state = span((left + time.Minute - 1).Truncate(time.Minute)) + " left"
	}
	return m.st.text(state + " · " + app)
}

// syncTitle sends the title when it has changed.
func (m Model) syncTitle() (Model, tea.Cmd) {
	if !m.titled {
		return m, nil
	}
	t := m.title()
	if t == m.lastTitle {
		return m, nil
	}
	m.lastTitle = t
	return m, tea.SetWindowTitle(t)
}
