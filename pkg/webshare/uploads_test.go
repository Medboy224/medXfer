package webshare

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"testing"
	"time"
)

func (g *guest) json(method, path string, body any) (int, map[string]any) {
	g.t.Helper()
	var r *bytes.Reader
	if body != nil {
		b, _ := json.Marshal(body)
		r = bytes.NewReader(b)
	} else {
		r = bytes.NewReader(nil)
	}
	resp := g.do(method, path, g.s.Token(), r)
	var m map[string]any
	_ = json.NewDecoder(resp.Body).Decode(&m)
	return resp.StatusCode, m
}

func (g *guest) announce(files ...UploadFile) (int, map[string]any) {
	g.t.Helper()
	return g.json("POST", "/api/uploads", map[string]any{"files": files})
}

func (g *guest) chunk(ticket string, index int, offset int64, data []byte) (int, map[string]any) {
	g.t.Helper()
	resp := g.do("PUT", fmt.Sprintf("/api/uploads/%s/%d?offset=%d", ticket, index, offset), g.s.Token(), bytes.NewReader(data))
	var m map[string]any
	_ = json.NewDecoder(resp.Body).Decode(&m)
	return resp.StatusCode, m
}

func names(t *testing.T, dir string) []string {
	t.Helper()
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	var out []string
	for _, e := range entries {
		out = append(out, e.Name())
	}
	sort.Strings(out)
	return out
}

// WEB-06, WEB-07, #157 (2a, 2b, 2c): the guest announces its files, the host accepts, each chunk
// is checked against the announce, a name taken gets another, the ticket lives until the last
// file, and no part file stays.
func TestUploadAccepted(t *testing.T) {
	dir := t.TempDir()
	docsDir := filepath.Join(dir, "Documents")
	if err := os.MkdirAll(docsDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(docsDir, "a.txt"), []byte("the host's own"), 0o644); err != nil {
		t.Fatal(err)
	}
	s, g, rec := startGuest(t, Options{ReceiveDir: dir})
	code, m := g.announce(UploadFile{"a.txt", 10}, UploadFile{"sous/dossier/b.bin", 20}, UploadFile{"vide.txt", 0})
	if code != http.StatusCreated || m["state"] != upPending || m["chunk"] != float64(ChunkSize) {
		t.Fatalf("announce: %d %v", code, m)
	}
	ticket := m["ticket"].(string)
	if !strings.Contains(rec.text(), "upload_request map[auto:false files:[{a.txt 10} {b.bin 20} {vide.txt 0}]") {
		t.Fatalf("the host's request:\n%s", rec.text())
	}
	if code, m := g.chunk(ticket, 0, 0, []byte("0123456789")); code != http.StatusConflict || m["error"] != "not_accepted" {
		t.Fatalf("before the host's answer: %d %v", code, m)
	}

	if err := s.Answer(ticket, true); err != nil {
		t.Fatal(err)
	}
	if code, m := g.chunk(ticket, 0, 0, []byte("0123456789")); code != http.StatusOK || m["received"] != float64(10) {
		t.Fatalf("a.txt: %d %v", code, m)
	}
	if code, m := g.chunk(ticket, 1, 5, []byte("x")); code != http.StatusConflict || m["error"] != "offset" || m["received"] != float64(0) {
		t.Fatalf("a chunk out of place: %d %v", code, m)
	}
	if code, m := g.chunk(ticket, 9, 0, []byte("x")); code != http.StatusNotFound {
		t.Fatalf("a file not announced: %d %v", code, m)
	}
	if code, m := g.chunk(ticket, 1, 0, bytes.Repeat([]byte("b"), 8)); code != http.StatusOK || m["received"] != float64(8) {
		t.Fatalf("b.bin, first chunk: %d %v", code, m)
	}
	if code, m := g.json("GET", "/api/uploads/"+ticket, nil); code != http.StatusOK || m["state"] != upAccepted {
		t.Fatalf("state: %d %v", code, m)
	}
	if code, m := g.chunk(ticket, 1, 8, bytes.Repeat([]byte("b"), 12)); code != http.StatusOK || m["received"] != float64(20) {
		t.Fatalf("b.bin, last chunk: %d %v", code, m)
	}
	if code, m := g.json("GET", "/api/uploads/"+ticket, nil); code != http.StatusOK || m["state"] != upDone {
		t.Fatalf("state at the end: %d %v", code, m)
	}

	if got := names(t, dir); strings.Join(got, ",") != "Documents,Other" {
		t.Fatalf("top folders %v", got)
	}
	if got := names(t, docsDir); strings.Join(got, ",") != "a (1).txt,a.txt,vide.txt" {
		t.Fatalf("Documents files %v", got)
	}
	if got := names(t, filepath.Join(dir, "Other")); strings.Join(got, ",") != "b.bin" {
		t.Fatalf("Other files %v", got)
	}
	if own, _ := os.ReadFile(filepath.Join(docsDir, "a.txt")); string(own) != "the host's own" {
		t.Fatalf("the host's file overwritten: %q", own)
	}
	if got, _ := os.ReadFile(filepath.Join(docsDir, "a (1).txt")); string(got) != "0123456789" {
		t.Fatalf("a (1).txt: %q", got)
	}
	kinds := strings.Join(rec.kinds(), ",")
	if strings.Count(kinds, "upload_file_done") != 3 || !strings.HasSuffix(kinds, "upload_done") {
		t.Fatalf("events %s", kinds)
	}
	// Free again: another upload may come.
	if code, _ := g.announce(UploadFile{"c.txt", 1}); code != http.StatusCreated {
		t.Fatalf("the next upload: %d", code)
	}
}

// WEB-06: refused, the guest is told and the quota is given back.
func TestUploadRefused(t *testing.T) {
	dir := t.TempDir()
	s, g, rec := startGuest(t, Options{ReceiveDir: dir, MaxBytes: 100})
	_, m := g.announce(UploadFile{"a.txt", 60})
	ticket := m["ticket"].(string)
	if err := s.Answer(ticket, false); err != nil {
		t.Fatal(err)
	}
	if _, m := g.json("GET", "/api/uploads/"+ticket, nil); m["state"] != upRefused {
		t.Fatalf("state %v", m)
	}
	if code, m := g.chunk(ticket, 0, 0, []byte("x")); code != http.StatusConflict || m["state"] != upRefused {
		t.Fatalf("a chunk after the refusal: %d %v", code, m)
	}
	if _, m := g.json("GET", "/api/session", nil); m["bytes_left"] != float64(100) || m["receive"] != true {
		t.Fatalf("session %v", m)
	}
	if err := s.Answer(ticket, true); err == nil {
		t.Fatal("answered twice")
	}
	if !strings.Contains(strings.Join(rec.kinds(), ","), "upload_refused") || len(names(t, dir)) != 0 {
		t.Fatalf("events %v, files %v", rec.kinds(), names(t, dir))
	}
}

// WEB-06, WEB-07: one upload at a time, within the quotas, under safe names; none without a
// receiving folder.
func TestUploadRules(t *testing.T) {
	dir := t.TempDir()
	s, g, _ := startGuest(t, Options{ReceiveDir: dir, MaxBytes: 100, MaxFiles: 2})
	for _, bad := range []string{"", "../x.txt", "a/../../x.txt", "/etc/passwd"} {
		if code, m := g.announce(UploadFile{bad, 1}); code != http.StatusBadRequest {
			t.Errorf("name %q: %d %v", bad, code, m)
		}
	}
	if code, _ := g.announce(UploadFile{"a", -1}); code != http.StatusBadRequest {
		t.Errorf("a negative size: %d", code)
	}
	if code, m := g.announce(); code != http.StatusBadRequest || m["error"] != "no_files" {
		t.Errorf("nothing announced: %d %v", code, m)
	}
	if code, m := g.announce(UploadFile{"a", 101}); code != http.StatusRequestEntityTooLarge || m["error"] != "quota" {
		t.Errorf("over MaxBytes: %d %v", code, m)
	}
	if code, m := g.announce(UploadFile{"a", 1}, UploadFile{"b", 1}, UploadFile{"c", 1}); code != http.StatusRequestEntityTooLarge || m["error"] != "quota" {
		t.Errorf("over MaxFiles: %d %v", code, m)
	}
	if code, _ := g.announce(UploadFile{"a", 1}); code != http.StatusCreated {
		t.Fatalf("within the quotas: %d", code)
	}
	if code, m := g.announce(UploadFile{"b", 1}); code != http.StatusConflict || m["error"] != "busy" {
		t.Errorf("a second at once: %d %v", code, m)
	}
	_ = s

	_, g2, _ := startGuest(t, Options{})
	if code, m := g2.announce(UploadFile{"a", 1}); code != http.StatusForbidden || m["error"] != "uploads_off" {
		t.Errorf("no receiving folder: %d %v", code, m)
	}
}

// #299: announced sizes whose sum overflows an int64 are refused, not wrapped under the quota.
func TestUploadSizesOverflow(t *testing.T) {
	_, g, _ := startGuest(t, Options{ReceiveDir: t.TempDir(), MaxBytes: 1 << 20})
	huge := int64(1) << 62
	code, m := g.announce(UploadFile{"a", huge}, UploadFile{"b", huge}, UploadFile{"c", huge})
	if code != http.StatusRequestEntityTooLarge || m["error"] != "quota" {
		t.Fatalf("three files of 2^62 bytes under a 1 MiB quota: %d %v", code, m)
	}
}

// #157 (2b): a chunk past the size announced cancels the upload; nothing incomplete stays.
func TestUploadTooBig(t *testing.T) {
	dir := t.TempDir()
	_, g, rec := startGuest(t, Options{ReceiveDir: dir, AutoAccept: true})
	_, m := g.announce(UploadFile{"a.txt", 4})
	if m["state"] != upAccepted {
		t.Fatalf("auto-accepted: %v", m)
	}
	ticket := m["ticket"].(string)
	if code, m := g.chunk(ticket, 0, 0, []byte("12345")); code != http.StatusRequestEntityTooLarge {
		t.Fatalf("one byte too many: %d %v", code, m)
	}
	if got := names(t, filepath.Join(dir, "Documents")); len(got) != 0 {
		t.Fatalf("files left in Documents %v", got)
	}
	if !strings.Contains(strings.Join(rec.kinds(), ","), "upload_cancelled") {
		t.Fatalf("events %v", rec.kinds())
	}
}

// The guest gives up, or the session ends: the incomplete files go, the complete ones stay.
func TestUploadCancelled(t *testing.T) {
	dir := t.TempDir()
	s, g, rec := startGuest(t, Options{ReceiveDir: dir, AutoAccept: true})
	_, m := g.announce(UploadFile{"done.txt", 2}, UploadFile{"half.txt", 4})
	ticket := m["ticket"].(string)
	g.chunk(ticket, 0, 0, []byte("ok"))
	g.chunk(ticket, 1, 0, []byte("ha"))
	if resp := g.do("DELETE", "/api/uploads/"+ticket, s.Token(), nil); resp.StatusCode != http.StatusNoContent {
		t.Fatalf("cancel: %d", resp.StatusCode)
	}
	if got := names(t, filepath.Join(dir, "Documents")); strings.Join(got, ",") != "done.txt" {
		t.Fatalf("files %v", got)
	}
	if !strings.Contains(strings.Join(rec.kinds(), ","), "upload_cancelled") {
		t.Fatalf("events %v", rec.kinds())
	}

	_, m = g.announce(UploadFile{"late.txt", 4})
	g.chunk(m["ticket"].(string), 0, 0, []byte("la"))
	s.Close()
	waitDone(t, s)
	if got := names(t, filepath.Join(dir, "Documents")); strings.Join(got, ",") != "done.txt" {
		t.Fatalf("after the session's end: %v", got)
	}
}

// testClock is a time that moves when the test says so.
type testClock struct {
	mu sync.Mutex
	t  time.Time
}

func (c *testClock) now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.t
}

func (c *testClock) advance(d time.Duration) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.t = c.t.Add(d)
}

// WEB-10: an upload waiting for the host, or coming, keeps the session; its end lets it expire.
// The session runs on the test's clock: on a loaded machine, its 150 ms ran out before the
// upload was announced, and the guest found no session (#410).
func TestUploadKeepsSession(t *testing.T) {
	dir := t.TempDir()
	clock := &testClock{t: time.Now()}
	s, g, _ := startGuestAt(t, Options{ReceiveDir: dir, TTL: 150 * time.Millisecond}, clock.now)
	s.mu.Lock()
	s.recheck = 50 * time.Millisecond
	s.mu.Unlock()
	_, m := g.announce(UploadFile{"a.txt", 1}) // however long it takes: the session's clock stands still
	clock.advance(time.Second)                 // past its expiry, while the host decides
	time.Sleep(400 * time.Millisecond)         // checked several times meanwhile
	if s.Closed() != "" {
		t.Fatal("expired while the host decides")
	}
	if err := s.Answer(m["ticket"].(string), false); err != nil {
		t.Fatal(err)
	}
	clock.advance(time.Second) // past the TTL the end of the upload gave back
	waitDone(t, s)
	if s.Closed() != ClosedExpired {
		t.Fatalf("closed %q", s.Closed())
	}
}

// #459: Web Share uploads are sorted into English category folders under ReceiveDir.
func TestUploadCategorizedByType(t *testing.T) {
	dir := t.TempDir()
	_, g, _ := startGuest(t, Options{ReceiveDir: dir, AutoAccept: true})
	cases := []struct{ name, cat string }{
		{"photo.jpg", "Images"},
		{"clip.mp4", "Videos"},
		{"song.mp3", "Audio"},
		{"app.apk", "Apps"},
		{"report.pdf", "Documents"},
		{"data.bin", "Other"},
	}
	files := make([]UploadFile, len(cases))
	for i, c := range cases {
		files[i] = UploadFile{Name: c.name, Size: 3}
	}
	code, m := g.announce(files...)
	if code != http.StatusCreated {
		t.Fatalf("announce: %d %v", code, m)
	}
	ticket := m["ticket"].(string)
	for i := range cases {
		if code, cm := g.chunk(ticket, i, 0, []byte("abc")); code != http.StatusOK {
			t.Fatalf("chunk %d: %d %v", i, code, cm)
		}
	}
	for _, c := range cases {
		want := filepath.Join(dir, c.cat, c.name)
		if got, err := os.ReadFile(want); err != nil || string(got) != "abc" {
			t.Fatalf("%s not in %s: %q (%v)", c.name, want, got, err)
		}
	}
}

// STO-11, #459: a regular file owned by the user sharing a category folder name is never
// overwritten or deleted when an upload arrives.
func TestUploadCategoryConflictDoesNotDeleteUserFile(t *testing.T) {
	dir := t.TempDir()
	blocker := filepath.Join(dir, "Documents")
	if err := os.WriteFile(blocker, []byte("keep me"), 0o644); err != nil {
		t.Fatal(err)
	}
	_, g, _ := startGuest(t, Options{ReceiveDir: dir, AutoAccept: true})
	code, m := g.announce(UploadFile{"a.txt", 3})
	if code != http.StatusCreated {
		t.Fatalf("announce: %d %v", code, m)
	}
	ticket := m["ticket"].(string)
	if code, cm := g.chunk(ticket, 0, 0, []byte("abc")); code != http.StatusInternalServerError {
		t.Fatalf("chunk against category file blocker: %d %v; want 500", code, cm)
	}
	if got, err := os.ReadFile(blocker); err != nil || string(got) != "keep me" {
		t.Fatalf("user file altered: %q (%v)", got, err)
	}
}

// STO-13, #459: a category folder symlink pointing outside ReceiveDir is refused by os.Root.
func TestUploadSymlinkOutsideReceiveDirRefused(t *testing.T) {
	dir := t.TempDir()
	outside := t.TempDir()
	if err := os.Symlink(outside, filepath.Join(dir, "Documents")); err != nil {
		t.Skipf("symlink unavailable: %v", err)
	}
	_, g, _ := startGuest(t, Options{ReceiveDir: dir, AutoAccept: true})
	code, m := g.announce(UploadFile{"a.txt", 3})
	if code != http.StatusCreated {
		t.Fatalf("announce: %d %v", code, m)
	}
	ticket := m["ticket"].(string)
	if code, cm := g.chunk(ticket, 0, 0, []byte("abc")); code != http.StatusInternalServerError {
		t.Fatalf("chunk through escaping symlink: %d %v; want 500", code, cm)
	}
	if got := names(t, outside); len(got) != 0 {
		t.Fatalf("wrote outside ReceiveDir: %v", got)
	}
}
