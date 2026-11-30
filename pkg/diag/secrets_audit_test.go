package diag

import (
	"encoding/json"
	"fmt"
	"strings"
	"testing"
)

// CR-13, M-6 (audit of 29 November): the secret of a QR code (s= of a medxfer:// URI) is
// masked wherever the URI appears, as is or escaped in JSON, even when nobody registered it:
// the application's log enters the bundle masked by the same rules.
func TestQRSecretIsMasked(t *testing.T) {
	secret := "q3Jm0Z_vKx8-LbT2aYwE5n" // 16 bytes in base64url, as pairing.EncodeSecret
	uri := "medxfer://v1/pair?fp=ABCDEFGH&a=192.0.2.7&p=18887&s=" + secret + "&exp=1700000000"
	escaped, _ := json.Marshal(map[string]string{"uri": uri}) // & is & there
	for _, text := range []string{"scanned " + uri, string(escaped)} {
		if got := NewRedactor().Redact(text); strings.Contains(got, secret) {
			t.Errorf("the QR secret shows in %q", got)
		}
	}
}

// CR-13, M-6: a network's passphrase is masked by its name, like a password, even when nobody
// registered it (a network the application created).
func TestPassphraseIsMasked(t *testing.T) {
	const pass = "Kx7pQ2mZ9wLa"
	for _, text := range []string{"joined with passphrase=" + pass, `{"ssid":"DIRECT-ab","passphrase":"` + pass + `"}`} {
		if got := NewRedactor().Redact(text); strings.Contains(got, pass) {
			t.Errorf("the passphrase shows in %q", got)
		}
	}
}

// CR-13, M-6: past 256 secrets, the oldest was dropped, even still in use: the PINs a long
// session draws pushed out the passphrase of the network still up. The secrets of one kind
// make room among themselves only.
func TestLiveSecretSurvivesRotatedPINs(t *testing.T) {
	r := NewRedactor()
	const pass = "correct-horse-battery"
	r.Add("network passphrase", pass)
	for i := range 300 {
		r.Add("PIN", fmt.Sprintf("%06d", 100000+i))
	}
	if got := r.Redact("network: " + pass); strings.Contains(got, pass) {
		t.Fatalf("the passphrase still in use shows: %q", got)
	}
	if got := r.Redact("PIN 100299"); strings.Contains(got, "100299") {
		t.Fatalf("the newest PIN shows: %q", got)
	}
	r.mu.RLock()
	n := len(r.secrets)
	r.mu.RUnlock()
	if n > 2*maxRedactorSecrets {
		t.Fatalf("%d secrets kept: the redactor is not bounded", n)
	}
}
