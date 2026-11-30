package api

import (
	"encoding/json"
	"testing"
	"time"

	"github.com/Medboy224/medXfer/pkg/discovery"
)

// #387: two medXfer may share an address (the app and xfer in Termux, on one phone). The list
// kept the first of them only, which changed from one scan to the next: the other could not be
// picked. Discovery already gives one entry per device.
func TestScanListsDevicesThatShareAnAddress(t *testing.T) {
	old := discoverPeers
	discoverPeers = func(time.Duration) ([]discovery.Peer, error) {
		return []discovery.Peer{
			{DeviceName: "medXfer-aaaa", HostIP: "192.0.2.7", Port: 18887, Role: "node"},
			{DeviceName: "medXfer-bbbb", HostIP: "192.0.2.7", Port: 36437, Role: "node"},
		}, nil
	}
	t.Cleanup(func() { discoverPeers = old })
	s := NewDaemonServer(0, t.TempDir(), "Laptop")
	r := &replies{}
	s.handleScan(r, RequestMessage{ID: "scan-1"})
	for end := time.Now().Add(5 * time.Second); ; time.Sleep(10 * time.Millisecond) {
		r.mu.Lock()
		got := append([]EventMessage(nil), r.got...)
		r.mu.Unlock()
		if len(got) > 0 {
			b, _ := json.Marshal(got[0].Data)
			var peers []map[string]any
			if got[0].Event != "peers_list" || json.Unmarshal(b, &peers) != nil {
				t.Fatalf("answered %+v", got[0])
			}
			if len(peers) != 2 {
				t.Fatalf("peers_list %s, want both devices", b)
			}
			return
		}
		if time.Now().After(end) {
			t.Fatal("no peers_list")
		}
	}
}
