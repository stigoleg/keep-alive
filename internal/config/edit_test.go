package config

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"testing"
)

func read(t *testing.T, path string) string {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func TestEdit(t *testing.T) {
	const file = `# mine
battery = 20 # stop early
active = true

# for the office
[profiles.work]
schedule = "Mon-Fri 08:00-16:00" # not "Sat" # really

# on the road
[profiles."long trip"]
battery = 0
`
	for _, tt := range []struct {
		name, profile, file, want string
		changes                   []Change
	}{
		{"replaces a value and keeps its comment", "", file,
			strings.Replace(file, "battery = 20 #", "battery = 35 #", 1), []Change{{Key: "battery", Value: " 35 "}}},
		{"adds a value above the first table's comment", "", file,
			strings.Replace(file, "active = true\n", "active = true\nlog = true\n", 1), []Change{{Key: "log", Value: "on"}}},
		{"comments a value out", "", file,
			strings.Replace(file, "active = true", "# active = true", 1), []Change{{Key: "active", Unset: true}}},
		{"unsetting nothing changes nothing", "", file, file, []Change{{Key: "log", Unset: true}, {Key: "notify", Unset: true}}},
		{"keeps the comment after a quoted value", "work", file,
			strings.Replace(file, `"Mon-Fri 08:00-16:00"`, `"daily 09:00-17:00"`, 1), []Change{{Key: "schedule", Value: "daily 09:00-17:00"}}},
		{"adds to a profile, above the next one's comment", "work", file,
			strings.Replace(file, "really\n", "really\nactive_idle = \"90s\"\n", 1), []Change{{Key: "active_idle", Value: "90s"}}},
		{"a quoted profile name", "long trip", file,
			strings.Replace(file, "battery = 0\n", "battery = 5\nduration = \"2h\"\n", 1), []Change{{Key: "battery", Value: "5"}, {Key: "duration", Value: "2h"}}},
		{"removes from a profile", "long trip", file,
			strings.Replace(file, "battery = 0\n", "", 1), []Change{{Key: "battery", Unset: true}}},
		{"turns a limit off in a profile", "work", file,
			strings.Replace(file, `"Mon-Fri 08:00-16:00"`, `""`, 1), []Change{{Key: "schedule", Value: ""}}},
		{"adds a profile", "my home", "battery = 20",
			"battery = 20\n\n[profiles.\"my home\"]\nactive = true\n", []Change{{Key: "active", Value: "true"}}},
		{"adds an empty profile", "home", "battery = 20\n\n\n", "battery = 20\n\n[profiles.home]\n", nil},
		{"below a file of comments", "", "# nothing yet\n\n", "# nothing yet\nlog = true\n\n", []Change{{Key: "log", Value: "true"}}},
		{"an example in a comment becomes the value", "", "# battery = 20 is too low\n# battery = 20\n", "# battery = 20 is too low\nbattery = 30\n",
			[]Change{{Key: "battery", Value: "30"}}},
		{"an empty file", "", "", "log = true\n", []Change{{Key: "log", Value: "true"}}},
		{"a string that needs escapes", "", "", "log_file = 'C:\\logs\\k.log'\n", []Change{{Key: "log_file", Value: `C:\logs\k.log`}}},
		{"repairs a bad value", "", "battery = 500\n", "battery = 50\n", []Change{{Key: "battery", Value: "50"}}},
		{"keeps Windows line endings", "", "battery = 5\r\nlog = true\r\n", "battery = 6\r\nlog = true\r\n", []Change{{Key: "battery", Value: "6"}}},
	} {
		t.Run(tt.name, func(t *testing.T) {
			path := writeFile(t, tt.file)
			if err := Edit(path, tt.profile, tt.changes); err != nil {
				t.Fatal(err)
			}
			if got := read(t, path); got != tt.want {
				t.Errorf("got:\n%s\nwant:\n%s", got, tt.want)
			}
		})
	}
}

func TestEditRefuses(t *testing.T) {
	for _, tt := range []struct {
		name, profile, file, want string
		change                    Change
	}{
		{"an unknown key", "", "", `unknown key "batery"`, Change{Key: "batery", Value: "1"}},
		{"a bad value", "", "", "battery: battery threshold must be between 1 and 100", Change{Key: "battery", Value: "0"}},
		{"a file that is not TOML", "", "battery = = 3\n", "config file ", Change{Key: "battery", Value: "5"}},
		{"another bad value in the file", "", "battery = 500\n", "battery: ", Change{Key: "log", Value: "true"}},
		{"a value over several lines", "", "schedule = \"\"\"\nMon 08:00-16:00\"\"\"\n", errByHand.Error(), Change{Key: "schedule", Value: "Tue 08:00-16:00"}},
		{"an inline profile", "work", "[profiles]\nwork = { battery = 5 }\n", errByHand.Error(), Change{Key: "battery", Value: "6"}},
	} {
		t.Run(tt.name, func(t *testing.T) {
			path := writeFile(t, tt.file)
			err := Edit(path, tt.profile, []Change{tt.change})
			if err == nil || !strings.Contains(err.Error(), tt.want) {
				t.Fatalf("error %v, want %q", err, tt.want)
			}
			if got := read(t, path); got != tt.file {
				t.Errorf("the file changed:\n%s", got)
			}
		})
	}
}

// TestEditTemplate sets and unsets every key of a file that does not exist
// yet: it starts as the template and ends as it, but for the examples.
func TestEditTemplate(t *testing.T) {
	path := filepath.Join(t.TempDir(), "new", "config.toml")
	values := map[string]string{"duration": "2h", "battery": "15", "active": "true", "active_idle": "4m", "active_interval": "40s", "active_keys": "true",
		"schedule": "daily 08:00-16:00", "keep_display": "false", "notify": "false", "log": "true", "log_file": "~/k.log"}
	var set, unset []Change
	for _, k := range Keys {
		set, unset = append(set, Change{Key: k, Value: values[k]}), append(unset, Change{Key: k, Unset: true})
	}
	for _, profile := range []string{"", "work"} {
		if err := Edit(path, profile, set); err != nil {
			t.Fatal(err)
		}
	}
	text := read(t, path)
	if n := len(strings.Split(text, "\n")) - len(strings.Split(Template, "\n")); n != 2+len(Keys) {
		t.Errorf("%d more lines than the template:\n%s", n, text) // the profile alone
	}
	r, err := Resolve(Options{Path: path, Env: env(nil)})
	if err != nil {
		t.Fatal(err)
	}
	for _, k := range Keys {
		if r.Sources[k] != SourceFile {
			t.Errorf("%s comes from %s", k, r.Sources[k])
		}
	}
	if err := Edit(path, "", unset); err != nil {
		t.Fatal(err)
	}
	if err := RemoveProfile(path, "work"); err != nil {
		t.Fatal(err)
	}
	if r, err = Resolve(Options{Path: path, Env: env(nil)}); err != nil || r.Battery != 0 || len(r.Profiles) != 0 {
		t.Errorf("after unsetting: %+v, %v", r, err)
	}
	if runtime.GOOS != "windows" {
		if info, err := os.Stat(path); err != nil || info.Mode().Perm() != 0o600 {
			t.Errorf("mode %v, %v", info.Mode(), err)
		}
	}
}

func TestRemoveProfile(t *testing.T) {
	path := writeFile(t, "log = true\n\n# office\n[profiles.work]\nactive = true\n\n# trip\n[profiles.trip]\nbattery = 5\n")
	if err := RemoveProfile(path, "home"); err == nil || !strings.Contains(err.Error(), `no profile "home"`) {
		t.Fatalf("error %v", err)
	}
	if err := RemoveProfile(path, "work"); err != nil {
		t.Fatal(err)
	}
	if got, want := read(t, path), "log = true\n\n# office\n# trip\n[profiles.trip]\nbattery = 5\n"; got != want {
		t.Errorf("got:\n%s", got)
	}
	if err := RemoveProfile(path, "trip"); err != nil {
		t.Fatal(err)
	}
	if err := RemoveProfile(path, "trip"); err == nil {
		t.Error("removed twice")
	}
}

// Two edits at the same time, as from the app and a terminal, both count.
func TestEditsAtTheSameTime(t *testing.T) {
	path := filepath.Join(t.TempDir(), "new", "config.toml")
	const n = 30
	errs := make(chan error, n)
	for i := range n {
		go func() {
			errs <- Edit(path, fmt.Sprintf("p%d", i), []Change{{Key: "battery", Value: strconv.Itoa(i + 1)}})
		}()
	}
	for range n {
		if err := <-errs; err != nil {
			t.Error(err)
		}
	}
	if got := ProfileNames(path); len(got) != n {
		t.Errorf("%d of %d edits are in the file", len(got), n)
	}
}

func TestEditFollowsLinksAndKeepsTheMode(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("links and modes differ")
	}
	path := writeFile(t, "log = true\n")
	if err := os.Chmod(path, 0o640); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(t.TempDir(), "config.toml")
	if err := os.Symlink(path, link); err != nil {
		t.Fatal(err)
	}
	if err := Edit(link, "", []Change{{Key: "log", Value: "false"}}); err != nil {
		t.Fatal(err)
	}
	if info, err := os.Lstat(link); err != nil || info.Mode()&os.ModeSymlink == 0 {
		t.Errorf("the link is gone: %v, %v", info, err)
	}
	if info, _ := os.Stat(path); info.Mode().Perm() != 0o640 || read(t, path) != "log = false\n" {
		t.Errorf("mode %v, %q", info.Mode(), read(t, path))
	}
	var ce *Error
	if err := Edit(writeFile(t, "x"), "", nil); !errors.As(err, &ce) {
		t.Errorf("error %v", err)
	}
}
