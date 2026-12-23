package cli

import (
	"context"
	"fmt"
	"time"

	"github.com/spf13/cobra"

	"github.com/stigoleg/keep-alive/v2/internal/cli/output"
	"github.com/stigoleg/keep-alive/v2/internal/config"
	"github.com/stigoleg/keep-alive/v2/internal/ipc"
	"github.com/stigoleg/keep-alive/v2/internal/session"
)

func (a *App) pauseCommand() *cobra.Command {
	return &cobra.Command{
		Use:   "pause [DURATION]",
		Short: "Let the machine sleep for a while",
		Long: `Pause the running keepalive: the machine may sleep and no activity is
simulated, for DURATION (minutes, or a duration such as "1h") or until
"keepalive resume". Pausing again replaces the earlier pause.

A keepalive with an end time still ends then. A pause does not outlive
keepalive: a login service starts again at the next login.`,
		Example: `  keepalive pause
  keepalive pause 1h`,
		Args: cobra.MaximumNArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			var d time.Duration
			if len(args) == 1 {
				var err error
				if d, err = config.ParseDuration(args[0]); err != nil {
					return usageErr(err, `e.g. "keepalive pause 1h", or "keepalive pause" to pause until "keepalive resume"`)
				}
			}
			c, _, err := dialSession(cmd.Context())
			if err != nil {
				return err
			}
			if err := c.Pause(cmd.Context(), d); err != nil {
				return controlErr(err)
			}
			st, err := c.Status(cmd.Context())
			if err != nil {
				return controlErr(err)
			}
			snap := st.Snapshot
			if snap.PausedUntil == nil {
				fmt.Fprintln(a.Stdout, `paused until "keepalive resume"`)
			} else {
				fmt.Fprintf(a.Stdout, "paused until %s (%s)\n", a.clockText(*snap.PausedUntil), output.FormatDuration(d))
			}
			if snap.EndsAt != nil && (snap.PausedUntil == nil || !parseRFC3339(*snap.EndsAt).After(parseRFC3339(*snap.PausedUntil))) {
				fmt.Fprintf(a.Stdout, "keepalive still ends at %s\n", a.clockText(*snap.EndsAt))
			}
			return nil
		},
	}
}

func (a *App) resumeCommand() *cobra.Command {
	return &cobra.Command{
		Use:   "resume",
		Short: "End a pause and keep the machine awake again",
		Long: `End a "keepalive pause" before its time. Work hours and a low battery still
apply: outside them keepalive stays paused.`,
		Example: `  keepalive resume`,
		Args:    cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			c, before, err := dialSession(cmd.Context())
			if err != nil {
				return err
			}
			if err := c.Resume(cmd.Context()); err != nil {
				return controlErr(err)
			}
			st, err := c.Status(cmd.Context())
			if err != nil {
				return controlErr(err)
			}
			verb := "resumed"
			if snap := before.Snapshot; snap.Paused != string(session.PauseUser) && snap.PausedUntil == nil {
				verb = "nothing to resume"
			}
			fmt.Fprintf(a.Stdout, "%s: %s\n", verb, output.ShortStatus(statusInfo(st), a.Now()))
			return nil
		},
	}
}

// dialSession connects to the running instance and checks that it runs a
// session.
func dialSession(ctx context.Context) (*ipc.Client, ipc.Status, error) {
	c, err := dial(ctx)
	if err != nil {
		return nil, ipc.Status{}, err
	}
	st, err := c.Status(ctx)
	if err != nil {
		return nil, st, controlErr(err)
	}
	if !st.Snapshot.Running {
		return nil, st, errNoSession()
	}
	return c, st, nil
}

// clockText shows a time from a status reply on the user's clock.
func (a *App) clockText(rfc3339 string) string {
	return session.ClockText(a.Now(), parseRFC3339(rfc3339).In(a.Now().Location()))
}

func parseRFC3339(s string) time.Time {
	t, _ := time.Parse(time.RFC3339Nano, s)
	return t
}
