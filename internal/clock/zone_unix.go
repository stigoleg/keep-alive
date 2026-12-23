//go:build unix

package clock

import (
	"os"
	"strings"
	"sync"
	"time"
)

// zoneFile is where the system keeps its time zone; a variable for tests.
var zoneFile = "/etc/localtime"

// LocalZone returns a function that tells the system's time zone. Go reads
// it only once, when a program starts, but keepalive runs for weeks: work
// hours have to follow a laptop that travels. $TZ, when set, wins and never
// changes.
func LocalZone() func() *time.Location {
	if _, set := os.LookupEnv("TZ"); set {
		return func() *time.Location { return time.Local }
	}
	var mu sync.Mutex
	loc, last := time.Local, zoneState()
	return func() *time.Location {
		mu.Lock()
		defer mu.Unlock()
		if now := zoneState(); now != last && now != "" {
			last = now
			if l, err := readZone(); err == nil {
				loc = l
			}
		}
		return loc
	}
}

// zoneState changes when the zone file does: it is a link into the zone
// database on most systems and a copy on others. "" means it is missing.
func zoneState() string {
	fi, err := os.Stat(zoneFile)
	if err != nil {
		return ""
	}
	target, _ := os.Readlink(zoneFile)
	return target + "\n" + fi.ModTime().String()
}

func readZone() (*time.Location, error) {
	data, err := os.ReadFile(zoneFile)
	if err != nil {
		return nil, err
	}
	name := "Local"
	if target, err := os.Readlink(zoneFile); err == nil {
		if _, zone, ok := strings.Cut(target, "zoneinfo/"); ok {
			name = zone
		}
	}
	return time.LoadLocationFromTZData(name, data)
}
