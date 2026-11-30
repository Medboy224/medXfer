package api

import (
	"errors"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// M-15 (audit of 29 November), LIM-08: a transfer that begins while an offer is being built (a
// folder walked, seconds for a big one) stops that offer: one transfer at a time with a device.
// The offer went out, the busy state checked only before it was built.
func TestOfferBuiltDuringATransferIsNotMade(t *testing.T) {
	a, _, _, _ := trustedPair(t) // a has a session
	file := filepath.Join(t.TempDir(), "a.txt")
	if err := os.WriteFile(file, []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	built, release := make(chan struct{}), make(chan struct{})
	offerBuilt = func() { close(built); <-release }
	t.Cleanup(func() { offerBuilt = func() {} })
	done := make(chan error, 1)
	go func() { done <- a.sendOverSession(sendSource{paths: []string{file}}, "") }()
	select {
	case <-built:
	case <-time.After(10 * time.Second):
		t.Fatal("the offer was never built")
	}
	a.mu.Lock()
	a.transferCancel = func() {} // the peer's offer, accepted meanwhile: a transfer runs
	a.mu.Unlock()
	t.Cleanup(func() {
		a.mu.Lock()
		a.transferCancel = nil
		a.mu.Unlock()
	})
	close(release)
	if err := <-done; !errors.Is(err, errBusy) {
		t.Fatalf("sendOverSession = %v; want errBusy", err)
	}
	a.mu.RLock()
	offered := a.lastOffered
	a.mu.RUnlock()
	if offered != nil {
		t.Fatal("the offer was made while a transfer ran (LIM-08)")
	}
}
