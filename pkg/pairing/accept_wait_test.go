package pairing

import (
	"context"
	"errors"
	"testing"
	"time"
)

// xfer send -i asks its user before pair_accept: the scanner waits for that answer as for an
// answer to mutual trust, not the 10 s of a reply no user gives (#349).
func TestScannerWaitsForTheShowersUser(t *testing.T) {
	if testing.Short() {
		t.Skip("waits past replyTimeout")
	}
	shower, scanner := device(t, "pc"), device(t, "phone")
	shower.BeforeAccept = func(Result) error {
		time.Sleep(replyTimeout + time.Second) // the user reads the question, then answers
		return nil
	}
	ln, inv, u := listen(t, shower, TTL)
	done := serve(ln, inv, shower)
	if _, err := Join(context.Background(), u, scanner); err != nil {
		t.Fatalf("the scanner gave up while the shower's user answered: %v", err)
	}
	if s := <-done; s.err != nil {
		t.Fatal(s.err)
	}
}

// A shower that never answers is said to have not answered, not to have refused (#349).
func TestScannerTellsNoAnswerFromARefusal(t *testing.T) {
	old := acceptWait
	acceptWait = 200 * time.Millisecond
	t.Cleanup(func() { acceptWait = old })
	shower, scanner := device(t, "pc"), device(t, "phone")
	release := make(chan struct{})
	t.Cleanup(func() { close(release) })
	shower.BeforeAccept = func(Result) error {
		<-release // its user never answers
		return nil
	}
	ln, inv, u := listen(t, shower, TTL)
	serve(ln, inv, shower)
	if _, err := Join(context.Background(), u, scanner); !errors.Is(err, ErrNoAnswer) {
		t.Fatalf("Join = %v, want ErrNoAnswer", err)
	}
}
