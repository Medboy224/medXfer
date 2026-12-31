package api

import (
	"bytes"
	"crypto/tls"
	"encoding/json"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/Medboy224/medXfer/pkg/discovery"
	"github.com/Medboy224/medXfer/pkg/testkit"
)

// WP-W.4 of the J7 plan: the host's interface starts the guest session, sees the guest's
// upload, answers it, and stops the session; a second start replaces the first.
func TestWebShareActions(t *testing.T) {
	recv := t.TempDir()
	shared := filepath.Join(t.TempDir(), "offert.txt")
	if err := os.WriteFile(shared, []byte("bonjour"), 0o644); err != nil {
		t.Fatal(err)
	}
	s := NewDaemonServerAt(t.TempDir(), 0, recv, "Hôte")
	n := testkit.StartNode(t, s)

	start := func(replacing bool) (struct{ URL, Token, PIN, Fingerprint string }, testkit.Event) {
		t.Helper()
		id := n.Request("web_share_start", map[string]any{"paths": []string{shared}, "receive": true, "addr": "127.0.0.1", "port": -1})
		if replacing { // the session running ends first
			if closed := n.WaitEvent("web_share_closed", 0); !strings.Contains(string(closed.Data), `"stopped"`) {
				t.Fatalf("the first session: %s", closed.Data)
			}
		}
		e := n.WaitReply(id, 0)
		var got struct{ URL, Token, PIN, Fingerprint string }
		if e.Event != "web_share_started" || e.Decode(&got) != nil {
			t.Fatalf("web_share_start: %s %s", e.Event, e.Data)
		}
		return got, e
	}
	first, _ := start(false)
	second, e := start(true)
	if second.Token == first.Token || !strings.HasSuffix(second.URL, "#t="+second.Token) || len(second.PIN) != 6 || len(second.Fingerprint) != 95 {
		t.Fatalf("second session %s", e.Data)
	}

	// The guest: it trusts any certificate here; pkg/webshare tests the certificate itself.
	u, err := url.Parse(second.URL)
	if err != nil {
		t.Fatal(err)
	}
	client := &http.Client{Timeout: 5 * time.Second, Transport: &http.Transport{TLSClientConfig: &tls.Config{InsecureSkipVerify: true}}}
	do := func(method, path string, body []byte) *http.Response {
		t.Helper()
		req, _ := http.NewRequest(method, "https://"+u.Host+path, bytes.NewReader(body))
		req.Header.Set("Authorization", "Bearer "+second.Token)
		resp, err := client.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { resp.Body.Close() })
		return resp
	}
	if resp := do("GET", "/api/items", nil); resp.StatusCode != http.StatusOK {
		t.Fatalf("items: %d", resp.StatusCode)
	}
	resp := do("POST", "/api/uploads", []byte(`{"files":[{"name":"photo.jpg","size":5}]}`))
	var up struct{ Ticket string }
	_ = json.NewDecoder(resp.Body).Decode(&up)
	if resp.StatusCode != http.StatusCreated || up.Ticket == "" {
		t.Fatalf("upload: %d", resp.StatusCode)
	}
	if req := n.WaitEvent("web_share_upload_request", 0); !strings.Contains(string(req.Data), "photo.jpg") {
		t.Fatalf("the host's request: %s", req.Data)
	}
	n.Request("web_share_answer", map[string]any{"ticket": up.Ticket, "accept": true})
	n.WaitEvent("web_share_upload_accepted", 0)
	if resp := do("PUT", "/api/uploads/"+up.Ticket+"/0?offset=0", []byte("12345")); resp.StatusCode != http.StatusOK {
		t.Fatalf("chunk: %d", resp.StatusCode)
	}
	n.WaitEvent("web_share_upload_done", 0)
	if got, err := os.ReadFile(filepath.Join(recv, "Images", "photo.jpg")); err != nil || string(got) != "12345" {
		t.Fatalf("received %q %v", got, err)
	}

	// More offered, the session running.
	more := filepath.Join(t.TempDir(), "ajout.txt")
	_ = os.WriteFile(more, []byte("encore"), 0o644)
	if e := n.WaitReply(n.Request("web_share_add", map[string]any{"paths": []string{more}}), 0); e.Event != "web_share_added" || !strings.Contains(string(e.Data), `"count":2`) {
		t.Fatalf("web_share_add: %s %s", e.Event, e.Data)
	}
	if resp := do("GET", "/api/items/1", nil); resp.StatusCode != http.StatusOK {
		t.Fatalf("the file added: %d", resp.StatusCode)
	}
	// Withdrawn: gone from the guest's list.
	if e := n.WaitReply(n.Request("web_share_remove", map[string]any{"id": "1"}), 0); e.Event != "web_share_removed" {
		t.Fatalf("web_share_remove: %s %s", e.Event, e.Data)
	}
	if resp := do("GET", "/api/items/1", nil); resp.StatusCode != http.StatusNotFound {
		t.Fatalf("the file withdrawn: %d", resp.StatusCode)
	}

	n.Request("web_share_stop", nil)
	if closed := n.WaitEvent("web_share_closed", 0); !strings.Contains(string(closed.Data), `"stopped"`) {
		t.Fatalf("stopped: %s", closed.Data)
	}
	if e := n.WaitReply(n.Request("web_share_add", map[string]any{"paths": []string{more}}), 0); e.Event != "action_error" {
		t.Fatalf("an addition without a session: %s", e.Event)
	}
	if e := n.WaitReply(n.Request("web_share_answer", map[string]any{"ticket": up.Ticket, "accept": true}), 0); e.Event != "action_error" {
		t.Fatalf("an answer without a session: %s", e.Event)
	}
	if e := n.WaitReply(n.Request("web_share_start", map[string]any{"addr": "0.0.0.0"}), 0); e.Event != "action_error" {
		t.Fatalf("every interface at once: %s", e.Event)
	}
}

// Real tests of 10 November 2026 (WP-W.6): a session never serves on mobile data, and serves on
// the Wi-Fi first; the address asked is one of the guest's networks.
func TestWebShareNetworks(t *testing.T) {
	ranked := discovery.RankForGuest([]discovery.Path{
		{IP: "169.254.185.66", Kind: discovery.KindEthernet},
		{IP: "192.168.81.175", Kind: discovery.KindEthernet}, // another phone's cable
		{IP: "10.0.0.5", Kind: discovery.KindOther},
		{IP: "192.168.49.174", Kind: discovery.KindWiFi}, // the A57's network
	})
	var order []string
	for _, p := range ranked {
		order = append(order, p.IP)
	}
	if strings.Join(order, " ") != "192.168.49.174 192.168.81.175 10.0.0.5 169.254.185.66" {
		t.Fatalf("order: %v", order)
	}

	old := webShareNetworks
	t.Cleanup(func() { webShareNetworks = old })
	webShareNetworks = func() []discovery.Path {
		return []discovery.Path{{IP: "192.168.49.174", Kind: discovery.KindWiFi}, {IP: "192.168.81.175", Kind: discovery.KindEthernet}}
	}
	addr := ""
	if kind, err := guestNetwork(&addr); err != nil || addr != "192.168.49.174" || kind != discovery.KindWiFi {
		t.Fatalf("by default: %q %q %v", addr, kind, err)
	}
	addr = "192.168.81.175"
	if kind, err := guestNetwork(&addr); err != nil || kind != discovery.KindEthernet {
		t.Fatalf("the cable, chosen: %q %v", kind, err)
	}

	s := NewDaemonServerAt(t.TempDir(), 0, t.TempDir(), "Hôte")
	n := testkit.StartNode(t, s)
	e := n.WaitReply(n.Request("web_share_networks", nil), 0)
	var got struct{ Networks []discovery.Path }
	if e.Event != "web_share_networks" || e.Decode(&got) != nil || len(got.Networks) != 2 || got.Networks[0].IP != "192.168.49.174" {
		t.Fatalf("web_share_networks: %s %s", e.Event, e.Data)
	}
	// The A57's mobile data, asked for: refused.
	if e := n.WaitReply(n.Request("web_share_start", map[string]any{"addr": "10.31.5.248"}), 0); e.Event != "action_error" || !strings.Contains(string(e.Data), "address_not_local") {
		t.Fatalf("mobile data: %s %s", e.Event, e.Data)
	}
	// Only mobile data: no session, and the app offers to create a network.
	webShareNetworks = func() []discovery.Path { return nil }
	if e := n.WaitReply(n.Request("web_share_start", nil), 0); e.Event != "action_error" || !strings.Contains(string(e.Data), "no_local_network") {
		t.Fatalf("no local network: %s %s", e.Event, e.Data)
	}
	if e := n.WaitReply(n.Request("web_share_networks", nil), 0); !strings.Contains(string(e.Data), `"networks":[]`) {
		t.Fatalf("no network listed: %s", e.Data)
	}
}
