package cli

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"time"

	"github.com/spf13/cobra"
	"github.com/spf13/pflag"

	"github.com/stigoleg/keep-alive/v2/internal/cli/output"
	"github.com/stigoleg/keep-alive/v2/internal/config"
	"github.com/stigoleg/keep-alive/v2/internal/ipc"
	"github.com/stigoleg/keep-alive/v2/internal/logging"
	"github.com/stigoleg/keep-alive/v2/internal/service"
)

func (a *App) serviceCommand() *cobra.Command {
	cmd := &cobra.Command{
		Use:   "service",
		Short: "Run keepalive in the background at every login",
		Long: `Run keepalive in the background, started at every login: a LaunchAgent on
macOS, a systemd user unit on Linux (an autostart entry without systemd) and a
Task Scheduler task on Windows. Only one keepalive runs at a time; control the
background one with "keepalive status", "keepalive stop", "keepalive active"
and "keepalive extend".`,
		Example: `  keepalive service install --schedule "Mon-Fri 08:00-16:00" -a
  keepalive service status
  keepalive service restart
  keepalive service uninstall`,
		Args: cobra.NoArgs,
	}
	cmd.AddCommand(a.serviceInstallCommand(), a.serviceStartCommand(), a.serviceRestartCommand(), a.serviceUninstallCommand(), a.serviceStatusCommand())
	return cmd
}

func (a *App) manager() (service.Manager, error) {
	m, err := a.ServiceManager()
	if err != nil {
		return nil, runtimeErr(err, "keepalive can install a login service on macOS, Linux and Windows")
	}
	return m, nil
}

func (a *App) serviceInstallCommand() *cobra.Command {
	var sf sessionFlags
	var replace bool
	cmd := &cobra.Command{
		Use:   "install [flags]",
		Short: "Install and start the login service",
		Long: `Install keepalive as a login service and start it now. It takes the same
session flags as keepalive itself; they are checked the same way and stored in
the service. Settings you do not pass here are read from the config file each
time the service starts, so later "keepalive config" edits apply from its next
start ("keepalive service restart" applies them now). Installing again replaces
the previous service. Limits that end a
session for good (-d, -c, --pid, --while) cannot be used; with --battery the
service pauses at the threshold and resumes 5 points above it or when the
machine is plugged in.

Only one keepalive runs at a time, so the service cannot start while one
started elsewhere runs: on a terminal install offers to stop it, and
--replace stops it without asking.`,
		Example: `  keepalive service install
  keepalive service install --schedule "Mon-Fri 08:00-16:00" -a
  keepalive service install --schedule "weekdays 08:00-16:00" --battery 20`,
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			if err := refuseOneShot(cmd.Flags()); err != nil {
				return err
			}
			p, err := a.plan(cmd, &sf, ipc.OriginService)
			if err != nil {
				return err
			}
			if p.Config.Sources["duration"].InFile() {
				// The service does not inherit this shell's environment, so
				// only the file's duration matters.
				fmt.Fprintf(a.Stderr, "keepalive: warning: %s\n", ignoredDurationWarning(config.SourceFile))
				fmt.Fprintf(a.Stderr, "hint: remove \"duration\" from %s\n", p.Config.Path)
			}
			args, err := serviceArgs(cmd.Flags())
			if err != nil {
				return err
			}
			exe, warning, err := a.ResolveExecutable()
			if err != nil {
				return runtimeErr(err, service.Hint(err))
			}
			if warning != "" {
				fmt.Fprintf(a.Stderr, "keepalive: warning: %s\n", warning)
			}
			m, err := a.manager()
			if err != nil {
				return err
			}
			blocking := a.blockingInstance(cmd.Context(), replace)
			spec := service.Spec{Executable: exe, Args: args, LogPath: serviceLogPath()}
			if err := m.Install(spec); err != nil {
				return runtimeErr(err, service.Hint(err))
			}
			st, err := m.Status()
			if err != nil {
				st = service.State{Detail: err.Error()}
			}
			a.printInstalled(m, spec, st, cmd.Flags())
			if blocking != "" {
				fmt.Fprintf(a.Stderr, "keepalive: warning: another keepalive is running (%s); the service will not start while it runs\n", blocking)
				fmt.Fprintln(a.Stderr, `hint: run "keepalive stop", then "keepalive service start"; or log out and back in`)
			}
			return nil
		},
	}
	a.addSessionFlags(cmd, &sf)
	cmd.Flags().BoolVar(&replace, "replace", false, "stop a keepalive that is already running, so the service can start now")
	return cmd
}

func (a *App) serviceStartCommand() *cobra.Command {
	var replace bool
	cmd := &cobra.Command{
		Use:   "start",
		Short: "Start the login service now",
		Long: `Start the installed login service without waiting for the next login, for
example after "keepalive stop". It keeps the settings it was installed with.

Only one keepalive runs at a time: when one started elsewhere runs, start
offers to stop it on a terminal, and --replace stops it without asking.`,
		Example: `  keepalive service start`,
		Args:    cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			return a.startService(cmd.Context(), replace, false)
		},
	}
	cmd.Flags().BoolVar(&replace, "replace", false, "stop a keepalive that is already running, so the service can start")
	return cmd
}

func (a *App) serviceRestartCommand() *cobra.Command {
	var replace bool
	cmd := &cobra.Command{
		Use:   "restart",
		Short: "Restart the login service, applying config changes",
		Long: `Stop the keepalive the login service runs, if any, and start it again with
the settings it was installed with. It reads the config file when it starts,
so this applies later "keepalive config" edits, and a new version after an
upgrade.`,
		Example: `  keepalive service restart`,
		Args:    cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			return a.startService(cmd.Context(), replace, true)
		},
	}
	cmd.Flags().BoolVar(&replace, "replace", false, "stop a keepalive that was started elsewhere, so the service can start")
	return cmd
}

// startService starts or restarts the installed service and says whether its
// keepalive answers.
func (a *App) startService(ctx context.Context, replace, restart bool) error {
	m, err := a.manager()
	if err != nil {
		return err
	}
	notInstalled := func() error {
		return runtimeErr(errors.New("the login service is not installed"), `install it with "keepalive service install"`)
	}
	if st, err := m.Status(); err == nil && !st.Installed {
		return notInstalled() // before anything is stopped
	}
	if !restart {
		if pid := a.serviceInstance(ctx); pid > 0 {
			fmt.Fprintf(a.Stdout, "the login service is running already (pid %d)\n", pid)
			return nil
		}
	}
	if blocking := a.blockingInstance(ctx, replace); blocking != "" {
		return &ExitError{Code: ExitFailure,
			Err:  fmt.Errorf("another keepalive is running (%s), so the service cannot start", blocking),
			Hint: `run "keepalive stop" first, or pass --replace`}
	}
	start, done := m.Start, "started"
	if restart {
		a.stopServiceInstance(ctx) // gracefully, before the manager ends it
		start, done = m.Restart, "restarted"
	}
	if err := start(); errors.Is(err, service.ErrNotInstalled) {
		return notInstalled()
	} else if err != nil {
		return runtimeErr(err, service.Hint(err))
	}
	for deadline := time.Now().Add(a.serviceWait); ; time.Sleep(100 * time.Millisecond) {
		if pid := a.serviceInstance(ctx); pid > 0 {
			fmt.Fprintf(a.Stdout, "%s the login service (%s, pid %d)\n", done, m.Name(), pid)
			return nil
		}
		if ctx.Err() != nil || !time.Now().Before(deadline) {
			break
		}
	}
	fmt.Fprintf(a.Stdout, "%s the login service (%s)\n", done, m.Name())
	fmt.Fprintln(a.Stderr, "keepalive: warning: its keepalive does not answer yet")
	fmt.Fprintln(a.Stderr, `hint: check "keepalive service status" in a moment, and "keepalive doctor" if it still does not run`)
	return nil
}

// serviceInstance is the pid of the running keepalive if the service started
// it, else 0.
func (a *App) serviceInstance(ctx context.Context) int {
	ctx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	if c, err := ipc.Dial(ctx); err == nil {
		if st, err := c.Status(ctx); err == nil && st.Origin == ipc.OriginService {
			return st.PID
		}
	}
	return 0
}

// blockingInstance deals with a keepalive that is running outside the
// service before installing or starting it: the service would find it and exit. With
// replace, or when the user agrees on a terminal, it is stopped. Otherwise
// it is described ("pid 42, started in a terminal") for a warning. The
// service's own keepalive does not count: installing replaces it.
func (a *App) blockingInstance(ctx context.Context, replace bool) string {
	dctx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	c, err := ipc.Dial(dctx)
	if err != nil {
		return ""
	}
	st, err := c.Status(dctx)
	if err != nil || st.Origin == ipc.OriginService {
		return ""
	}
	other := fmt.Sprintf("pid %d, started %s", st.PID, originPhrase(st.Origin))
	if !replace && a.StdinTTY && a.StdoutTTY {
		fmt.Fprintf(a.Stdout, "Another keepalive is running (%s).\nStop the running keepalive now so the service can start? [y/N] ", other)
		line, _ := bufio.NewReader(a.Stdin).ReadString('\n')
		answer := strings.ToLower(strings.TrimSpace(line))
		replace = answer == "y" || answer == "yes"
	}
	if !replace {
		return other
	}
	sctx, cancel := context.WithTimeout(ctx, stopWait)
	defer cancel()
	if err := c.Stop(sctx); err != nil {
		fmt.Fprintf(a.Stderr, "keepalive: warning: could not stop it: %v\n", err)
		return other
	}
	if err := waitGone(sctx, stopWait); err != nil {
		fmt.Fprintf(a.Stderr, "keepalive: warning: %v\n", err)
		return other
	}
	fmt.Fprintf(a.Stdout, "stopped keepalive (%s)\n", other)
	return ""
}

// originPhrase is "in a terminal", "by keepalive run", "by the login service".
func originPhrase(origin string) string {
	switch origin {
	case originRun:
		return "by keepalive run"
	case ipc.OriginService:
		return "by the login service"
	}
	return "in a terminal"
}

// refuseOneShot rejects limits that end a session for good: the service
// would stop and stay stopped until the next login.
func refuseOneShot(fs *pflag.FlagSet) error {
	for _, f := range []struct{ name, label string }{
		{"duration", "-d/--duration"},
		{"clock", "-c/--clock/--until"},
		{"pid", "--pid"},
		{"while", "--while"},
	} {
		if fs.Changed(f.name) {
			return usageErr(fmt.Errorf(`%s cannot be used with "keepalive service install"`, f.label),
				"a service runs at every login; use --schedule for work hours")
		}
	}
	return nil
}

// serviceArgs serializes the flags given on the command line, and only
// those, so everything else follows the config file at run time.
func serviceArgs(fs *pflag.FlagSet) ([]string, error) {
	var args []string
	var err error
	fs.Visit(func(f *pflag.Flag) {
		switch f.Name {
		case "plain", "json", "help", "replace": // about this terminal only
			return
		case "config", "log-file":
			// The service starts elsewhere: paths must not depend on the
			// working directory ("~" is expanded when it starts).
			p := f.Value.String()
			if !strings.HasPrefix(p, "~") {
				abs, aerr := filepath.Abs(p)
				if aerr != nil {
					err = aerr
					return
				}
				p = abs
			}
			args = append(args, "--"+f.Name+"="+p)
			return
		}
		if sv, ok := f.Value.(pflag.SliceValue); ok {
			for _, v := range sv.GetSlice() {
				args = append(args, "--"+f.Name+"="+v)
			}
			return
		}
		if f.Value.Type() == "bool" {
			if v, _ := strconv.ParseBool(f.Value.String()); v {
				args = append(args, "--"+f.Name)
				return
			}
		}
		args = append(args, "--"+f.Name+"="+f.Value.String())
	})
	if err != nil {
		return nil, runtimeErr(err, "")
	}
	return append(args, "--origin", ipc.OriginService), nil
}

// serviceLogPath receives the service's own output where the manager
// supports it (launchd).
func serviceLogPath() string {
	if runtime.GOOS == "darwin" {
		if home, err := os.UserHomeDir(); err == nil {
			return filepath.Join(home, "Library", "Logs", "keepalive", "service.log")
		}
	}
	if p, err := logging.DefaultPath(); err == nil {
		return filepath.Join(filepath.Dir(p), "service.log")
	}
	return ""
}

func (a *App) printInstalled(m service.Manager, spec service.Spec, st service.State, fs *pflag.FlagSet) {
	w := a.Stdout
	fmt.Fprintf(w, "installed the login service (%s)\n", m.Name())
	if st.Path != "" {
		fmt.Fprintf(w, "  file:   %s\n", st.Path)
	}
	fmt.Fprintf(w, "  runs:   %s\n", commandLine(spec))
	if st.Detail != "" {
		fmt.Fprintf(w, "  state:  %s\n", st.Detail)
	}
	if spec.LogPath != "" && m.Name() == "launchd" {
		fmt.Fprintf(w, "  output: %s\n", spec.LogPath)
	}
	fmt.Fprintln(w, "\nSettings not given as flags here come from the config file each time the")
	fmt.Fprintln(w, "service starts, so later config edits apply from its next start.")
	if active, _ := fs.GetBool("active"); runtime.GOOS == "darwin" && active {
		fmt.Fprintln(w, `macOS will ask to allow "keepalive" under Privacy & Security → Accessibility the first time it simulates activity.`)
	}
	fmt.Fprintln(w, `Check it with "keepalive service status" or "keepalive status".`)
}

func commandLine(spec service.Spec) string {
	parts := []string{quoteArg(spec.Executable), "--plain"}
	for _, a := range spec.Args {
		parts = append(parts, quoteArg(a))
	}
	return strings.Join(parts, " ")
}

func quoteArg(s string) string {
	if s != "" && !strings.ContainsAny(s, " \t\"'\\$&|;<>()*?") {
		return s
	}
	return strconv.Quote(s)
}

func (a *App) serviceUninstallCommand() *cobra.Command {
	return &cobra.Command{
		Use:   "uninstall",
		Short: "Stop and remove the login service",
		Long: `Stop the keepalive the login service started, if it is running, and remove
the service so it no longer starts at login. A keepalive started in a
terminal is left alone.`,
		Example: `  keepalive service uninstall`,
		Args:    cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			m, err := a.manager()
			if err != nil {
				return err
			}
			ctx := cmd.Context()
			stopped := a.stopServiceInstance(ctx)
			err = m.Uninstall()
			if errors.Is(err, service.ErrNotInstalled) {
				fmt.Fprintln(a.Stdout, "the login service is not installed; nothing to remove")
				return nil
			}
			if err != nil {
				return runtimeErr(err, service.Hint(err))
			}
			msg := fmt.Sprintf("removed the login service (%s)", m.Name())
			if stopped > 0 {
				msg += fmt.Sprintf(" and stopped its keepalive (pid %d)", stopped)
			}
			fmt.Fprintln(a.Stdout, msg)
			return nil
		},
	}
}

// stopServiceInstance stops the running keepalive if the service started
// it, and returns its pid (0 when nothing was stopped).
func (a *App) stopServiceInstance(ctx context.Context) int {
	ctx, cancel := context.WithTimeout(ctx, stopWait)
	defer cancel()
	c, err := ipc.Dial(ctx)
	if err != nil {
		return 0
	}
	st, err := c.Status(ctx)
	if err != nil || st.Origin != ipc.OriginService {
		return 0
	}
	if err := c.Stop(ctx); err != nil {
		return 0
	}
	if err := waitGone(ctx, stopWait); err != nil {
		fmt.Fprintf(a.Stderr, "keepalive: warning: %v\n", err)
	}
	return st.PID
}

// serviceJSON is what "keepalive service status --json" prints. Executable
// and Args (the flags given to "service install") are empty and null where
// they cannot be read back.
type serviceJSON struct {
	Manager    string   `json:"manager"`
	Installed  bool     `json:"installed"`
	Running    bool     `json:"running"`
	Detail     string   `json:"detail"`
	Path       string   `json:"path"`
	Restarts   int      `json:"restarts"`
	Executable string   `json:"executable"`
	Args       []string `json:"args"`
}

func (a *App) serviceStatusCommand() *cobra.Command {
	var asJSON bool
	cmd := &cobra.Command{
		Use:     "status",
		Short:   "Show whether the login service is installed and running",
		Long:    `Show the login service as the service manager sees it, and what the keepalive it runs is doing.`,
		Example: "  keepalive service status\n  keepalive service status --json",
		Args:    cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			m, err := a.manager()
			if err != nil {
				return err
			}
			st, err := m.Status()
			if err != nil {
				return runtimeErr(err, service.Hint(err))
			}
			w := a.Stdout
			if asJSON {
				return writeJSON(w, serviceJSON{
					Manager: m.Name(), Installed: st.Installed, Running: st.Running, Detail: st.Detail, Path: st.Path,
					Restarts: st.Restarts, Executable: st.Executable, Args: st.Args,
				})
			}
			fmt.Fprintf(w, "login service (%s): %s\n", m.Name(), st.Detail)
			if st.Path != "" {
				fmt.Fprintf(w, "  file: %s\n", st.Path)
			}
			if !st.Installed {
				fmt.Fprintln(w, `Install it with "keepalive service install".`)
			}
			ctx, cancel := context.WithTimeout(cmd.Context(), 5*time.Second)
			defer cancel()
			c, err := ipc.Dial(ctx)
			if err != nil {
				fmt.Fprintln(w, "\nno keepalive is running")
				return nil
			}
			ist, err := c.Status(ctx)
			if err != nil {
				return controlErr(err)
			}
			fmt.Fprintln(w)
			fmt.Fprint(w, output.StatusText(statusInfo(ist), a.Now()))
			return nil
		},
	}
	cmd.Flags().BoolVar(&asJSON, "json", false, "print the service's state as one JSON document")
	return cmd
}
