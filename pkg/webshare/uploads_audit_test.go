package webshare

// Lot W of the audit of 29 November: an upload that stops or fails holds nothing, and opens
// its files one at a time.

import (
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

// uploadAccepted announces files to s and has the host accept them.
func uploadAccepted(t *testing.T, s *Session, g *guest, files ...UploadFile) string {
	t.Helper()
	code, m := g.announce(files...)
	if code != http.StatusCreated {
		t.Fatalf("announce: %d %v", code, m)
	}
	ticket := m["ticket"].(string)
	if err := s.Answer(ticket, true); err != nil {
		t.Fatal(err)
	}
	return ticket
}

// H-8: a chunk whose body stops coming does not hold the host: cancelling the upload, or
// stopping the share, ends its read. Both waited for the chunk's lock, held while its body was
// read, without end.
func TestStalledChunkDoesNotHoldTheHost(t *testing.T) {
	for _, stop := range []string{"cancel", "close"} {
		t.Run(stop, func(t *testing.T) {
			s, g, rec := startGuest(t, Options{ReceiveDir: t.TempDir()})
			ticket := uploadAccepted(t, s, g, UploadFile{"a.bin", 1000})
			body, feed := io.Pipe()
			t.Cleanup(func() { feed.Close() })
			go func() { _, _ = feed.Write(make([]byte, 100)) }() // 100 bytes of 1000, then nothing
			req, err := http.NewRequest("PUT", g.base+"/api/uploads/"+ticket+"/0?offset=0", body)
			if err != nil {
				t.Fatal(err)
			}
			req.ContentLength = 1000
			req.Header.Set("Authorization", "Bearer "+s.Token())
			go func() {
				if resp, err := g.client.Do(req); err == nil {
					resp.Body.Close()
				}
			}()
			for deadline := time.Now().Add(10 * time.Second); !slices.Contains(rec.kinds(), "upload_progress"); {
				if time.Now().After(deadline) {
					t.Fatal("the chunk never came")
				}
				time.Sleep(10 * time.Millisecond)
			}
			done := make(chan struct{})
			go func() {
				if stop == "cancel" {
					_ = s.CancelUpload(ticket)
				} else {
					s.Close()
				}
				close(done)
			}()
			select {
			case <-done:
			case <-time.After(5 * time.Second):
				feed.Close()
				t.Fatalf("%s waited for a chunk that stopped coming", stop)
			}
		})
	}
}

// H-9: a file that cannot be made durable, hence not named, fails its upload. The guest reads
// "failed", the host is told, and the session takes another upload. The upload stayed
// "accepted" with every byte received: the page showed it sent, the session answered busy.
func TestUploadThatCannotCompleteFails(t *testing.T) {
	dir := t.TempDir()
	s, g, rec := startGuest(t, Options{ReceiveDir: dir})
	ticket := uploadAccepted(t, s, g, UploadFile{"a.txt", 5})
	saved := syncFile
	syncFile = func(*os.File) error { return errors.New("no space left on device") }
	t.Cleanup(func() { syncFile = saved })
	if code, m := g.chunk(ticket, 0, 0, []byte("12345")); code != http.StatusInternalServerError {
		t.Fatalf("the last chunk: %d %v; want 500", code, m)
	}
	syncFile = saved
	if _, m := g.json("GET", "/api/uploads/"+ticket, nil); m["state"] != upFailed {
		t.Fatalf("the upload after the failure: %v; want %q", m, upFailed)
	}
	if !strings.Contains(rec.text(), "upload_cancelled map[error:write_failed") {
		t.Fatalf("the host was not told:\n%s", rec.text())
	}
	if got := names(t, dir); len(got) != 0 {
		t.Fatalf("left in the folder: %v", got)
	}
	if code, m := g.announce(UploadFile{"b.txt", 1}); code != http.StatusCreated {
		t.Fatalf("the next upload: %d %v; the session stays busy", code, m)
	}
}

// H-9: an upload accepted at once (AutoAccept) whose folder cannot be made fails, and leaves
// the session free. It stayed the active upload: every next one got 409 busy.
func TestAutoAcceptFailureLeavesTheSessionFree(t *testing.T) {
	file := filepath.Join(t.TempDir(), "a-file")
	if err := os.WriteFile(file, nil, 0o644); err != nil {
		t.Fatal(err)
	}
	_, g, _ := startGuest(t, Options{ReceiveDir: filepath.Join(file, "inside"), AutoAccept: true})
	for i := range 2 {
		if code, m := g.announce(UploadFile{"a.txt", 1}); code != http.StatusInternalServerError {
			t.Fatalf("upload %d: %d %v; want 500, not busy", i, code, m)
		}
	}
}

// H-11: accepting an upload opens no file: a part file is open only while one of its chunks
// is written. Every part file was opened at the answer, up to DefaultMaxFiles at once: past the
// 1024 descriptors a process often has.
func TestAcceptedUploadHoldsNoFileOpen(t *testing.T) {
	dir := t.TempDir()
	s, g, _ := startGuest(t, Options{ReceiveDir: dir})
	files := make([]UploadFile, 300)
	for i := range files {
		files[i] = UploadFile{fmt.Sprintf("f%03d.bin", i), 2}
	}
	ticket := uploadAccepted(t, s, g, files...)
	open := func() int {
		up := s.upload(ticket)
		up.mu.Lock()
		defer up.mu.Unlock()
		n := 0
		for _, f := range up.files {
			if f.f != nil {
				n++
			}
		}
		return n
	}
	if n := open(); n != 0 {
		t.Fatalf("%d part files open after the answer; want 0", n)
	}
	if code, m := g.chunk(ticket, 0, 0, []byte("a")); code != http.StatusOK {
		t.Fatalf("half a file: %d %v", code, m)
	}
	if n := open(); n != 0 {
		t.Fatalf("%d part files open between two chunks; want 0", n)
	}
	for i := range files {
		offset := int64(0)
		if i == 0 {
			offset = 1
		}
		if code, m := g.chunk(ticket, i, offset, []byte("ab")[offset:]); code != http.StatusOK {
			t.Fatalf("file %d: %d %v", i, code, m)
		}
	}
	if got := names(t, dir); len(got) != len(files) || got[0] != "f000.bin" {
		t.Fatalf("received %d files: %v…", len(got), got[:min(3, len(got))])
	}
	if data, _ := os.ReadFile(filepath.Join(dir, "f000.bin")); string(data) != "ab" {
		t.Fatalf("f000.bin: %q", data)
	}
}

// Security review of lot W: a part file is opened again for each chunk (H-11). One replaced
// between two chunks is neither written into nor removed: the upload fails.
func TestReplacedPartFileIsLeftAlone(t *testing.T) {
	dir := t.TempDir()
	s, g, _ := startGuest(t, Options{ReceiveDir: dir})
	ticket := uploadAccepted(t, s, g, UploadFile{"a.bin", 4})
	if code, m := g.chunk(ticket, 0, 0, []byte("ab")); code != http.StatusOK {
		t.Fatalf("the first chunk: %d %v", code, m)
	}
	part := filepath.Join(dir, ".medxfer-"+ticket+"-0.part")
	if err := os.Remove(part); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(part, []byte("another's"), 0o644); err != nil {
		t.Fatal(err)
	}
	if code, m := g.chunk(ticket, 0, 2, []byte("cd")); code != http.StatusInternalServerError {
		t.Fatalf("a chunk into a replaced part file: %d %v; want 500", code, m)
	}
	if got, _ := os.ReadFile(part); string(got) != "another's" {
		t.Fatalf("the file put in its place: %q", got)
	}
	if _, err := os.Stat(filepath.Join(dir, "a.bin")); err == nil {
		t.Fatal("a.bin was made from a file this upload did not make")
	}
}
