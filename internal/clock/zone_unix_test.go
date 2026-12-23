//go:build unix

package clock

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestLocalZoneFollowsTheSystem(t *testing.T) {
	db := "/usr/share/zoneinfo"
	if _, err := os.Stat(filepath.Join(db, "Asia/Tokyo")); err != nil {
		t.Skip("no time zone database")
	}
	if old, set := os.LookupEnv("TZ"); set {
		os.Unsetenv("TZ")
		defer os.Setenv("TZ", old)
	}
	defer func(old string) { zoneFile = old }(zoneFile)
	zoneFile = filepath.Join(t.TempDir(), "localtime")
	link := func(zone string) {
		t.Helper()
		os.Remove(zoneFile)
		if err := os.Symlink(filepath.Join(db, zone), zoneFile); err != nil {
			t.Fatal(err)
		}
	}
	hour := func(l *time.Location) int { return time.Date(2026, 1, 15, 12, 0, 0, 0, time.UTC).In(l).Hour() }

	link("Europe/Oslo")
	zone := LocalZone()
	if zone() != time.Local {
		t.Fatal("an unchanged zone is not time.Local")
	}
	link("Asia/Tokyo")
	if l := zone(); hour(l) != 21 || l.String() != "Asia/Tokyo" {
		t.Fatalf("after moving to Tokyo: %v, %d:00", l, hour(l))
	}
	os.Remove(zoneFile) // in the middle of a change
	if l := zone(); hour(l) != 21 {
		t.Fatalf("without the file: %v", l)
	}
	data, err := os.ReadFile(filepath.Join(db, "America/New_York"))
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(zoneFile, data, 0o644); err != nil { // a copy, not a link
		t.Fatal(err)
	}
	if l := zone(); hour(l) != 7 {
		t.Fatalf("after moving to New York: %v, %d:00", l, hour(l))
	}

	t.Setenv("TZ", "UTC")
	if LocalZone()() != time.Local {
		t.Fatal("$TZ does not win")
	}
}
