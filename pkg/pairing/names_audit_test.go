package pairing

import (
	"context"
	"testing"
	"unicode"
)

// unclean reports whether name holds a character a received name must not: a control
// character (the escape of a terminal sequence) or a bidi control, which reverses what follows.
func unclean(name string) bool {
	for _, r := range name {
		if unicode.IsControl(r) || unicode.Is(unicode.Bidi_Control, r) {
			return true
		}
	}
	return false
}

// M-5 (#309): every name read from a peer is cleaned in pkg/pairing itself, where it is read:
// the result shows it, xfer prints it, and the trust negotiation records it as the alias.
func TestReceivedNamesAreCleaned(t *testing.T) {
	t.Run("QR code and mutual trust", func(t *testing.T) {
		shower, scanner := device(t, "pc\x1b[2J\u202eevil"), device(t, "phone\x1b]0;x\x07\u2066")
		shower.OfferTrust, scanner.OfferTrust = true, true
		ln, inv, u := listen(t, shower, TTL)
		done := serve(ln, inv, shower)
		r, err := Join(context.Background(), u, scanner)
		if err != nil {
			t.Fatal(err)
		}
		s := <-done
		if s.err != nil || !r.Trusted || !s.r.Trusted {
			t.Fatalf("pairing: %+v, %+v, %v", r, s.r, s.err)
		}
		if unclean(r.Name) || unclean(s.r.Name) || r.Name == "" || s.r.Name == "" {
			t.Fatalf("names received: %q and %q", r.Name, s.r.Name)
		}
		a, _ := scanner.Trust.Get(shower.Identity.Fingerprint)
		b, _ := shower.Trust.Get(scanner.Identity.Fingerprint)
		if unclean(a.Alias) || unclean(b.Alias) {
			t.Fatalf("aliases recorded: %q and %q", a.Alias, b.Alias)
		}
	})
	t.Run("PIN", func(t *testing.T) {
		responder, initiator := device(t, "pc\x1b[31m"), device(t, "phone\u202e")
		addr, _, code, done := servePIN(t, responder, PINConfig{})
		r, err := JoinPIN(context.Background(), addr, FormatPIN(code), initiator)
		if err != nil {
			t.Fatal(err)
		}
		s := <-done
		if s.err != nil || unclean(r.Name) || unclean(s.r.Name) {
			t.Fatalf("names received: %q and %q (%v)", r.Name, s.r.Name, s.err)
		}
	})
}
