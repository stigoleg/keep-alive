//go:build darwin && cgo

package platform

/*
#cgo LDFLAGS: -framework IOKit -framework CoreFoundation
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/ps/IOPSKeys.h>
#include <IOKit/ps/IOPowerSources.h>
#include <IOKit/pwr_mgt/IOPM.h>

static int ka_ps_int(CFDictionaryRef d, CFStringRef key) {
	int n = -1;
	CFTypeRef v = CFDictionaryGetValue(d, key);
	if (v == NULL || CFGetTypeID(v) != CFNumberGetTypeID()) return -1;
	return CFNumberGetValue((CFNumberRef)v, kCFNumberIntType, &n) ? n : -1;
}

// ka_battery reads the charge in percent and whether the Mac runs on
// external power. A UPS counts when there is no internal battery. It returns
// 0 when no power source has a charge.
static int ka_battery(int *percent, int *external) {
	CFTypeRef info = IOPSCopyPowerSourcesInfo();
	if (info == NULL) return 0;
	CFArrayRef list = IOPSCopyPowerSourcesList(info);
	int found = 0;
	for (CFIndex i = 0; list != NULL && i < CFArrayGetCount(list); i++) {
		CFDictionaryRef d = IOPSGetPowerSourceDescription(info, CFArrayGetValueAtIndex(list, i));
		if (d == NULL) continue;
		CFTypeRef present = CFDictionaryGetValue(d, CFSTR(kIOPSIsPresentKey));
		if (present != NULL && CFEqual(present, kCFBooleanFalse)) continue;
		int current = ka_ps_int(d, CFSTR(kIOPSCurrentCapacityKey)), max = ka_ps_int(d, CFSTR(kIOPSMaxCapacityKey));
		if (current < 0 || max <= 0) continue;
		CFTypeRef type = CFDictionaryGetValue(d, CFSTR(kIOPSTypeKey));
		int internal = type != NULL && CFEqual(type, CFSTR(kIOPSInternalBatteryType));
		if (found && !internal) continue;
		*percent = (int)((100.0 * current) / max + 0.5);
		found = 1;
		if (internal) break;
	}
	if (found) {
		CFStringRef source = IOPSGetProvidingPowerSourceType(info);
		*external = source != NULL && CFEqual(source, CFSTR(kIOPMACPowerKey));
	}
	if (list != NULL) CFRelease(list);
	CFRelease(info);
	return found;
}
*/
import "C"

// GetBatteryStatus reads the internal battery from the system's power
// management, without starting a process.
func GetBatteryStatus() (BatteryStatus, error) {
	var percent, external C.int
	if C.ka_battery(&percent, &external) == 0 || percent > 100 {
		return pmsetBatteryStatus()
	}
	return BatteryStatus{Percentage: int(percent), Available: true, Charging: external != 0}, nil
}
