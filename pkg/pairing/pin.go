package pairing

import (
	"crypto/rand"
	"errors"
	"fmt"
	"io"
	"math/big"
	"strings"
	"sync"
	"time"
)

// Defaults of the PIN path (bible §6.2 and §6.4, decisions D4 and D5 of the J5 plan; all are
// parameters, rule R4).
const (
	PINDigits    = 6
	PINAttempts  = 3                // PAIR-04
	PINDelay     = 30 * time.Second // after PINAttempts PINs destroyed in a row (D5)
	PINMaxDelay  = 10 * time.Minute
	PINMaxSeries = 2 // series of PINs destroyed in a row before the wait stops (#105)
	// PINs on demand (PINOnDemand): the demands left unanswered in a row that pause the drawing
	// until the user shows a PIN (decision G3 of the G4 plan), and the connections that may wait
	// at once for a PIN to be typed, each holding a place of the admission gate (LIM-01).
	PINMaxUnanswered = 3
	PINMaxWaiting    = 2
	minPINDigits     = 6
	maxPINDigits     = 8
	pinDestroyedIn   = 3 // PINs destroyed in a row before a delay (PAIR-04)
)

// ErrBadPIN: the PIN typed is not 6 to 8 digits. It is a local error: nothing was sent.
var ErrBadPIN = errors.New("pairing: a PIN is 6 to 8 digits")

// ErrTooManyPINs: MaxSeries series of PINs were destroyed in a row. Past the typing mistakes
// a user makes, it is a guesser at work: the responder stops waiting (#105).
var ErrTooManyPINs = errors.New("pairing: too many wrong PINs, pairing stopped")

// PINConfig sets a PIN's parameters; zero values take the defaults.
type PINConfig struct {
	Digits   int           // PINDigits; 8 is the stronger option (D4)
	TTL      time.Duration // TTL, as a QR code (PAIR-02)
	Attempts int           // PINAttempts
	Delay    time.Duration // PINDelay, doubled at each new series, up to MaxDelay
	MaxDelay time.Duration // PINMaxDelay
	// MaxSeries is how many series of PINs destroyed in a row stop the wait: PINMaxSeries
	// by default, negative for no limit. It also bounds the attempts, MaxSeries × 3 ×
	// Attempts, carried from a PIN on demand to the next.
	MaxSeries int
	// MaxUnanswered and MaxWaiting bound the PINs on demand: PINMaxUnanswered and
	// PINMaxWaiting by default.
	MaxUnanswered int
	MaxWaiting    int
	// Show is called with each new PIN and when it expires; with "" when no PIN is valid,
	// expires then being when the next one appears, or zero once the PIN is stopped
	// (ErrTooManyPINs). Calls come one at a time, from any goroutine. The PIN is for the
	// local screen only: it is never logged (bible chapter 13).
	Show func(code string, expires time.Time)
	// Rand defaults to crypto/rand (PAIR-01).
	Rand io.Reader
}

// PIN is the responder's side of the PIN path (bible §6.2): the PIN on screen, the attempts
// made on it, and the next PIN when it is destroyed (PAIR-04). Each connection tests one PIN
// only: CPace leaves no offline attack (D3). It is safe for concurrent use.
type PIN struct {
	cfg    PINConfig
	showMu sync.Mutex
	shown  uint64 // number of the last change shown; guarded by showMu

	mu        sync.Mutex
	code      []byte    // ASCII digits; nil while none is valid
	expires   time.Time // of code, or of the next one while waiting
	reserved  int       // attempts begun on code
	failed    int       // attempts on code that did not pair
	destroyed int       // PINs destroyed in a row
	delay     time.Duration
	begun     int  // attempts begun since the last pairing, carried by PINOnDemand (PAIR-04)
	tried     bool // an attempt was begun on this PIN
	redraw    *time.Timer
	paired    bool
	closed    bool
	stopped   chan struct{} // closed when the attempts are over (ErrTooManyPINs)
	changes   uint64        // numbers the changes to show, in the order they happen
}

// pinCarry is what a PIN on demand hands the next one when it expires or is closed without a
// pairing (#283): its attempts, its series and its delay. Each PIN starting from zero gave a
// guesser 8 attempts every 2 minutes, without end.
type pinCarry struct {
	begun, destroyed int
	delay            time.Duration
}

// nextShowLocked numbers a change to show; p.mu is held, so the numbers follow the changes.
func (p *PIN) nextShowLocked() uint64 {
	p.changes++
	return p.changes
}

// NewPIN draws the first PIN and shows it.
func NewPIN(c PINConfig) (*PIN, error) { return startPIN(c, pinCarry{}) }

// withDefaults is c with its zero values replaced by the defaults.
func (c PINConfig) withDefaults() PINConfig {
	if c.Digits == 0 {
		c.Digits = PINDigits
	}
	if c.TTL <= 0 {
		c.TTL = TTL
	}
	if c.Attempts <= 0 {
		c.Attempts = PINAttempts
	}
	if c.Delay <= 0 {
		c.Delay = PINDelay
	}
	if c.MaxDelay <= 0 {
		c.MaxDelay = PINMaxDelay
	}
	if c.MaxSeries == 0 {
		c.MaxSeries = PINMaxSeries
	}
	if c.MaxUnanswered <= 0 {
		c.MaxUnanswered = PINMaxUnanswered
	}
	if c.MaxWaiting <= 0 {
		c.MaxWaiting = PINMaxWaiting
	}
	if c.Rand == nil {
		c.Rand = rand.Reader
	}
	return c
}

// maxAttempts is how many attempts a wait admits, PIN after PIN: MaxSeries series of 3 PINs of
// Attempts each (bible §6.4, 18 by default). 0: no bound.
func (c PINConfig) maxAttempts() int {
	if c.MaxSeries <= 0 {
		return 0
	}
	return c.MaxSeries * pinDestroyedIn * c.Attempts
}

// startPIN draws a PIN that goes on from carry, and shows it.
func startPIN(c PINConfig, carry pinCarry) (*PIN, error) {
	c = c.withDefaults()
	if c.Digits < minPINDigits || c.Digits > maxPINDigits {
		return nil, ErrBadPIN
	}
	p := &PIN{cfg: c, delay: c.Delay, stopped: make(chan struct{}), begun: carry.begun, destroyed: carry.destroyed}
	if carry.delay > 0 {
		p.delay = carry.delay
	}
	p.mu.Lock()
	err := p.drawLocked()
	code, exp, n := string(p.code), p.expires, p.nextShowLocked()
	p.mu.Unlock()
	if err != nil {
		return nil, err
	}
	p.show(n, code, exp)
	return p, nil
}

// drawPIN is a uniform PIN of n digits: crypto/rand.Int draws in [0, 10^n) without modulo
// bias (PAIR-01).
func drawPIN(r io.Reader, n int) ([]byte, error) {
	max := new(big.Int).Exp(big.NewInt(10), big.NewInt(int64(n)), nil)
	v, err := rand.Int(r, max)
	if err != nil {
		return nil, err
	}
	return []byte(fmt.Sprintf("%0*d", n, v.Int64())), nil
}

func (p *PIN) drawLocked() error {
	code, err := drawPIN(p.cfg.Rand, p.cfg.Digits)
	if err != nil {
		return err
	}
	p.code, p.expires, p.reserved, p.failed = code, time.Now().Add(p.cfg.TTL), 0, 0
	return nil
}

// show shows change n, unless a later one is already on screen: the changes are made under
// p.mu but shown after it, so two of them may cross on their way (audit 11, #156).
func (p *PIN) show(n uint64, code string, expires time.Time) {
	if p.cfg.Show == nil {
		return
	}
	p.showMu.Lock()
	defer p.showMu.Unlock()
	if n <= p.shown {
		return
	}
	p.shown = n
	p.cfg.Show(code, expires)
}

// deadline is when the responder stops waiting: the current PIN's expiry, or the next one's
// while a delay runs.
func (p *PIN) deadline() time.Time {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.expires
}

// begin reserves an attempt on the current PIN and returns it. The attempt counts from here:
// once the responder has answered, the peer has tested its guess, whether it confirms or not.
// ok is false when no attempt is left, no PIN is valid, or the PIN is used: the caller then
// runs the exchange on a decoy, so that the peer cannot tell (PAIR-07).
func (p *PIN) begin() (code []byte, ok bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed || p.paired || p.code == nil || !time.Now().Before(p.expires) || p.reserved >= p.cfg.Attempts {
		return nil, false
	}
	if most := p.cfg.maxAttempts(); most > 0 && p.begun >= most { // counted when begun: a bound no wait passes
		return nil, false
	}
	p.reserved++
	p.begun++
	p.tried = true
	return append([]byte(nil), p.code...), true
}

// end closes an attempt begun by begin. A success uses the PIN (PAIR-02) and resets the
// delay; the last failure destroys the PIN and draws another, after a delay once
// pinDestroyedIn PINs were destroyed in a row (PAIR-04, D5). After MaxSeries such series
// the PIN stops: no PIN any more, and Serve returns ErrTooManyPINs (#105).
func (p *PIN) end(paired bool) {
	p.mu.Lock()
	if paired {
		p.paired, p.code, p.destroyed, p.delay, p.begun = true, nil, 0, p.cfg.Delay, 0
		p.mu.Unlock()
		return
	}
	p.failed++
	if p.closed {
		p.mu.Unlock()
		return
	}
	if most := p.cfg.maxAttempts(); most > 0 && p.begun >= most {
		p.stopLocked() // the attempts of the wait are over, PIN after PIN (#283)
		return
	}
	if p.failed < p.cfg.Attempts {
		p.mu.Unlock()
		return
	}
	p.code = nil
	p.destroyed++
	if p.destroyed%pinDestroyedIn != 0 {
		err := p.drawLocked()
		code, exp, n := string(p.code), p.expires, p.nextShowLocked()
		p.mu.Unlock()
		if err == nil {
			p.show(n, code, exp)
		}
		return
	}
	if p.cfg.MaxSeries > 0 && p.destroyed/pinDestroyedIn >= p.cfg.MaxSeries {
		p.stopLocked()
		return
	}
	wait := p.delay
	p.delay = min(2*p.delay, p.cfg.MaxDelay)
	p.expires = time.Now().Add(wait + p.cfg.TTL)
	exp := time.Now().Add(wait)
	p.redraw = time.AfterFunc(wait, p.redrawAfterDelay)
	n := p.nextShowLocked()
	p.mu.Unlock()
	p.show(n, "", exp)
}

// stopLocked ends the wait (ErrTooManyPINs, #105): no PIN any more. It unlocks p.mu.
func (p *PIN) stopLocked() {
	p.closed, p.code = true, nil
	close(p.stopped)
	n := p.nextShowLocked()
	p.mu.Unlock()
	p.show(n, "", time.Time{})
}

// handOver closes p and says what the next PIN on demand takes from it: nothing after a
// pairing; whether anyone tried it; and whether its attempts were over (ErrTooManyPINs).
func (p *PIN) handOver() (carry pinCarry, paired, tried, stopped bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	select {
	case <-p.stopped:
		stopped = true
	default:
	}
	p.closed, p.code = true, nil
	if p.redraw != nil {
		p.redraw.Stop()
	}
	if p.paired {
		return pinCarry{}, true, true, stopped
	}
	return pinCarry{begun: p.begun, destroyed: p.destroyed, delay: p.delay}, false, p.tried, stopped
}

func (p *PIN) redrawAfterDelay() {
	p.mu.Lock()
	if p.closed || p.paired {
		p.mu.Unlock()
		return
	}
	err := p.drawLocked()
	code, exp, n := string(p.code), p.expires, p.nextShowLocked()
	p.mu.Unlock()
	if err == nil {
		p.show(n, code, exp)
	}
}

// Close ends the PIN: no attempt is accepted any more and no PIN is drawn. Serve closes the
// PIN it was given when it returns.
func (p *PIN) Close() {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.closed, p.code = true, nil
	if p.redraw != nil {
		p.redraw.Stop()
	}
}

// NormalizePIN returns the digits of a PIN typed with spaces or dashes ("123 456").
func NormalizePIN(s string) ([]byte, error) {
	var out []byte
	for _, r := range s {
		switch {
		case r >= '0' && r <= '9':
			out = append(out, byte(r))
		case r == ' ' || r == '-':
		default:
			return nil, ErrBadPIN
		}
	}
	if len(out) < minPINDigits || len(out) > maxPINDigits {
		return nil, ErrBadPIN
	}
	return out, nil
}

// FormatPIN groups a PIN for the screen: "123 456", "1234 5678".
func FormatPIN(code string) string {
	g := 3
	if len(code)%4 == 0 {
		g = 4
	}
	var sb strings.Builder
	for i := 0; i < len(code); i += g {
		if i > 0 {
			sb.WriteByte(' ')
		}
		sb.WriteString(code[i:min(i+g, len(code))])
	}
	return sb.String()
}
