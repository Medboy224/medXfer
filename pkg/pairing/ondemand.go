package pairing

import (
	"context"
	"errors"
	"fmt"
	"sync"
	"time"

	"github.com/Medboy224/medXfer/pkg/identity"
	"github.com/Medboy224/medXfer/pkg/securechan"
	"github.com/Medboy224/medXfer/pkg/session"
)

// The PIN on demand (bible §6.2, PAIR-11; D2 of the trust plan): a device picked in a list
// shows a PIN when asked, and the one that picked it types it. A device seen for the first
// time is reached by a PIN or a QR code, never by comparing fingerprints by eye (PAIR-12).
const (
	TypePINWanted = "pair_pin_wanted" // initiator -> responder: show a PIN
	TypePINReady  = "pair_pin_ready"  // responder -> initiator: a PIN is on screen, type it
)

// ErrNoPINTyped: after pair_pin_ready, the initiator closed the connection without typing the
// PIN on it. It may type it on a new connection (pair_pin): not a failed attempt.
var ErrNoPINTyped = errors.New("pairing: the PIN was not typed on this connection")

// typingTime bounds how long a responder waits for the PIN typed after pair_pin_ready: no more
// than a PIN lives (PAIR-02).
const typingTime = TTL

// reusable tells what a PINOnDemand does with p: answer with it while it is valid or waiting
// out a delay (its attempts and delays then hold, PAIR-04), or draw another once it paired,
// expired or was closed. stopped: too many PINs were destroyed, no other may be drawn (#105).
func (p *PIN) reusable() (reuse, stopped bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	select {
	case <-p.stopped:
		return false, true
	default:
	}
	if p.closed || p.paired || !time.Now().Before(p.expires) {
		return false, false
	}
	return true, false
}

// Live reports whether p can still answer a demand: not paired, expired, closed or stopped.
func (p *PIN) Live() bool {
	reuse, _ := p.reusable()
	return reuse
}

// ErrPINRequestsPaused: the last demands of a PIN were left unanswered, refused or expired,
// and no PIN is drawn on demand until the user shows one (decision G3 of the G4 plan).
var ErrPINRequestsPaused = errors.New("pairing: PIN requests paused until a PIN is shown")

// PINOnDemand draws a PIN when a device asks for one, and keeps it while it is valid: every
// demand meanwhile gets the same PIN, so asking again gives a guesser no new attempts
// (PAIR-04). The attempts, their series and delays go on from one PIN to the next until a
// pairing or Reset: a wait admits MaxSeries × 3 × Attempts attempts, whatever expires (#283).
// Once they are over, it draws no more (#105); after MaxUnanswered demands left unanswered in
// a row, it draws none until Reset either (G3). The user starts over with Reset. It is safe for
// concurrent use.
type PINOnDemand struct {
	cfg PINConfig

	mu         sync.Mutex
	pin        *PIN
	stopped    bool
	carry      pinCarry // from the PINs before, since the last pairing or Reset
	unanswered int      // PINs drawn on demand in a row that nobody tried
	waiting    int      // connections waiting for the PIN to be typed (Await)
}

// NewPINOnDemand returns a source of PINs drawn with c; none is drawn yet.
func NewPINOnDemand(c PINConfig) *PINOnDemand { return &PINOnDemand{cfg: c.withDefaults()} }

// Get returns the PIN to answer a demand with, drawing (and showing) one when none is valid.
func (d *PINOnDemand) Get() (*PIN, error) {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.stopped {
		return nil, ErrTooManyPINs
	}
	if d.pin != nil {
		reuse, stopped := d.pin.reusable()
		if stopped {
			d.stopped = true
			return nil, ErrTooManyPINs
		}
		if reuse {
			return d.pin, nil
		}
		d.retireLocked()
	}
	if d.unanswered >= d.cfg.MaxUnanswered {
		return nil, ErrPINRequestsPaused
	}
	p, err := startPIN(d.cfg, d.carry)
	if err != nil {
		return nil, err
	}
	d.pin = p
	return p, nil
}

// retireLocked closes the current PIN, and keeps what the next one takes from it: nothing
// after a pairing; a demand unanswered when nobody tried it; a stop, until Reset.
func (d *PINOnDemand) retireLocked() {
	carry, paired, tried, stopped := d.pin.handOver()
	d.pin, d.carry = nil, carry
	if stopped && !paired {
		d.stopped = true
	}
	if paired || tried {
		d.unanswered = 0
	} else {
		d.unanswered++
	}
}

// Await reserves one of the MaxWaiting places of a connection that waits for the PIN to be
// typed, and returns its release, to call once, when the wait ends. Each waiting connection
// holds a place of the admission gate (LIM-01) for up to a PIN's life: uncapped, 16 of them
// shut every pairing out (CR-12). ok is false when all places are taken.
func (d *PINOnDemand) Await() (release func(), ok bool) {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.waiting >= d.cfg.MaxWaiting {
		return nil, false
	}
	d.waiting++
	var once sync.Once
	return func() {
		once.Do(func() {
			d.mu.Lock()
			d.waiting--
			d.mu.Unlock()
		})
	}, true
}

// Current returns the PIN on screen without drawing one: nil when none is live. A device that
// asked for a PIN may type it on a new connection (pair_pin).
func (d *PINOnDemand) Current() *PIN {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.pin != nil && d.pin.Live() {
		return d.pin
	}
	return nil
}

// Reset forgets the current PIN, a stop, a pause and the attempts made: the user asked to pair
// again.
func (d *PINOnDemand) Reset() {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.pin != nil {
		d.pin.Close()
	}
	d.pin, d.stopped, d.carry, d.unanswered = nil, false, pinCarry{}, 0
}

// Close ends the current PIN: after a pairing (PAIR-02), or refused by the user. Its attempts
// go on to the next PIN; refused before anyone tried it, it is a demand unanswered.
func (d *PINOnDemand) Close() {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.pin != nil {
		d.retireLocked()
	}
}

// AnswerPINWanted is the responder's side of a PIN on demand, on a connection whose first
// message was pair_pin_wanted: it takes a PIN from get (and shows it), says so, then waits for
// the PIN typed and runs the PIN path (RespondPIN). It returns the initiator's name. Any error
// gets the caller's neutral pair_reject (PAIR-07); get failing (no PIN may be drawn) is
// ErrRefused.
func AnswerPINWanted(ch *session.Channel, conn *securechan.Conn, get func() (*PIN, error), self identity.Fingerprint) (string, error) {
	c, err := answerPINWanted(ch, conn, get, self)
	return c.DeviceName, err
}

// answerPINWanted is AnswerPINWanted returning the initiator's pair_pin_confirm.
func answerPINWanted(ch *session.Channel, conn *securechan.Conn, get func() (*PIN, error), self identity.Fingerprint) (session.Message, error) {
	p, err := get()
	if err != nil || p == nil || !p.Live() { // a used, expired or closed PIN is not announced
		return session.Message{}, ErrRefused
	}
	if err := ch.Send(session.Message{Type: TypePINReady}); err != nil {
		return session.Message{}, err
	}
	// The user reads the PIN on this screen and types it there: the Unauth deadline of the
	// handshake would cut the connection meanwhile.
	conn.AwaitPerson(typingTime)
	_ = conn.SetDeadline(time.Now().Add(typingTime))
	m, err := readPeer(ch)
	if err != nil {
		return session.Message{}, fmt.Errorf("%w: %v", ErrNoPINTyped, err)
	}
	if m.Type != TypePIN {
		return session.Message{}, ErrRefused
	}
	return respondPIN(ch, conn, m, p, self)
}

// RequestPIN is the initiator's side: it asks the responder to show a PIN and waits until it
// says one is on screen. A refusal is ErrRefused.
func RequestPIN(ch *session.Channel, conn *securechan.Conn) error {
	if err := ch.Send(session.Message{Type: TypePINWanted}); err != nil {
		return err
	}
	_ = conn.SetReadDeadline(time.Now().Add(replyTimeout))
	m, err := readPeer(ch)
	if err != nil {
		return err
	}
	if m.Type != TypePINReady {
		return ErrRefused
	}
	return nil
}

// JoinPINOnDemand pairs with the device at addr by a PIN it shows on demand: it asks for the
// PIN, gets the one the user typed from typed, and runs the PIN path, then waits for
// pair_accept. typed may take up to the PIN's life; its error ends the pairing.
func JoinPINOnDemand(ctx context.Context, addr string, typed func() (string, error), o Options) (Result, error) {
	conn, ch, host, err := dial(ctx, addr, securechan.Config{Identity: o.Identity, Trust: o.Trust, AllowUnknown: true})
	if err != nil {
		return Result{}, err
	}
	defer ch.Close()
	if err := RequestPIN(ch, conn); err != nil {
		return Result{}, err
	}
	conn.AwaitPerson(typingTime)
	_ = conn.SetDeadline(time.Now().Add(typingTime))
	pin, err := typed()
	if err != nil {
		return Result{}, err
	}
	if err := initiatePIN(ch, conn, pin, o.Identity.Fingerprint, o.DeviceName, o.OfferTrust); err != nil {
		return Result{}, err
	}
	return awaitAccept(ctx, ch, conn, conn.PeerFingerprint(), host, replyTimeout, o)
}
