//go:build !windows

package cli

import (
	"fmt"
	"io"
)

// keepTitle remembers the terminal's title and returns a function that
// restores it. Terminals without a title stack ignore the first and last
// sequence; clearing the title gives them their default back.
func keepTitle(w io.Writer) func() {
	fmt.Fprint(w, "\x1b[22;0t")
	return func() { fmt.Fprint(w, "\x1b]2;\x07\x1b[23;0t") }
}
