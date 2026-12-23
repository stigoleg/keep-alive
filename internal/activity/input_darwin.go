//go:build darwin && cgo

package activity

/*
#cgo LDFLAGS: -framework CoreGraphics -framework CoreFoundation
#include <CoreGraphics/CoreGraphics.h>
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/hidsystem/IOLLEvent.h>
#include <stdlib.h>
#include <unistd.h>

#define KA_INPUT_MARKER 0x4b414c56

typedef struct {
	CFMachPortRef tap;
	CFRunLoopSourceRef source;
	CFRunLoopSourceRef waker; // ends ka_monitor_wait from another thread
	CFRunLoopRef loop;
	unsigned long long generation;
	unsigned int disabled; // how often macOS switched the tap off
	unsigned char keys[256];
	unsigned char buttons[32];
} ka_monitor;

static CGEventMask ka_monitor_mask(void) {
	return CGEventMaskBit(kCGEventKeyDown) | CGEventMaskBit(kCGEventKeyUp) |
		CGEventMaskBit(kCGEventFlagsChanged) | CGEventMaskBit(kCGEventMouseMoved) |
		CGEventMaskBit(kCGEventLeftMouseDown) | CGEventMaskBit(kCGEventLeftMouseUp) |
		CGEventMaskBit(kCGEventRightMouseDown) | CGEventMaskBit(kCGEventRightMouseUp) |
		CGEventMaskBit(kCGEventOtherMouseDown) | CGEventMaskBit(kCGEventOtherMouseUp) |
		CGEventMaskBit(kCGEventLeftMouseDragged) | CGEventMaskBit(kCGEventRightMouseDragged) |
		CGEventMaskBit(kCGEventOtherMouseDragged) | CGEventMaskBit(kCGEventScrollWheel);
}

// The event flags describe the new state at the tap. Querying global key
// state here can still return the state before this flags-changed event.
static CGEventFlags ka_modifier_mask(int key) {
	switch (key) {
		case 0x36: return NX_DEVICERCMDKEYMASK;
		case 0x37: return NX_DEVICELCMDKEYMASK;
		case 0x38: return NX_DEVICELSHIFTKEYMASK;
		case 0x3a: return NX_DEVICELALTKEYMASK;
		case 0x3b: return NX_DEVICELCTLKEYMASK;
		case 0x3c: return NX_DEVICERSHIFTKEYMASK;
		case 0x3d: return NX_DEVICERALTKEYMASK;
		case 0x3e: return NX_DEVICERCTLKEYMASK;
		case 0x3f: return kCGEventFlagMaskSecondaryFn;
		default: return 0;
	}
}

// ka_monitor_sync reads which keys and buttons are down. HIDSystemState can
// retain stale held-key bits after synthetic input; the combined desktop
// session reflects the current ones.
static void ka_monitor_sync(ka_monitor *m) {
	for (int i = 0; i < 256; i++) m->keys[i] = i != 0x39 && CGEventSourceKeyState(kCGEventSourceStateCombinedSessionState, i);
	for (int i = 0; i < 32; i++) m->buttons[i] = CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState, i);
}

static CGEventRef ka_observe(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *info) {
	ka_monitor *m = info;
	if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
		// Input may have gone unseen: count it as input, then go on.
		CGEventTapEnable(m->tap, true);
		ka_monitor_sync(m);
		m->disabled++;
		m->generation++;
		return event;
	}
	if (CGEventGetIntegerValueField(event, kCGEventSourceUserData) == KA_INPUT_MARKER &&
		CGEventGetIntegerValueField(event, kCGEventSourceUnixProcessID) == getpid()) {
		return event;
	}
	m->generation++;
	int key = (int)CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
	if (key >= 0 && key < 256) {
		if (type == kCGEventKeyDown) m->keys[key] = 1;
		if (type == kCGEventKeyUp) m->keys[key] = 0;
		if (type == kCGEventFlagsChanged && key != 0x39)
			m->keys[key] = (CGEventGetFlags(event) & ka_modifier_mask(key)) != 0;
	}
	int button = (int)CGEventGetIntegerValueField(event, kCGMouseEventButtonNumber);
	if (button >= 0 && button < 32) {
		if (type == kCGEventLeftMouseDown || type == kCGEventRightMouseDown || type == kCGEventOtherMouseDown)
			m->buttons[button] = 1;
		if (type == kCGEventLeftMouseUp || type == kCGEventRightMouseUp || type == kCGEventOtherMouseUp)
			m->buttons[button] = 0;
	}
	return event;
}

static void ka_woken(void *info) {}

static ka_monitor *ka_monitor_open(void) {
	if (!CGPreflightListenEventAccess()) return NULL;
	ka_monitor *m = calloc(1, sizeof(ka_monitor));
	if (m == NULL) return NULL;
	m->tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap,
		kCGEventTapOptionListenOnly, ka_monitor_mask(), ka_observe, m);
	if (m->tap == NULL) { free(m); return NULL; }
	// The OS may silently remove events from a requested mask. Verify that
	// keyboard and pointer coverage were both granted, without prompting.
	CGEventTapInformation taps[128];
	uint32_t count = 0;
	int complete = 0;
	if (CGGetEventTapList(128, taps, &count) == kCGErrorSuccess) {
		for (uint32_t i = 0; i < count; i++) {
			if (taps[i].tappingProcess == getpid() && taps[i].enabled &&
				(taps[i].eventsOfInterest & ka_monitor_mask()) == ka_monitor_mask()) complete = 1;
		}
	}
	m->source = CFMachPortCreateRunLoopSource(NULL, m->tap, 0);
	CFRunLoopSourceContext waker = { .perform = ka_woken };
	m->waker = CFRunLoopSourceCreate(NULL, 0, &waker);
	if (!complete || m->source == NULL || m->waker == NULL) {
		if (m->source) CFRelease(m->source);
		if (m->waker) CFRelease(m->waker);
		CFMachPortInvalidate(m->tap); CFRelease(m->tap); free(m); return NULL;
	}
	// From here the tap tracks real transitions and excludes our own tagged
	// events.
	ka_monitor_sync(m);
	m->loop = CFRunLoopGetCurrent();
	CFRunLoopAddSource(m->loop, m->source, kCFRunLoopDefaultMode);
	CFRunLoopAddSource(m->loop, m->waker, kCFRunLoopDefaultMode);
	return m;
}

static int ka_monitor_held(ka_monitor *m) {
	for (int i = 0; i < 256; i++) if (m->keys[i]) return 1;
	for (int i = 0; i < 32; i++) if (m->buttons[i]) return 1;
	return 0;
}

// ka_monitor_wait sleeps until there is input, ka_monitor_wake is called or
// the time is up; it returns 0 for the last.
static int ka_monitor_wait(double seconds) {
	return CFRunLoopRunInMode(kCFRunLoopDefaultMode, seconds, true) == kCFRunLoopRunHandledSource;
}

// ka_monitor_wake may be called from any thread while m is open.
static void ka_monitor_wake(ka_monitor *m) {
	CFRunLoopSourceSignal(m->waker);
	CFRunLoopWakeUp(m->loop);
}

// ka_monitor_refresh handles the input that is waiting and lets go of keys
// that are no longer down: macOS hides key events while a password field has
// the focus, so a key can go up unseen. It returns 0 when the tap is gone.
static int ka_monitor_refresh(ka_monitor *m) {
	for (int i = 0; i < 64 && ka_monitor_wait(0); i++) {}
	int changed = 0;
	for (int i = 0; i < 256; i++) {
		if (m->keys[i] && !CGEventSourceKeyState(kCGEventSourceStateCombinedSessionState, i)) { m->keys[i] = 0; changed = 1; }
	}
	for (int i = 0; i < 32; i++) {
		if (m->buttons[i] && !CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState, i)) { m->buttons[i] = 0; changed = 1; }
	}
	m->generation += changed;
	return CFMachPortIsValid(m->tap) && CGEventTapIsEnabled(m->tap);
}

static void ka_monitor_close(ka_monitor *m) {
	CFRunLoopRemoveSource(m->loop, m->source, kCFRunLoopDefaultMode);
	CFRunLoopRemoveSource(m->loop, m->waker, kCFRunLoopDefaultMode);
	CFMachPortInvalidate(m->tap);
	CFRelease(m->source);
	CFRelease(m->waker);
	CFRelease(m->tap);
	free(m);
}
*/
import "C"

import (
	"context"
	"errors"
	"fmt"
	"runtime"
	"sync"
	"time"
)

const (
	// The observer sleeps until there is input. Without any it wakes up this
	// often to see that the tap is still there, more often while a key is
	// down (see ka_monitor_refresh).
	cgIdleWait = 10 * time.Second
	cgHeldWait = time.Second
	// cgDisabledLimit is how often macOS may switch the tap off within a
	// minute before monitoring counts as failed.
	cgDisabledLimit = 5
)

type cgMonitor struct {
	*inputState
	cancel context.CancelFunc
	done   chan struct{}
	pings  pinger

	nativeMu sync.Mutex
	native   *C.ka_monitor // nil once the observer has ended
}

func (*cgMonitor) Name() string { return "CoreGraphics user input" }

func (m *cgMonitor) Check(ctx context.Context) error {
	if err := m.pings.ping(ctx, m.wake, m.done); errors.Is(err, errNoAnswer) {
		m.fail(&Unavailable{Reason: "the CoreGraphics input observer stopped responding"})
	} else if err != nil {
		return err
	}
	return m.Snapshot().Err
}

// wake ends the observer's wait.
func (m *cgMonitor) wake() {
	m.nativeMu.Lock()
	defer m.nativeMu.Unlock()
	if m.native != nil {
		C.ka_monitor_wake(m.native)
	}
}

func (m *cgMonitor) Close() error {
	m.cancel()
	<-m.done
	return nil
}

func openCGMonitor(parent context.Context) (inputMonitor, error) {
	ctx, cancel := context.WithCancel(parent)
	m := &cgMonitor{inputState: newInputState(time.Now), cancel: cancel, done: make(chan struct{}), pings: newPinger()}
	ready := make(chan error, 1)
	go func() {
		runtime.LockOSThread()
		defer runtime.UnlockOSThread()
		defer close(m.done)
		native := C.ka_monitor_open()
		if native == nil {
			ready <- &Unavailable{Reason: "macOS did not grant complete keyboard and mouse monitoring", Hint: fmt.Sprintf("enable Input Monitoring for %s in System Settings → Privacy & Security; activity stays paused until monitoring works", quotedApp(responsibleApp()))}
			return
		}
		m.nativeMu.Lock()
		m.native = native
		m.nativeMu.Unlock()
		defer func() {
			m.nativeMu.Lock()
			m.native = nil
			m.nativeMu.Unlock()
			C.ka_monitor_close(native)
		}()
		defer context.AfterFunc(ctx, m.wake)()
		if C.ka_monitor_held(native) != 0 {
			m.input(1, true)
		}
		ready <- nil
		m.observe(ctx, native)
	}()
	if err := <-ready; err != nil {
		cancel()
		<-m.done
		return nil, err
	}
	return m, nil
}

// observe runs until ctx ends or the tap is lost.
func (m *cgMonitor) observe(ctx context.Context, native *C.ka_monitor) {
	var generation C.ulonglong
	var disabled, disabledBefore C.uint
	disabledSince := time.Now()
	held := C.ka_monitor_held(native) != 0
	for ctx.Err() == nil {
		wait := cgIdleWait
		if held {
			wait = cgHeldWait
		}
		handled := C.ka_monitor_wait(C.double(wait.Seconds())) != 0
		ack := m.pings.pending()
		alive := true
		if ack != nil || !handled {
			alive = C.ka_monitor_refresh(native) != 0
		}
		if native.disabled != disabled {
			disabled = native.disabled
			if time.Since(disabledSince) > time.Minute {
				disabledSince, disabledBefore = time.Now(), disabled-1
			}
			alive = alive && disabled-disabledBefore < cgDisabledLimit
		}
		if !alive {
			m.fail(&Unavailable{Reason: "macOS disabled user input monitoring", Hint: "check the Input Monitoring permission; keepalive keeps trying"})
			return
		}
		if native.generation != generation {
			generation = native.generation
			held = C.ka_monitor_held(native) != 0
			m.input(1, held)
		}
		if ack != nil {
			close(ack)
		}
	}
	m.fail(ctx.Err())
}
