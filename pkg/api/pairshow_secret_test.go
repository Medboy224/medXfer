package api

import (
	"strings"
	"testing"
	"time"

	"github.com/Medboy224/medXfer/pkg/diag"
	"github.com/Medboy224/medXfer/pkg/pairing"
)

// CR-13, M-6 (audit of 29 November): the secret of the QR code pair_show draws is registered
// with the redactor at once, as the PINs and tokens are: no journal line or bundle shows it,
// whatever text carries it.
func TestPairShowRegistersTheQRSecret(t *testing.T) {
	s, _ := startOwnIdentity(t, "Laptop")
	r := &replies{}
	s.handlePairShow(r, RequestMessage{ID: "show-1"})
	r.mu.Lock()
	got := append([]EventMessage(nil), r.got...)
	r.mu.Unlock()
	if len(got) != 1 || got[0].Event != "pair_show" {
		t.Fatalf("answered %+v", got)
	}
	uri, _ := got[0].Data.(map[string]any)["uri"].(string)
	u, err := pairing.Parse(uri, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	secret := pairing.EncodeSecret(u.Secret)
	if masked := diag.Secrets.Redact("seen " + secret); strings.Contains(masked, secret) {
		t.Fatalf("the QR secret is not registered: %q", masked)
	}
}
