package identity

import (
	"bytes"
	"os"
	"path/filepath"
	"runtime"
	"testing"
)

func mustLoad(t *testing.T, dir string) *Identity {
	t.Helper()
	id, err := LoadOrCreate(dir)
	if err != nil {
		t.Fatal(err)
	}
	return id
}

// ID-07: the local secret is drawn once, kept in local.secret (0600), and gives a key per
// label, the same at every launch; another device has others.
func TestLocalKey(t *testing.T) {
	dir := t.TempDir()
	a, again, other := mustLoad(t, dir), mustLoad(t, dir), mustLoad(t, t.TempDir())
	k := a.LocalKey("x")
	if len(k) != DerivedKeySize {
		t.Fatalf("LocalKey gave %d bytes", len(k))
	}
	if !bytes.Equal(k, again.LocalKey("x")) {
		t.Fatal("the local key changed between two launches")
	}
	if bytes.Equal(k, a.LocalKey("y")) || bytes.Equal(k, other.LocalKey("x")) {
		t.Fatal("another label or another device gives the same local key")
	}
	if dk, _ := a.DerivedKey("x"); bytes.Equal(k, dk) {
		t.Fatal("the local key is the key drawn from the signing key")
	}
	fi, err := os.Stat(filepath.Join(dir, SecretFile))
	if err != nil || fi.Size() != secretSize {
		t.Fatalf("local.secret: %v, %v", fi, err)
	}
	if runtime.GOOS != "windows" && fi.Mode().Perm() != 0o600 {
		t.Fatalf("local.secret has mode %v, want 0600", fi.Mode().Perm())
	}
	if (&Identity{}).LocalKey("x") != nil || (*Identity)(nil).LocalKey("x") != nil {
		t.Fatal("an identity without a local secret gives a key")
	}
}

// ID-07: a new identity has a new local secret (ID-06); a damaged one is drawn again.
func TestLocalSecretIsRenewed(t *testing.T) {
	dir := t.TempDir()
	k := mustLoad(t, dir).LocalKey("x")
	if err := os.Remove(filepath.Join(dir, KeyFile)); err != nil {
		t.Fatal(err)
	}
	renewed := mustLoad(t, dir).LocalKey("x")
	if bytes.Equal(k, renewed) {
		t.Fatal("a new identity kept the local secret of the old one")
	}
	if err := os.WriteFile(filepath.Join(dir, SecretFile), []byte("short"), 0o600); err != nil {
		t.Fatal(err)
	}
	drawn := mustLoad(t, dir).LocalKey("x")
	if drawn == nil || bytes.Equal(drawn, renewed) {
		t.Fatal("a damaged local secret was not drawn again")
	}
	if !bytes.Equal(drawn, mustLoad(t, dir).LocalKey("x")) {
		t.Fatal("the secret drawn again was not kept")
	}
}
