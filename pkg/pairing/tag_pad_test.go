package pairing

import (
	"bytes"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"github.com/Medboy224/medXfer/pkg/identity"
)

// #394, decision A4 (CR-14): the key of the completing tags comes from the device's local secret
// (ID-07), not from its signing key. The same identity key with another local secret gives other
// completing tags.
func TestPadTagsComeFromTheLocalSecret(t *testing.T) {
	dir := t.TempDir()
	id, err := identity.LoadOrCreate(dir)
	if err != nil {
		t.Fatal(err)
	}
	at := time.Date(2026, 12, 1, 9, 1, 0, 0, time.UTC)
	before := AnnounceTags(nil, id, at) // no trusted device: 16 completing tags
	if err := os.WriteFile(filepath.Join(dir, identity.SecretFile), bytes.Repeat([]byte{7}, 32), 0o600); err != nil {
		t.Fatal(err)
	}
	again, err := identity.LoadOrCreate(dir)
	if err != nil {
		t.Fatal(err)
	}
	if again.Fingerprint != id.Fingerprint {
		t.Fatal("the identity changed with its local secret")
	}
	if after := AnnounceTags(nil, again, at); slices.Equal(before, after) {
		t.Fatal("the completing tags do not depend on the local secret")
	}
}
