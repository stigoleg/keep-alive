package cli

import (
	"io"
	"unsafe"

	"golang.org/x/sys/windows"
)

var (
	kernel32         = windows.NewLazySystemDLL("kernel32.dll")
	getConsoleTitleW = kernel32.NewProc("GetConsoleTitleW")
	setConsoleTitleW = kernel32.NewProc("SetConsoleTitleW")
)

// keepTitle remembers the console's title and returns a function that
// restores it. The Windows console has no title stack.
func keepTitle(io.Writer) func() {
	buf := make([]uint16, 1024)
	n, _, _ := getConsoleTitleW.Call(uintptr(unsafe.Pointer(&buf[0])), uintptr(len(buf)))
	if n == 0 {
		return func() {}
	}
	buf[len(buf)-1] = 0
	return func() { setConsoleTitleW.Call(uintptr(unsafe.Pointer(&buf[0]))) }
}
