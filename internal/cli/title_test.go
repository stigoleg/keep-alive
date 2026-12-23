package cli

import (
	"io"
	"runtime"
	"testing"
)

func TestShowsTitle(t *testing.T) {
	keepTitle(io.Discard)() // must not fail without a console
	if runtime.GOOS == "windows" {
		t.Skip("TERM means nothing on Windows")
	}
	for term, want := range map[string]bool{"xterm-256color": true, "linux": false, "dumb": false, "": false} {
		ta := newTestApp(t)
		ta.StdoutTTY = true
		ta.env["TERM"] = term
		if got := ta.showsTitle(); got != want {
			t.Errorf("TERM=%q: %v", term, got)
		}
		ta.StdoutTTY = false
		if ta.showsTitle() {
			t.Errorf("TERM=%q: a title without a terminal", term)
		}
	}
}
