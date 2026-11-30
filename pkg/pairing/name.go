package pairing

import (
	"strings"
	"unicode"

	"github.com/Medboy224/medXfer/pkg/session"
)

// MaxDeviceNameLen bounds a device name, in characters.
const MaxDeviceNameLen = 64

// CleanDeviceName trims name and drops control and bidi formatting characters (which reverse
// what follows them on screen); "" if nothing is left, cut to MaxDeviceNameLen characters. It
// is applied to this device's name and to every name read from a peer (#309, M-5).
func CleanDeviceName(name string) string {
	name = strings.Map(func(r rune) rune {
		if unicode.IsControl(r) || unicode.Is(unicode.Bidi_Control, r) {
			return -1
		}
		return r
	}, name)
	name = strings.TrimSpace(name)
	if r := []rune(name); len(r) > MaxDeviceNameLen {
		name = strings.TrimSpace(string(r[:MaxDeviceNameLen]))
	}
	return name
}

// readPeer reads a message from the peer, its device name cleaned: the result shows it, xfer
// prints it, and the trust negotiation records it as the alias.
func readPeer(ch *session.Channel) (session.Message, error) {
	m, err := ch.Read()
	m.DeviceName = CleanDeviceName(m.DeviceName)
	return m, err
}
