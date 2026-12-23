package power

import (
	"context"
	"errors"
	"net"
	"path/filepath"
	"testing"
	"time"
)

// TestConnectToHungBus: a bus that accepts connections but never answers the
// handshake must not hold up the session.
func TestConnectToHungBus(t *testing.T) {
	defer func(d time.Duration) { dbusCallTimeout = d }(dbusCallTimeout)
	dbusCallTimeout = 50 * time.Millisecond
	sock := filepath.Join(t.TempDir(), "bus")
	l, err := net.Listen("unix", sock)
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	t.Setenv("DBUS_SESSION_BUS_ADDRESS", "unix:path="+sock)
	done := make(chan error, 1)
	go func() {
		_, err := connectSessionBus(context.Background())
		done <- err
	}()
	select {
	case err := <-done:
		if !errors.Is(err, errNoAnswer) {
			t.Fatalf("err = %v, want %v", err, errNoAnswer)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("still connecting after 5 s")
	}
}
