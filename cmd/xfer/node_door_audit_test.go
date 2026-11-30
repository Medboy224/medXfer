package main

import (
	"context"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/Medboy224/medXfer/pkg/discovery"
	"github.com/Medboy224/medXfer/pkg/identity"
	"github.com/Medboy224/medXfer/pkg/pairing"
	"github.com/Medboy224/medXfer/pkg/securechan"
	"github.com/Medboy224/medXfer/pkg/session"
)

// newDevice is a device with its key and trusted list, in a folder of its own.
func newDevice(t *testing.T, name string) pairing.Options {
	t.Helper()
	dir := t.TempDir()
	id, err := identity.LoadOrCreate(dir)
	if err != nil {
		t.Fatal(err)
	}
	ts, err := identity.OpenTrustStore(filepath.Join(dir, identity.TrustFile))
	if err != nil {
		t.Fatal(err)
	}
	return pairing.Options{Identity: id, Trust: ts, DeviceName: name}
}

// testDoor is xfer node's door on a loopback port: what it accepts goes to paired.
type testDoor struct {
	*nodeDoor
	port   int
	paired chan incomingPairing
}

func startDoor(t *testing.T, node pairing.Options, busy bool) *testDoor {
	t.Helper()
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	d := &testDoor{port: ln.Addr().(*net.TCPAddr).Port, paired: make(chan incomingPairing, 4)}
	d.nodeDoor = &nodeDoor{id: node.Identity, trust: node.Trust, name: node.DeviceName,
		pin: &atomic.Pointer[pairing.PIN]{}, demand: pairing.NewPINOnDemand(pairing.PINConfig{}),
		demandFrom: &atomic.Value{}, invite: &nodeInvitation{}, offerTrust: &atomic.Bool{},
		busy:   func() bool { return busy },
		paired: func(p incomingPairing) { d.paired <- p },
		say:    func(string, ...any) {}}
	cfg := securechan.Config{Identity: node.Identity, Trust: node.Trust, AllowUnknown: true}
	go func() {
		for {
			raw, err := ln.Accept()
			if err != nil {
				return
			}
			go func() {
				conn, err := securechan.Server(context.Background(), raw, cfg)
				if err != nil {
					raw.Close()
					return
				}
				d.serve(conn)
			}()
		}
	}()
	return d
}

// qr shows a QR code on the door, as pair --show does.
func (d *testDoor) qr(t *testing.T) pairing.URI {
	t.Helper()
	u, err := d.invite.renew(d.id.Fingerprint, "127.0.0.1", d.port, false)
	if err != nil {
		t.Fatal(err)
	}
	return u
}

// ask sends msg to the door from the device from, as xfer node's own pair does, and returns the
// door's answer.
func (d *testDoor) ask(t *testing.T, from pairing.Options, msg session.Message) session.Message {
	t.Helper()
	raw, err := net.DialTimeout("tcp4", fmt.Sprintf("127.0.0.1:%d", d.port), 5*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	conn, err := securechan.Client(context.Background(), raw, securechan.Config{Identity: from.Identity, Expected: d.id.Fingerprint})
	if err != nil {
		t.Fatal(err)
	}
	ch := session.NewChannel(conn)
	t.Cleanup(func() { ch.Close() })
	if err := ch.Send(msg); err != nil {
		t.Fatal(err)
	}
	_ = conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	reply, err := ch.Read()
	if err != nil {
		t.Fatalf("no answer to %s: %v", msg.Type, err)
	}
	return reply
}

// M-7, #217: a device that proves the user's authorisation (here the QR code) takes the address
// a trusted device of another key had, as with the daemon. xfer node checked ID-05 first, and
// refused it as an interception. Without a proof, ID-05 still refuses.
func TestNodeTakesARecycledAddressOnProof(t *testing.T) {
	node, gone, newcomer := newDevice(t, "node"), newDevice(t, "old phone"), newDevice(t, "new phone")
	if err := node.Trust.Add(identity.Peer{Fingerprint: gone.Identity.Fingerprint, Alias: "old phone", LastAddress: "127.0.0.1"}); err != nil {
		t.Fatal(err)
	}
	d := startDoor(t, node, false)
	if r := d.ask(t, newcomer, session.Message{Type: "pair_request", DeviceName: "new phone"}); r.Type != pairing.TypeReject || r.FileName != "device key changed" {
		t.Fatalf("another key at a trusted device's address, without proof: %+v, want refused (ID-05)", r)
	}
	u := d.qr(t)
	if r := d.ask(t, newcomer, session.Message{Type: "pair_request", DeviceName: "new phone", Secret: pairing.EncodeSecret(u.Secret)}); r.Type != pairing.TypeAccept {
		t.Fatalf("the QR code's proof at a recycled address: %+v, want pair_accept", r)
	}
	select {
	case p := <-d.paired:
		if p.fp != newcomer.Identity.Fingerprint || p.name != "new phone" {
			t.Fatalf("paired with %+v", p)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("the node did not take the pairing")
	}
}

// M-7, PAIR-13: while a session is open, an unknown device gets the answer it would get without
// one (a PIN or a QR code is needed): it learns nothing of the session. xfer node told anyone
// "node already paired". A device that proves the user's authorisation is told it is busy.
func TestNodeTellsBusyOnlyToAProvenDevice(t *testing.T) {
	node, stranger := newDevice(t, "node"), newDevice(t, "stranger")
	idle, busy := startDoor(t, node, false), startDoor(t, node, true)
	hello := session.Message{Type: "pair_request", DeviceName: "stranger"}
	if a, b := idle.ask(t, stranger, hello), busy.ask(t, stranger, hello); a.Type != b.Type || a.Code != b.Code || a.FileName != b.FileName || b.Code != pairing.CodePINRequired {
		t.Fatalf("an unknown device: %+v without a session, %+v with one; want the same, a PIN needed", a, b)
	}
	// No PIN is drawn over the session: it would be refused once typed.
	if r := busy.ask(t, stranger, session.Message{Type: pairing.TypePINWanted}); r.Type != pairing.TypeReject || r.FileName != pairing.ErrRefused.Error() || busy.demand.Current() != nil {
		t.Fatalf("a PIN asked for during a session: %+v, PIN drawn: %v", r, busy.demand.Current() != nil)
	}
	u := busy.qr(t)
	if r := busy.ask(t, stranger, session.Message{Type: "pair_request", Secret: pairing.EncodeSecret(u.Secret)}); r.Type != pairing.TypeReject || r.Code != "busy" {
		t.Fatalf("a proven device during a session: %+v, want refused as busy", r)
	}
	select {
	case p := <-busy.paired:
		t.Fatalf("the node took %+v over its session", p)
	case <-time.After(200 * time.Millisecond):
	}
}

// M-7: pair --pin shows a new PIN in place of the last one, which is closed: it answered nothing
// more, but its timers lived on, and could show on screen a PIN the node no longer took.
func TestReplacedPINIsClosed(t *testing.T) {
	var slot atomic.Pointer[pairing.PIN]
	old, err := pairing.NewPIN(pairing.PINConfig{})
	if err != nil {
		t.Fatal(err)
	}
	replacePIN(&slot, old)
	p, err := pairing.NewPIN(pairing.PINConfig{})
	if err != nil {
		t.Fatal(err)
	}
	replacePIN(&slot, p)
	if old.Live() {
		t.Fatal("the PIN replaced is still live")
	}
	if slot.Load() != p || !p.Live() {
		t.Fatal("the new PIN is not the one shown")
	}
}

// #387: two medXfer may share an address (the app and xfer in Termux, on one phone). The scan of
// xfer node kept the first of them only, and the other could not be picked.
func TestScanListsDevicesThatShareAnAddress(t *testing.T) {
	peers := []discovery.Peer{
		{DeviceName: "medXfer-aaaa", HostIP: "192.0.2.7", Port: 18887},
		{DeviceName: "medXfer-bbbb", HostIP: "192.0.2.7", Port: 36437},
	}
	if got := othersOf(peers); len(got) != 2 {
		t.Fatalf("listed %+v, want both devices", got)
	}
}

// #387: the senders xfer recv lists, likewise.
func TestSenderListShowsSendersThatShareAnAddress(t *testing.T) {
	t.Setenv("MEDXFER_CONFIG_DIR", t.TempDir())
	closed := make(chan string)
	close(closed)
	oldStdin, oldDiscover := stdinLines, discoverPeers
	stdinLines = func() <-chan string { return closed }
	offer := &discovery.TransferOffer{FileName: discovery.PrivateTransfer}
	discoverPeers = func(time.Duration) ([]discovery.Peer, error) {
		return []discovery.Peer{
			{DeviceName: "medXfer-aaaa", HostIP: "192.0.2.7", Port: 18887, Role: "sender", Offer: offer},
			{DeviceName: "medXfer-bbbb", HostIP: "192.0.2.7", Port: 42095, Role: "sender", Offer: offer},
		}, nil
	}
	t.Cleanup(func() { stdinLines, discoverPeers = oldStdin, oldDiscover })
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	stdout := os.Stdout
	os.Stdout = w
	out := make(chan string, 1)
	go func() { b, _ := io.ReadAll(r); out <- string(b) }()
	selectOneShotSender()
	os.Stdout = stdout
	w.Close()
	got := <-out
	if !strings.Contains(got, "medXfer-aaaa") || !strings.Contains(got, "medXfer-bbbb") {
		t.Fatalf("the list shows one of the two senders:\n%s", got)
	}
}
