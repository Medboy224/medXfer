package webshare

// Lot W of the audit of 29 November: the Web Share keeps its guard on its links, its TLS and
// its bodies.

import (
	"crypto/tls"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// request sends one request straight to s's handler, from ip.
func request(s *Session, ip, method, path string, authed bool) *httptest.ResponseRecorder {
	r := httptest.NewRequest(method, path, nil)
	r.RemoteAddr = ip + ":50000"
	if authed {
		r.Header.Set("Authorization", "Bearer "+s.Token())
	}
	w := httptest.NewRecorder()
	s.handler().ServeHTTP(w, r)
	return w
}

// linkFor asks for a download link to the first item, from ip.
func linkFor(t *testing.T, s *Session, ip string) string {
	t.Helper()
	w := request(s, ip, "POST", "/api/items/"+s.Items()[0].ID+"/link", true)
	var m map[string]string
	if err := json.Unmarshal(w.Body.Bytes(), &m); err != nil || m["url"] == "" {
		t.Fatalf("link: %d %q", w.Code, w.Body.String())
	}
	return m["url"]
}

func offered(t *testing.T) string {
	t.Helper()
	file := filepath.Join(t.TempDir(), "a.txt")
	if err := os.WriteFile(file, []byte("the host's file"), 0o644); err != nil {
		t.Fatal(err)
	}
	return file
}

// CR-07: with PinIP (WEB-09), a download link works from the guest's address only. A link that
// leaked let another address download the file.
func TestDownloadLinkKeepsThePinnedAddress(t *testing.T) {
	s, _, _ := startGuest(t, Options{Paths: []string{offered(t)}, PinIP: true})
	url := linkFor(t, s, "192.0.2.10")
	if w := request(s, "192.0.2.11", "GET", url, false); w.Code != http.StatusForbidden {
		t.Fatalf("the link from another address: %d %q; want 403", w.Code, w.Body.String())
	}
	if w := request(s, "192.0.2.10", "GET", url, false); w.Code != http.StatusOK || w.Body.String() != "the host's file" {
		t.Fatalf("the link from the guest's address: %d %q", w.Code, w.Body.String())
	}
}

// WEB-09: a link pins no address, a known one or not: only an authenticated request does. A
// GET /dl/ with any key, which needs no token, must not keep the guest out.
func TestUnknownLinkPinsNoAddress(t *testing.T) {
	s, _, _ := startGuest(t, Options{Paths: []string{offered(t)}, PinIP: true})
	if w := request(s, "192.0.2.66", "GET", "/dl/0123456789abcdef", false); w.Code != http.StatusNotFound {
		t.Fatalf("an unknown link: %d; want 404", w.Code)
	}
	if w := request(s, "192.0.2.10", "GET", "/api/items", true); w.Code != http.StatusOK {
		t.Fatalf("the guest, after an unknown link from another address: %d; want 200", w.Code)
	}
}

// H-10: the links alive at once are bounded: a guest asking again and again no longer grows
// the table, walked at each request, without end. The newest link works.
func TestLinksAreBounded(t *testing.T) {
	s, _, _ := startGuest(t, Options{Paths: []string{offered(t)}})
	var url string
	for range maxLinks + 10 {
		url = linkFor(t, s, "192.0.2.10")
	}
	s.mu.Lock()
	n := len(s.links)
	s.mu.Unlock()
	if n > maxLinks {
		t.Fatalf("%d links kept; want %d at most", n, maxLinks)
	}
	if w := request(s, "192.0.2.10", "GET", url, false); w.Code != http.StatusOK {
		t.Fatalf("the newest link: %d", w.Code)
	}
}

// CR-15: in TLS 1.2, AEAD suites only: a client that offers CBC suites alone is refused, one
// that offers AES-GCM is served.
func TestTLS12OffersAEADSuitesOnly(t *testing.T) {
	s, _, _ := startGuest(t, Options{})
	addr := fmt.Sprintf("127.0.0.1:%d", s.Port())
	dial := func(suites ...uint16) error {
		c, err := tls.Dial("tcp", addr, &tls.Config{InsecureSkipVerify: true, MaxVersion: tls.VersionTLS12, CipherSuites: suites})
		if err == nil {
			c.Close()
		}
		return err
	}
	if err := dial(tls.TLS_ECDHE_ECDSA_WITH_AES_128_CBC_SHA, tls.TLS_ECDHE_ECDSA_WITH_AES_256_CBC_SHA); err == nil {
		t.Fatal("a TLS 1.2 client with CBC suites only was served")
	}
	if err := dial(tls.TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256); err != nil {
		t.Fatalf("a TLS 1.2 client with AES-GCM: %v", err)
	}
}

// H-10: a JSON body that stops coming, here to /api/unlock, open to anyone, holds its
// connection bodyWait at most (WEB-08).
func TestStalledJSONBodyIsCut(t *testing.T) {
	saved := bodyWait
	bodyWait = 200 * time.Millisecond
	t.Cleanup(func() { bodyWait = saved })
	s, _, _ := startGuest(t, Options{})
	c, err := tls.Dial("tcp", fmt.Sprintf("127.0.0.1:%d", s.Port()), &tls.Config{InsecureSkipVerify: true})
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	fmt.Fprint(c, "POST /api/unlock HTTP/1.1\r\nHost: guest\r\nContent-Type: application/json\r\nContent-Length: 50\r\n\r\n{")
	_ = c.SetReadDeadline(time.Now().Add(5 * time.Second))
	start := time.Now()
	_, _ = io.ReadAll(c) // the answer, then the end of the connection
	if held := time.Since(start); held > 3*time.Second {
		t.Fatalf("a stalled body held its connection %v", held)
	}
}
