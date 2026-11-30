package main

import (
	"errors"
	"net"
	"sync/atomic"
	"time"

	"github.com/Medboy224/medXfer/pkg/api"
	"github.com/Medboy224/medXfer/pkg/identity"
	"github.com/Medboy224/medXfer/pkg/pairing"
	"github.com/Medboy224/medXfer/pkg/securechan"
	"github.com/Medboy224/medXfer/pkg/session"
)

// acceptor is what acceptEach takes connections from: the hub's control listener.
type acceptor interface {
	Accept() (net.Conn, error)
}

// acceptEach serves each connection of control in a goroutine of its own, until control is
// closed: one that waits (a PIN on demand, typed up to 2 min later) holds no other (#305). The
// session's state stays the main loop's (incomingChan).
func acceptEach(control acceptor, serve func(net.Conn)) {
	for {
		c, err := control.Accept()
		if err != nil {
			return
		}
		go serve(c)
	}
}

// incomingPairing is a pairing the door accepted: the main loop makes it the active session.
type incomingPairing struct {
	ch            *session.Channel
	fp            identity.Fingerprint
	name, ip      string
	mutual, offer bool
}

// nodeDoor answers the devices that ask xfer node to pair (bible chapter 6), in the daemon's
// order (acceptPairing, admitIncoming, acceptPIN; M-7):
//   - a PIN or a QR code's secret proves the user's authorisation, and takes the address a
//     trusted device of another key had (ID-05, #217);
//   - without either, ID-05 refuses another key at a trusted device's address; then mutual
//     trust (P3); anything else is told to use a PIN or a QR code (PAIR-12);
//   - an open session is told (busy) only to a device so proven (PAIR-13): any other gets the
//     answer it would get without one (PAIR-07).
type nodeDoor struct {
	id         *identity.Identity
	trust      *identity.TrustStore
	name       string                       // this node's name, sent once paired (PAIR-07)
	pin        *atomic.Pointer[pairing.PIN] // shown by pair --pin
	demand     *pairing.PINOnDemand
	demandFrom *atomic.Value // the address that asked for a PIN on demand, for its screen
	invite     *nodeInvitation
	offerTrust *atomic.Bool // pair --pin --trust: offer mutual trust once paired
	busy       func() bool  // a session is open
	paired     func(incomingPairing)
	say        func(format string, a ...any) // a line for the user, then the prompt
}

// serve answers one connection, already secure: the hub ran the handshake.
func (d *nodeDoor) serve(c net.Conn) {
	conn := c.(*securechan.Conn)
	ch := session.NewChannel(conn)

	// Read incoming pairing authentication message (5s timeout)
	_ = conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	msg, err := readPeer(ch)
	_ = conn.SetReadDeadline(time.Time{})
	if err != nil {
		ch.Close()
		return
	}

	if msg.Type != "pair_request" && msg.Type != pairing.TypePIN && msg.Type != pairing.TypePINWanted {
		_ = ch.Send(session.Message{Type: "pair_reject", FileName: "pair_request expected"})
		ch.Close()
		return
	}

	// The pairing code, if any, is ignored (WP-3.6b).
	peerFP, peerIP := ch.PeerFingerprint(), ch.RemoteIP()
	offer, mutual := false, false
	switch {
	case msg.Type == pairing.TypePIN || msg.Type == pairing.TypePINWanted:
		name, trust, ok := d.provePIN(ch, conn, msg, peerIP)
		if !ok {
			return
		}
		msg.DeviceName, offer = name, trust
		d.addressTaken(peerIP, peerFP)
	case msg.Secret != "":
		var ok bool
		if offer, ok = d.invite.redeem(msg.Secret); !ok {
			_ = ch.Send(session.Message{Type: "pair_reject", FileName: pairing.ErrRefused.Error()}) // PAIR-07
			ch.Close()
			d.say("\n[-] Pairing attempt from %s refused: wrong or expired QR code.\n", peerIP)
			return
		}
		d.addressTaken(peerIP, peerFP)
	default:
		if known, changed := keyChanged(d.trust, peerIP, peerFP); changed { // ID-05
			_ = ch.Send(session.Message{Type: "pair_reject", FileName: "device key changed"})
			ch.Close()
			d.say("\n%s\n", keyChangedAlert(known, peerIP, peerFP))
			return
		}
		if pairing.Mutual(d.trust, peerFP, msg.TrustsYou) {
			mutual = true
			break
		}
		why := ""
		switch {
		case msg.TrustsYou:
			why = "\n[*] '" + msg.DeviceName + "' (" + peerIP + ") trusts this node, but this node no longer trusts it: it must pair by PIN.\n"
		case d.trust.Contains(peerFP):
			why = "\n[*] This node trusts '" + msg.DeviceName + "' (" + peerIP + "), but it no longer trusts this node: it must pair by PIN.\n"
		}
		_ = ch.Send(session.Message{Type: "pair_reject", FileName: pairing.ErrPINRequired.Error(), Code: pairing.CodePINRequired})
		ch.Close()
		d.say("%s", why)
		return
	}
	if d.busy() { // a QR code or a PIN so refused is used up (PAIR-13)
		_ = ch.Send(session.Message{Type: "pair_reject", FileName: "node already paired with another device", Code: codeBusy})
		ch.Close()
		return
	}
	_ = ch.Send(session.Message{
		Type:       "pair_accept",
		DeviceName: d.name,
		TrustsYou:  pairing.Declares(d.trust, peerFP),
	})
	devLabel := msg.DeviceName
	if devLabel == "" {
		devLabel = "Remote Node"
	}
	d.paired(incomingPairing{ch: ch, fp: peerFP, name: devLabel, ip: peerIP, mutual: mutual, offer: offer})
}

// provePIN runs the PIN exchange of msg, pair_pin or pair_pin_wanted (PAIR-11), with the PIN
// shown by pair --pin or one drawn on demand. It returns the other device's name, sent only
// after both confirmations (PAIR-07), and whether to offer mutual trust (pair --pin --trust);
// ok is false when the attempt ended, its connection closed.
func (d *nodeDoor) provePIN(ch *session.Channel, conn *securechan.Conn, msg session.Message, ip string) (name string, offer, ok bool) {
	shown := d.pin.Load()
	if shown != nil && !shown.Live() {
		shown = nil
	}
	var err error
	quiet := false
	if msg.Type == pairing.TypePINWanted {
		release, ok := d.demand.Await() // the waits for a typing are capped (CR-12)
		if !ok {
			_ = ch.Send(session.Message{Type: pairing.TypeReject, FileName: pairing.ErrRefused.Error()}) // PAIR-07
			ch.Close()
			return "", false, false
		}
		d.demandFrom.Store(ip)
		name, err = pairing.AnswerPINWanted(ch, conn, func() (*pairing.PIN, error) {
			if shown != nil {
				return shown, nil
			}
			if d.busy() { // none drawn: once typed, it would be refused (PAIR-13)
				quiet = true
				return nil, pairing.ErrRefused
			}
			return d.demand.Get()
		}, d.id.Fingerprint)
		release() // the typing is over: the session that may follow holds no place
	} else {
		pin := shown
		if pin == nil {
			pin = d.demand.Current() // asked for on another connection
		}
		name, err = pairing.RespondPIN(ch, conn, msg, pin, d.id.Fingerprint)
	}
	if errors.Is(err, pairing.ErrNoPINTyped) {
		ch.Close()
		return "", false, false
	}
	if err != nil {
		if !errors.Is(err, pairing.ErrRejected) { // else already sent, before the attempt ended
			_ = ch.Send(session.Message{Type: pairing.TypeReject, FileName: pairing.ErrRefused.Error()}) // PAIR-07
		}
		ch.Close()
		if !quiet {
			d.say("\n[-] PIN pairing attempt from %s refused.\n", ip)
		}
		return "", false, false
	}
	if shown == nil {
		d.demand.Close() // a PIN serves one pairing (PAIR-02)
	}
	_ = conn.SetDeadline(time.Time{})
	return api.CleanDeviceName(name), shown != nil && d.offerTrust.Load(), true
}

// codeBusy is the pair_reject code of a node whose session is open, as the daemon's (PAIR-13).
const codeBusy = "busy"

// addressTaken says that a device proving the user's authorisation (a QR code, a PIN) takes the
// address a trusted device of another key had: an address is no identity (ID-05, #217).
func (d *nodeDoor) addressTaken(ip string, fp identity.Fingerprint) {
	if known, changed := keyChanged(d.trust, ip, fp); changed {
		d.say("\n[*] %s was the address of '%s' (%s); %s, paired by your QR code or PIN, takes it.\n",
			ip, known.Alias, known.Fingerprint.Short(), fp.Short())
	}
}

// replacePIN shows p, the PIN of pair --pin, in place of the one before, which is closed: its
// timers would show on screen a PIN the node no longer takes.
func replacePIN(slot *atomic.Pointer[pairing.PIN], p *pairing.PIN) {
	if old := slot.Swap(p); old != nil {
		old.Close()
	}
}
