//go:build windows

package activity

import (
	"context"
	"errors"
	"fmt"
	"runtime"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
	"unsafe"
)

// A 32-bit marker works with both INPUT layouts. Only our tagged events are
// ignored; remote-control and accessibility input still count as user input.
const inputMarker = 0x4b414c56

var (
	procSetWindowsHookEx    = user32.NewProc("SetWindowsHookExW")
	procUnhookWindowsHookEx = user32.NewProc("UnhookWindowsHookEx")
	procCallNextHookEx      = user32.NewProc("CallNextHookEx")
	procPeekMessage         = user32.NewProc("PeekMessageW")
	procGetMessage          = user32.NewProc("GetMessageW")
	procPostThreadMessage   = user32.NewProc("PostThreadMessageW")
	procTranslateMessage    = user32.NewProc("TranslateMessage")
	procDispatchMessage     = user32.NewProc("DispatchMessageW")
	procGetAsyncKeyState    = user32.NewProc("GetAsyncKeyState")
	procCurrentThreadID     = kernel32.NewProc("GetCurrentThreadId")
	inputHooks              = struct {
		sync.RWMutex
		threads map[uintptr]*windowsMonitor
	}{threads: make(map[uintptr]*windowsMonitor)}
	mouseCallback    = syscall.NewCallback(observeMouse)
	keyboardCallback = syscall.NewCallback(observeKeyboard)
)

const (
	wmQuit = 0x0012
	wmPing = 0x8000 + 1 // WM_APP + 1: answer Check
	// coverageSlack is how many milliseconds the time stamps of an event and
	// of the last input may be apart.
	coverageSlack = 100
	// coverageGrace is how long the hooks may lag behind the last input:
	// Windows updates it before it calls them.
	coverageGrace = 250 * time.Millisecond
)

type mouseHookEvent struct {
	point     point32
	mouseData uint32
	flags     uint32
	time      uint32
	extra     uintptr
}

type keyboardHookEvent struct {
	key, scan, flags, time uint32
	extra                  uintptr
}

type inputMessage struct {
	window  uintptr
	message uint32
	wParam  uintptr
	lParam  uintptr
	time    uint32
	point   point32
	private uint32
}

type windowsMonitor struct {
	*inputState
	cancel   context.CancelFunc
	done     chan struct{}
	pings    pinger
	observed atomic.Uint32
	behind   atomic.Int64 // when input the hooks have not seen was noticed

	threadMu sync.Mutex
	thread   uintptr // the observer's thread id; 0 once it has ended
}

func (*windowsMonitor) Name() string { return "Windows keyboard and mouse hooks" }

// covered reports whether the hooks have seen the latest input. Windows can
// silently remove a low-level hook after a timeout; then the time of the
// last input advances without them. Tagged synthetic events count as seen.
func (m *windowsMonitor) covered() (bool, error) {
	lii := lastInputInfo{cbSize: uint32(unsafe.Sizeof(lastInputInfo{}))}
	if r, _, _ := procGetLastInputInfo.Call(uintptr(unsafe.Pointer(&lii))); r == 0 {
		return false, &Unavailable{Reason: "cannot verify Windows input-monitor coverage"}
	}
	return int32(lii.dwTime-m.observed.Load()) <= coverageSlack, nil
}

var errInputUnseen = &Unavailable{Reason: "Windows input was not seen by the observer; monitoring must be refreshed"}

func (m *windowsMonitor) Snapshot() inputSnapshot {
	ok, err := m.covered()
	switch now, since := time.Now().UnixNano(), m.behind.Load(); {
	case err != nil:
		m.fail(err)
	case ok:
		m.behind.Store(0)
	case since == 0:
		m.behind.CompareAndSwap(0, now)
	case time.Duration(now-since) > coverageGrace:
		m.fail(errInputUnseen)
	}
	return m.inputState.Snapshot()
}

func (m *windowsMonitor) Check(ctx context.Context) error {
	if err := m.pings.ping(ctx, func() { m.post(wmPing) }, m.done); errors.Is(err, errNoAnswer) {
		m.fail(&Unavailable{Reason: "the Windows input observer stopped responding"})
	} else if err != nil {
		return err
	}
	for deadline := time.Now().Add(coverageGrace); ; time.Sleep(10 * time.Millisecond) {
		ok, err := m.covered()
		if err != nil {
			m.fail(err)
		} else if !ok && time.Now().After(deadline) {
			m.fail(errInputUnseen)
		}
		if err := m.inputState.Snapshot().Err; ok || err != nil {
			return err
		}
	}
}

// post sends a message to the observer's thread while it runs.
func (m *windowsMonitor) post(message uintptr) {
	m.threadMu.Lock()
	defer m.threadMu.Unlock()
	if m.thread != 0 {
		procPostThreadMessage.Call(m.thread, message, 0, 0)
	}
}

func (m *windowsMonitor) Close() error {
	m.cancel()
	for {
		m.post(wmQuit) // again if the queue was full
		select {
		case <-m.done:
			return nil
		case <-time.After(100 * time.Millisecond):
		}
	}
}

func hookMonitor() *windowsMonitor {
	id, _, _ := procCurrentThreadID.Call()
	inputHooks.RLock()
	m := inputHooks.threads[id]
	inputHooks.RUnlock()
	return m
}

func observeMouse(code, message uintptr, event *mouseHookEvent) uintptr {
	if int32(code) >= 0 {
		if m := hookMonitor(); m != nil {
			m.observed.Store(event.time)
			m.behind.Store(0)
			if event.extra != inputMarker {
				var button uint64
				down := false
				switch message {
				case 0x0201, 0x0202: // left down/up
					button, down = 1, message == 0x0201
				case 0x0204, 0x0205: // right down/up
					button, down = 2, message == 0x0204
				case 0x0207, 0x0208: // middle down/up
					button, down = 4, message == 0x0207
				case 0x020B, 0x020C: // X button down/up
					button, down = 4+uint64(event.mouseData>>16), message == 0x020B
				}
				m.input(button, down) // motion, horizontal and vertical wheel use 0
			}
		}
	}
	r, _, _ := procCallNextHookEx.Call(0, code, message, uintptr(unsafe.Pointer(event)))
	return r
}

func observeKeyboard(code, message uintptr, event *keyboardHookEvent) uintptr {
	if int32(code) >= 0 {
		if m := hookMonitor(); m != nil {
			m.observed.Store(event.time)
			m.behind.Store(0)
			if event.extra != inputMarker {
				m.input(0x100+uint64(event.key), event.flags&0x80 == 0)
			}
		}
	}
	r, _, _ := procCallNextHookEx.Call(0, code, message, uintptr(unsafe.Pointer(event)))
	return r
}

func openWindowsMonitor(parent context.Context) (inputMonitor, error) {
	ctx, cancel := context.WithCancel(parent)
	m := &windowsMonitor{inputState: newInputState(time.Now), cancel: cancel, done: make(chan struct{}), pings: newPinger()}
	ready := make(chan error, 1)
	go func() {
		runtime.LockOSThread()
		defer runtime.UnlockOSThread()
		defer close(m.done)
		var message inputMessage
		// Create this thread's queue before publishing its hook callbacks.
		procPeekMessage.Call(uintptr(unsafe.Pointer(&message)), 0, 0, 0, 0)
		id, _, _ := procCurrentThreadID.Call()
		inputHooks.Lock()
		inputHooks.threads[id] = m
		inputHooks.Unlock()
		m.threadMu.Lock()
		m.thread = id
		m.threadMu.Unlock()
		defer func() {
			m.threadMu.Lock()
			m.thread = 0 // Windows may give the id to another thread
			m.threadMu.Unlock()
			inputHooks.Lock()
			delete(inputHooks.threads, id)
			inputHooks.Unlock()
		}()
		defer context.AfterFunc(ctx, func() { m.post(wmQuit) })()
		mouse, _, err := procSetWindowsHookEx.Call(14, mouseCallback, 0, 0) // WH_MOUSE_LL
		if mouse == 0 {
			ready <- &Unavailable{Reason: fmt.Sprintf("cannot monitor mouse input: %v", err), Hint: "run keepalive in the signed-in user's interactive session"}
			return
		}
		defer procUnhookWindowsHookEx.Call(mouse)
		keyboard, _, err := procSetWindowsHookEx.Call(13, keyboardCallback, 0, 0) // WH_KEYBOARD_LL
		if keyboard == 0 {
			ready <- &Unavailable{Reason: fmt.Sprintf("cannot monitor keyboard input: %v", err)}
			return
		}
		defer procUnhookWindowsHookEx.Call(keyboard)
		for key := uintptr(1); key < 256; key++ {
			if key == 3 || key == 7 { // VK_CANCEL and an undefined mouse VK
				continue
			}
			if state, _, _ := procGetAsyncKeyState.Call(key); state&0x8000 != 0 {
				code := uint64(key)
				if key > 6 {
					// Generic modifier VKs duplicate their left/right versions.
					if key == 0x10 || key == 0x11 || key == 0x12 {
						continue
					}
					code += 0x100
				}
				m.input(code, true)
			}
		}
		lii := lastInputInfo{cbSize: uint32(unsafe.Sizeof(lastInputInfo{}))}
		if r, _, _ := procGetLastInputInfo.Call(uintptr(unsafe.Pointer(&lii))); r == 0 {
			ready <- &Unavailable{Reason: "cannot verify initial Windows input state"}
			return
		}
		m.observed.Store(lii.dwTime)
		ready <- nil
		// GetMessage sleeps until there is something to do and calls the
		// hooks from within, so input is never held up by this thread.
		for {
			r, _, _ := procGetMessage.Call(uintptr(unsafe.Pointer(&message)), 0, 0, 0)
			if int32(r) <= 0 { // WM_QUIT, or an error
				break
			}
			if message.window == 0 && message.message == wmPing {
				if ack := m.pings.pending(); ack != nil {
					close(ack)
				}
				continue
			}
			procTranslateMessage.Call(uintptr(unsafe.Pointer(&message)))
			procDispatchMessage.Call(uintptr(unsafe.Pointer(&message)))
		}
		if err := ctx.Err(); err != nil {
			m.fail(err)
			return
		}
		m.fail(&Unavailable{Reason: "the Windows input observer exited"})
	}()
	if err := <-ready; err != nil {
		cancel()
		<-m.done
		return nil, err
	}
	return m, nil
}
