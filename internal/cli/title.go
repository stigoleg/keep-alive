package cli

import (
	"runtime"
	"strings"
)

// showsTitle reports whether the UI may set the terminal's title: not on
// terminals that print the sequence instead.
func (a *App) showsTitle() bool {
	if !a.StdoutTTY {
		return false
	}
	if runtime.GOOS == "windows" {
		return true
	}
	term, _ := a.LookupEnv("TERM")
	return term != "" && term != "dumb" && !strings.HasPrefix(term, "linux")
}
