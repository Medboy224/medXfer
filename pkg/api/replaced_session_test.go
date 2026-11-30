package api

import (
	"sync"
	"testing"
	"time"

	"github.com/Medboy224/medXfer/pkg/session"
)

// H-7 / CR-06 (audit of 29 November): a message read from a session that another has since
// replaced acts on nothing. Here the old device's disconnect, read just as the user gave the
// session to a third device, closed the new session.
func TestMessageOfAReplacedSessionIsIgnored(t *testing.T) {
	a, na, _, nb := trustedPair(t) // b dialed a: a's session is b's
	a.mu.RLock()
	old := a.activeSession
	a.mu.RUnlock()
	held, release := make(chan struct{}), make(chan struct{})
	var once sync.Once
	sessionMessageRead = func(sess *session.Channel) {
		if sess == old {
			once.Do(func() { close(held); <-release })
		}
	}
	t.Cleanup(func() { sessionMessageRead = func(*session.Channel) {} })

	nb.Request("disconnect", nil) // read by a, and held before it is handled
	select {
	case <-held:
	case <-time.After(10 * time.Second):
		t.Fatal("b's disconnect never reached a")
	}
	c, nc := startOwnIdentity(t, "Tablet")
	pairByQR(t, na, nc, false) // the user shows a's QR code to c: c's session replaces b's
	a.mu.RLock()
	current, peer := a.activeSession, a.trustPeer
	a.mu.RUnlock()
	if current == nil || current == old || peer != c.identity.Fingerprint {
		close(release)
		t.Fatal("c's session did not replace b's")
	}
	close(release)
	for deadline := time.Now().Add(time.Second); time.Now().Before(deadline); time.Sleep(20 * time.Millisecond) {
		a.mu.RLock()
		now := a.activeSession
		a.mu.RUnlock()
		if now != current {
			t.Fatalf("b's disconnect, read before c's session, closed it (session now %v)", now)
		}
	}
}
