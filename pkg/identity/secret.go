package identity

import (
	"crypto/hkdf"
	"crypto/rand"
	"crypto/sha256"
	"errors"
	"fmt"
	"os"
)

const secretSize = 32

// LocalKeySize is the size of a key LocalKey gives.
const LocalKeySize = 32

// LocalKey is a key for label drawn from this device's local secret by HKDF-SHA-256 (ID-07).
// The secret never leaves the device: a peer, which may know everything else, cannot compute
// what is keyed with it. Nil for an identity that LoadOrCreate did not make.
func (id *Identity) LocalKey(label string) []byte {
	if id == nil || len(id.secret) != secretSize {
		return nil
	}
	k, err := hkdf.Key(sha256.New, id.secret, nil, label, LocalKeySize)
	if err != nil {
		return nil
	}
	return k
}

// loadOrCreateSecret reads the local secret at path, or draws one (mode 0600). A file of
// another size is damaged and drawn again: what was keyed with it is lost, never trusted.
func loadOrCreateSecret(path string) ([]byte, error) {
	b, err := os.ReadFile(path)
	if err == nil && len(b) == secretSize {
		return b, nil
	}
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	b = make([]byte, secretSize)
	_, _ = rand.Read(b) // crypto/rand.Read does not return an error
	if err := writeFileAtomic(path, b, 0o600); err != nil {
		return nil, fmt.Errorf("saving the local secret: %w", err)
	}
	return b, nil
}
