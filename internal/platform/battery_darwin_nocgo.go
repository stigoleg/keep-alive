//go:build darwin && !cgo

package platform

// GetBatteryStatus reads the internal battery.
func GetBatteryStatus() (BatteryStatus, error) { return pmsetBatteryStatus() }
