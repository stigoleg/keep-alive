package cli

import (
	"encoding/json"
	"os"
	"slices"
	"strings"
	"testing"

	"github.com/stigoleg/keep-alive/v2/internal/service"
)

func TestConfigSetAndUnset(t *testing.T) {
	ta := newTestApp(t)
	run := func(want int, args ...string) string {
		t.Helper()
		ta.stdout.Reset()
		ta.stderr.Reset()
		if code := ta.run(args...); code != want {
			t.Fatalf("%v: exit %d, want %d: %s", args, code, want, ta.stderr)
		}
		return ta.stdout.String() + ta.stderr.String()
	}
	run(ExitOK, "config", "set", "battery=20", "active-idle=90s")
	run(ExitOK, "config", "set", "--profile", "work", "schedule=Mon-Fri 08:00-16:00", "battery=0")
	run(ExitOK, "config", "set", "--profile", "empty")
	run(ExitOK, "config", "unset", "active_idle")
	if out := run(ExitOK, "config", "show", "--profile", "work"); !strings.Contains(out, "Profiles: empty, work") || !strings.Contains(out, "# battery is not set") {
		t.Fatalf("show:\n%s", out)
	}

	var c struct {
		Path, Profile string
		Found         bool
		Profiles      []string
		Settings      map[string]struct {
			Value  any
			Source string
		}
	}
	if err := json.Unmarshal([]byte(run(ExitOK, "config", "show", "--json", "--profile", "work")), &c); err != nil {
		t.Fatal(err)
	}
	if c.Path != ta.configPath || !c.Found || c.Profile != "work" || !slices.Equal(c.Profiles, []string{"empty", "work"}) {
		t.Errorf("%+v", c)
	}
	for k, want := range map[string][2]any{
		"battery": {nil, "profile"}, "schedule": {"Mon-Fri 08:00-16:00", "profile"}, "active_idle": {"3m0s", "default"},
		"keep_display": {true, "default"}, "duration": {nil, "default"}, "notify": {nil, "default"}, "log_file": {nil, "default"},
	} {
		if got := c.Settings[k]; got.Value != want[0] || got.Source != want[1] {
			t.Errorf("%s = %+v, want %v", k, got, want)
		}
	}

	run(ExitOK, "config", "remove-profile", "work")
	before, _ := os.ReadFile(ta.configPath)
	for args, want := range map[string]string{
		"config set battery":         "is not KEY=VALUE",
		"config set battery=500":     "between 1 and 100",
		"config set batery=5":        `unknown key "batery"`,
		"config set":                 "name at least one setting",
		"config unset":               "name at least one setting",
		"config unset batery":        `unknown key "batery"`,
		"config remove-profile work": `no profile "work"`,
	} {
		if out := run(ExitUsage, strings.Fields(args)...); !strings.Contains(out, want) {
			t.Errorf("%s: %s", args, out)
		}
	}
	if after, _ := os.ReadFile(ta.configPath); string(after) != string(before) {
		t.Errorf("a refused edit changed the file:\n%s", after)
	}
}

func TestServiceStatusJSON(t *testing.T) {
	ta, m := newServiceApp(t)
	m.state = service.State{Installed: true, Running: true, Detail: "running (pid 7)", Path: "/x.plist", Executable: "/k", Args: []string{"--active"}}
	if code := ta.run("service", "status", "--json"); code != ExitOK {
		t.Fatalf("exit %d: %s", code, ta.stderr)
	}
	var got serviceJSON
	if err := json.Unmarshal(ta.stdout.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	if !got.Installed || !got.Running || got.Manager != "launchd" || got.Executable != "/k" || !slices.Equal(got.Args, []string{"--active"}) {
		t.Fatalf("%+v", got)
	}
}
