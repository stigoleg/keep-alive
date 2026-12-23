//go:build darwin && cgo

package platform

import "testing"

// TestBatteryMatchesPmset compares the direct reading with pmset's.
func TestBatteryMatchesPmset(t *testing.T) {
	want, err := pmsetBatteryStatus()
	if err != nil {
		t.Skipf("no battery here: %v", err)
	}
	got, err := GetBatteryStatus()
	if err != nil {
		t.Fatal(err)
	}
	// The charge may change by a percent between the two.
	if d := got.Percentage - want.Percentage; d < -1 || d > 1 || got.Charging != want.Charging || !got.Available {
		t.Fatalf("GetBatteryStatus() = %+v, pmset says %+v", got, want)
	}
}

func BenchmarkBattery(b *testing.B) {
	b.Run("direct", func(b *testing.B) {
		for b.Loop() {
			_, _ = GetBatteryStatus()
		}
	})
	b.Run("pmset", func(b *testing.B) {
		for b.Loop() {
			_, _ = pmsetBatteryStatus()
		}
	})
}
