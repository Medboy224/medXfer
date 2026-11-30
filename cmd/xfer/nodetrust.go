package main

// Trust on the command line (bible chapter 6, lot « Modèle de confiance »): a device seen for
// the first time pairs by a PIN or a QR code, never on fingerprints compared by eye (PAIR-12);
// a session writes nothing (PAIR-08); mutual trust is offered and accepted on both sides
// (PAIR-10). A trusted device's address that shows up with another key is refused and
// reported (ID-05).

import (
	"fmt"
	"sync"
	"time"

	"github.com/Medboy224/medXfer/pkg/discovery"
	"github.com/Medboy224/medXfer/pkg/identity"
	"github.com/Medboy224/medXfer/pkg/pairing"
	"github.com/Medboy224/medXfer/pkg/session"
)

// trustPromptTimeout bounds how long a question waits for the user.
var trustPromptTimeout = 60 * time.Second

// listedName is how a device of a discovery list is shown: under the name this device recorded
// when it is a device of mutual trust, recognized by its tags (DISC-11), never by its address;
// otherwise under its generic name. The name never goes out (DISC-06). It is a hint: the key and
// the mutual trust are still checked when connecting (ID-05, PAIR-09).
func listedName(ts *identity.TrustStore, p discovery.Peer) string {
	if known, ok := pairing.Recognize(ts, p.Tags, time.Now()); ok {
		name := known.Alias
		if name == "" {
			name = known.Fingerprint.Short()
		}
		return name + " (trusted)"
	}
	return p.DeviceName
}

// othersOf are the devices of a scan, this one left out. Two may share an address (the app and
// xfer in Termux, on one phone): discovery gives one entry per device, each listed (#387).
func othersOf(peers []discovery.Peer) []discovery.Peer {
	var out []discovery.Peer
	for _, p := range peers {
		if !isLocalIP(p.HostIP) {
			out = append(out, p)
		}
	}
	return out
}

// announceTagsOf gives the recognition tags a device announces, read at each announcement.
func announceTagsOf(ts *identity.TrustStore, self *identity.Identity) func() []string {
	return func() []string { return pairing.AnnounceTags(ts, self, time.Now()) }
}

// keyChanged implements ID-05: if ip is the last address of a trusted device and the key
// presented now is another one, it returns that device.
func keyChanged(ts *identity.TrustStore, ip string, fp identity.Fingerprint) (identity.Peer, bool) {
	if ts == nil {
		return identity.Peer{}, false
	}
	return ts.KeyChangedAt(ip, fp)
}

// keyChangedAlert is the message shown when keyChanged reports a device.
func keyChangedAlert(known identity.Peer, ip string, fp identity.Fingerprint) string {
	name := known.Alias
	if name == "" {
		name = "a trusted device"
	}
	return fmt.Sprintf("[!] REFUSED: %s is the address of '%s' (%s), but the device there presents\n"+
		"    another key (%s). This is what an interception looks like.\n"+
		"    If '%s' left the network, its address may now belong to another device:\n"+
		"    pair that device by PIN or QR code.\n"+
		"    If '%s' was really reinstalled, forget it first: xfer trust forget %s",
		ip, name, known.Fingerprint.Short(), fp.Short(), name, name, known.Fingerprint.Short())
}

// touchPeer records where a trusted device was seen, and its name. It never adds a device:
// only a trust negotiation both users accepted does (PAIR-08, PAIR-10).
func touchPeer(ts *identity.TrustStore, fp identity.Fingerprint, name, ip string) error {
	if ts == nil {
		return nil
	}
	_, err := ts.Update(fp, func(p *identity.Peer) bool {
		if p.LastAddress == ip && (name == "" || p.Alias == name || p.Renamed) {
			return false
		}
		p.LastAddress = ip
		if name != "" && !p.Renamed { // a name the user gave stays (xfer trust rename)
			p.Alias = name
		}
		return true
	})
	return err
}

// nodeInvitation is the QR code shown by `pair --show` in xfer node (WP-3.6b): its secret
// admits one device, for the session; with --trust, mutual trust is offered once paired.
type nodeInvitation struct {
	mu    sync.Mutex
	inv   *pairing.Invitation
	trust bool
}

// renew replaces the QR code with a new one, valid pairing.TTL.
func (n *nodeInvitation) renew(fp identity.Fingerprint, host string, port int, trust bool) (pairing.URI, error) {
	inv, err := pairing.NewInvitation(pairing.TTL)
	if err != nil {
		return pairing.URI{}, err
	}
	n.mu.Lock()
	n.inv, n.trust = inv, trust
	n.mu.Unlock()
	return inv.URI(fp, host, port), nil
}

// redeem checks a scanner's secret: single use, before expiry, in constant time. offer: the
// QR code was shown with --trust.
func (n *nodeInvitation) redeem(secret string) (offer, ok bool) {
	n.mu.Lock()
	inv, trust := n.inv, n.trust
	n.mu.Unlock()
	if inv == nil || inv.Redeem(pairing.DecodeSecret(secret), time.Now()) != nil {
		return false, false
	}
	return trust, true
}

// localID is this device's identity once a command has loaded it (node, send, recv).
var localID *identity.Identity

// sessionPeer is the verified key of the paired device, or the zero value (then refused).
func sessionPeer(s *session.Channel) identity.Fingerprint {
	if s == nil {
		return identity.Fingerprint{}
	}
	return s.PeerFingerprint()
}
