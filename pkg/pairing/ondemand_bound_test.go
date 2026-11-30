package pairing

import (
	"errors"
	"testing"
	"time"
)

// PAIR-04, #283: the attempts on PINs on demand add up from one PIN to the next. 8 wrong
// attempts (3 + 3 + 2: never a third PIN destroyed in a row), the PIN left to expire, another
// demand, and so on: they stop at 18, MaxSeries × 3 × 3. Each new PIN started from zero, which
// gave a guesser about 240 attempts an hour.
func TestPINOnDemandAttemptsAddUp(t *testing.T) {
	d, _ := onDemand(t, PINConfig{TTL: 40 * time.Millisecond, Delay: time.Millisecond, MaxDelay: time.Millisecond})
	attempts := 0
	for round := 0; round < 10; round++ {
		p, err := d.Get()
		if errors.Is(err, ErrTooManyPINs) {
			break
		}
		if err != nil {
			t.Fatalf("round %d: %v", round+1, err)
		}
		for i := 0; i < 8; i++ {
			if _, ok := p.begin(); !ok {
				break
			}
			attempts++
			p.end(false)
		}
		time.Sleep(80 * time.Millisecond) // the PIN expires, and a delay is over
	}
	if attempts != PINMaxSeries*pinDestroyedIn*PINAttempts {
		t.Fatalf("%d attempts over PINs on demand, want %d", attempts, PINMaxSeries*pinDestroyedIn*PINAttempts)
	}
	if _, err := d.Get(); !errors.Is(err, ErrTooManyPINs) {
		t.Fatalf("after the bound: %v, want ErrTooManyPINs", err)
	}
	d.Reset() // the user starts over
	if _, err := d.Get(); err != nil {
		t.Fatalf("after Reset: %v", err)
	}
}

// G3 (plan G4) and CR-12 (plan of the audit of 29 November): a PIN drawn on demand that ends
// without an attempt, refused by the user or left to expire, is a demand unanswered. After 3
// in a row, no PIN is drawn on demand, nothing is shown, until the user shows one (Reset).
// Anyone in radio range, or on the network, made a request appear at will.
func TestPINOnDemandPausesAfterThreeUnanswered(t *testing.T) {
	d, screen := onDemand(t, PINConfig{TTL: 30 * time.Millisecond})
	for i := 0; i < 3; i++ {
		if _, err := d.Get(); err != nil {
			t.Fatalf("demand %d: %v", i+1, err)
		}
		next(t, screen)
		if i == 0 {
			d.Close() // refused by the user (pin_refuse)
		} else {
			time.Sleep(50 * time.Millisecond) // left to expire
		}
	}
	if p, err := d.Get(); err == nil {
		t.Fatalf("a fourth demand drew a PIN (%v)", p != nil)
	}
	select {
	case s := <-screen:
		t.Fatalf("shown during the pause: %q", s.code)
	default:
	}
	d.Reset() // the user shows a PIN
	if _, err := d.Get(); err != nil {
		t.Fatalf("after Reset: %v", err)
	}
}

// A demand answered by an attempt, even a wrong one, is not unanswered: the count of the
// demands nobody answered starts over.
func TestPINOnDemandAnAttemptAnswers(t *testing.T) {
	d, _ := onDemand(t, PINConfig{})
	for i := 0; i < 5; i++ {
		p, err := d.Get()
		if err != nil {
			t.Fatalf("demand %d: %v", i+1, err)
		}
		if i%2 == 0 {
			p.begin()
			p.end(false)
		}
		d.Close()
	}
}

// A stop holds when the user refuses the PIN afterwards: Close retired the stopped PIN before
// Get saw it, and the next demand drew a PIN that no attempt could use.
func TestPINOnDemandStaysStoppedWhenRefused(t *testing.T) {
	d, _ := onDemand(t, PINConfig{Attempts: 1, MaxSeries: 1, Delay: time.Millisecond, MaxDelay: time.Millisecond})
	p, err := d.Get()
	if err != nil {
		t.Fatal(err)
	}
	for range pinDestroyedIn { // one series of PINs destroyed: the wait stops
		if _, ok := p.begin(); !ok {
			t.Fatal("no attempt left before the stop")
		}
		p.end(false)
	}
	d.Close() // the user refuses the request on screen
	if _, err := d.Get(); !errors.Is(err, ErrTooManyPINs) {
		t.Fatalf("after the stop and a refusal: %v, want ErrTooManyPINs", err)
	}
}

// A pairing ends the count: the next PIN starts from zero (PAIR-04, D5).
func TestPINOnDemandPairingResetsTheCount(t *testing.T) {
	d, _ := onDemand(t, PINConfig{})
	p, _ := d.Get()
	for i := 0; i < 2; i++ {
		p.begin()
		p.end(false)
	}
	p.begin()
	p.end(true)
	d.Close() // a PIN serves one pairing (PAIR-02)
	p, err := d.Get()
	if err != nil {
		t.Fatal(err)
	}
	if p.begun != 0 {
		t.Fatalf("after a pairing the new PIN starts at %d attempts", p.begun)
	}
}

// CR-12 (plan of the audit of 29 November): the connections that wait for the PIN to be typed
// are capped. Each holds a place of the admission gate (LIM-01) for up to 2 minutes; 16 of
// them shut every pairing out.
func TestPINOnDemandCapsTheWaits(t *testing.T) {
	d, _ := onDemand(t, PINConfig{})
	var releases []func()
	for i := 0; i < PINMaxWaiting; i++ {
		release, ok := d.Await()
		if !ok {
			t.Fatalf("wait %d refused", i+1)
		}
		releases = append(releases, release)
	}
	if _, ok := d.Await(); ok {
		t.Fatalf("a wait past %d accepted", PINMaxWaiting)
	}
	releases[0]()
	releases[0]() // twice: it frees one place only
	if _, ok := d.Await(); !ok {
		t.Fatal("a wait refused after one ended")
	}
	if _, ok := d.Await(); ok {
		t.Fatal("a release given twice freed two places")
	}
}
