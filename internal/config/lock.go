package config

import (
	"errors"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"time"
)

// lockTimeout is how long an edit waits for the others; one takes
// milliseconds.
const lockTimeout = 5 * time.Second

var errLocked = errors.New("lock held by another process")

// locked runs edit while no other keepalive changes the config file at path:
// each reads the file, changes it and writes it back, so two at once would
// lose one of the changes. Without support for locks, as on some network
// drives, it only runs edit.
func locked(path string, edit func() error) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	for deadline := time.Now().Add(lockTimeout); ; time.Sleep(5 * time.Millisecond) {
		unlock, err := tryLock(path)
		switch {
		case err == nil:
			defer unlock()
			return edit()
		case !errors.Is(err, errLocked):
			slog.Debug("config: editing without a lock", "path", path, "err", err)
			return edit()
		case time.Now().After(deadline):
			return fmt.Errorf("another keepalive is changing %s; try again", path)
		}
	}
}

// realPath is the file that path leads to, so that an edit replaces the file
// and not a link to it.
func realPath(path string) string {
	if real, err := filepath.EvalSymlinks(path); err == nil {
		return real
	}
	return path
}
