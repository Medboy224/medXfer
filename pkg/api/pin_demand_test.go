package api

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"path/filepath"
	"sync"
	"testing"
	"time"

	"github.com/Medboy224/medXfer/pkg/identity"
	"github.com/Medboy224/medXfer/pkg/pairing"
)

// stranger is a device this daemon has never seen.
func stranger(t *testing.T) pairing.Options {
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
	return pairing.Options{Identity: id, Trust: ts, DeviceName: "Phone"}
}

// G2 (plan G4): a PIN asked for while a transfer runs is refused, and none is shown. It would
// interrupt the screen for a pairing that PAIR-13 refuses anyway, once the PIN is typed. The
// refusal is the one of no PIN to draw: it says nothing of the transfer.
func TestPINDemandDuringATransferShowsNothing(t *testing.T) {
	s, n := startOwnIdentity(t, "Laptop")
	s.mu.Lock()
	s.activeTransferID, s.trustPeer = "t1", identity.Fingerprint{1}
	s.mu.Unlock()
	typed := func() (string, error) {
		t.Error("a PIN was put on screen during the transfer")
		return "", errors.New("not typed")
	}
	if _, err := pairing.JoinPINOnDemand(context.Background(), n.PeerAddr(), typed, stranger(t)); !errors.Is(err, pairing.ErrRefused) {
		t.Fatalf("a PIN asked for by the network during a transfer: %v, want ErrRefused", err)
	}
	if p, err := s.blePIN("4f2a"); err == nil {
		t.Fatalf("a PIN asked for by BLE during a transfer: %v", p != nil)
	}
	noEvent(t, n, "pin_requested")
}

// CR-12 (plan of the audit of 29 November): the connections that wait for a PIN to be typed are
// capped. Each holds a place of the admission gate (LIM-01) for up to 2 minutes.
func TestPINWaitsAreCapped(t *testing.T) {
	_, n := startOwnIdentity(t, "Laptop")
	const waits = pairing.PINMaxWaiting
	asked, release := make(chan struct{}, waits+1), make(chan struct{})
	defer close(release)
	for i := 0; i < waits; i++ {
		go func() {
			_, _ = pairing.JoinPINOnDemand(context.Background(), n.PeerAddr(), func() (string, error) {
				asked <- struct{}{}
				<-release
				return "", errors.New("not typed")
			}, stranger(t))
		}()
		select {
		case <-asked:
		case <-time.After(10 * time.Second):
			t.Fatalf("wait %d was not answered", i+1)
		}
	}
	typed := func() (string, error) {
		t.Errorf("a wait past %d was accepted", waits)
		return "", errors.New("not typed")
	}
	if _, err := pairing.JoinPINOnDemand(context.Background(), n.PeerAddr(), typed, stranger(t)); !errors.Is(err, pairing.ErrRefused) {
		t.Fatalf("a wait past %d: %v, want ErrRefused", waits, err)
	}
}

type replies struct {
	mu  sync.Mutex
	got []EventMessage
}

func (r *replies) Reply(e EventMessage) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.got = append(r.got, e)
}

func (r *replies) lastData(t *testing.T) []byte {
	t.Helper()
	r.mu.Lock()
	defer r.mu.Unlock()
	var out struct {
		Data string `json:"data"`
	}
	b, _ := json.Marshal(r.got[len(r.got)-1].Data)
	if err := json.Unmarshal(b, &out); err != nil || out.Data == "" {
		t.Fatalf("no data in %+v", r.got[len(r.got)-1])
	}
	data, err := base64.StdEncoding.DecodeString(out.Data)
	if err != nil {
		t.Fatal(err)
	}
	return data
}

func bleClientCall(s *DaemonServer, rs Responder, p map[string]any) {
	b, _ := json.Marshal(p)
	s.handleBLEClient(rs, RequestMessage{ID: "x", Action: "ble_client", Payload: b})
}

// CR-02 (plan of the audit of 29 November): the steps of one BLE connection run one at a time.
// pairing.BLEClient is not for concurrent use: two steps at once could seal two messages under
// one key and nonce. The race detector (go test -race, Linux in the CI) is the judge here.
func TestBLEClientStepsOneAtATime(t *testing.T) {
	s, _ := startOwnIdentity(t, "Laptop")
	rs := &replies{}
	bleClientCall(s, rs, map[string]any{"conn": "c1", "step": "hello"})
	other := stranger(t)
	r, err := pairing.NewBLEResponder(pairing.BLEResponderConfig{Self: other.Identity.Fingerprint, Suffix: "4f2a", Trust: other.Trust,
		Own: func() pairing.BLERequest { return pairing.BLERequest{} }})
	if err != nil {
		t.Fatal(err)
	}
	step, err := r.Conn().Receive(rs.lastData(t))
	if err != nil {
		t.Fatal(err)
	}
	reply := base64.StdEncoding.EncodeToString(step.Reply)
	var wg sync.WaitGroup
	for range 2 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			bleClientCall(s, rs, map[string]any{"conn": "c1", "step": "recognize", "data": reply})
		}()
	}
	wg.Wait()
}
