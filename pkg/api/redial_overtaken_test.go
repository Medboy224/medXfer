package api

import (
	"sync"
	"testing"
	"time"
)

// M-15 (audit of 29 November): a session dialed again (redial) comes back only while it is
// still wanted. Here the user disconnected while the peer answered the redial: the session came
// back all the same.
func TestRedialOvertakenByTheUserDoesNotComeBack(t *testing.T) {
	every := redialEvery.get()
	redialEvery.set(20 * time.Millisecond)
	t.Cleanup(func() { redialEvery.set(every) })
	_, _, b, nb := trustedPair(t) // b dialed a: b dials again
	asked, release := make(chan struct{}), make(chan struct{})
	var once sync.Once
	redialAsked = func() { once.Do(func() { close(asked); <-release }) }
	t.Cleanup(func() { redialAsked = func() {} })

	cutSession(t, b) // the network gone: b dials a again
	select {
	case <-asked:
	case <-time.After(10 * time.Second):
		t.Fatal("b never dialed again")
	}
	nb.Request("disconnect", nil) // the user ends it, the peer answering meanwhile
	nb.WaitEvent("disconnected", 0)
	close(release)
	for deadline := time.Now().Add(time.Second); time.Now().Before(deadline); time.Sleep(20 * time.Millisecond) {
		b.mu.RLock()
		back := b.activeSession != nil
		b.mu.RUnlock()
		if back {
			t.Fatal("the session the user ended came back with the redial under way")
		}
	}
}
