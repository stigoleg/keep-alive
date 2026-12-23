//go:build !unix

package clock

import "time"

// LocalZone returns a function that tells the system's time zone, as Go read
// it when the program started.
func LocalZone() func() *time.Location {
	return func() *time.Location { return time.Local }
}
