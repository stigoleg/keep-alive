//go:build darwin

package platform

import (
	"context"
	"fmt"
	"os/exec"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// pmsetTimeout bounds the helper: a battery check that hangs would be the
// session's last one.
const pmsetTimeout = 10 * time.Second

var darwinBatteryPercent = regexp.MustCompile(`(\d+)%`)

func parseDarwinBatteryPercentage(output string) (int, error) {
	matches := darwinBatteryPercent.FindStringSubmatch(output)
	if len(matches) < 2 {
		return 0, fmt.Errorf("battery percentage not found")
	}

	percentage, err := strconv.Atoi(matches[1])
	if err != nil {
		return 0, fmt.Errorf("failed to parse battery percentage %q: %v", matches[1], err)
	}
	if percentage < 0 || percentage > 100 {
		return 0, fmt.Errorf("battery percentage out of range: %d", percentage)
	}
	return percentage, nil
}

// pmsetBatteryStatus reads the internal battery through pmset, for builds
// without cgo and when IOKit has no answer.
func pmsetBatteryStatus() (BatteryStatus, error) {
	ctx, cancel := context.WithTimeout(context.Background(), pmsetTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, "pmset", "-g", "batt")
	cmd.WaitDelay = time.Second
	out, err := cmd.CombinedOutput()
	if err != nil {
		return BatteryStatus{}, fmt.Errorf("failed to read battery status: %v", err)
	}

	percentage, err := parseDarwinBatteryPercentage(string(out))
	if err != nil {
		return BatteryStatus{}, err
	}

	return BatteryStatus{Percentage: percentage, Available: true, Charging: darwinOnExternalPower(string(out))}, nil
}

// darwinOnExternalPower reads pmset's "Now drawing from 'AC Power'".
func darwinOnExternalPower(output string) bool {
	return strings.Contains(output, "drawing from 'AC Power'")
}
