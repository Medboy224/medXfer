package api

import (
	"encoding/json"
	"fmt"
	"strings"
	"testing"
	"time"

	"github.com/Medboy224/medXfer/pkg/session"
)

// M-15 (audit of 29 November): the peer's error, logged, stays on one line. Its text, with a
// line break, wrote lines of its own making in the journal (journal.log, plain text).
func TestPeerErrorStaysOnOneLine(t *testing.T) {
	s, n := startOwnIdentity(t, "Laptop")
	s.handleSessionMessage(session.Message{Type: session.TypeError, Code: "bad\rcode", Error: "oops\nlog INFO a line of the peer's making"})
	for end := time.Now().Add(5 * time.Second); ; time.Sleep(20 * time.Millisecond) {
		for _, e := range n.Client.Events() {
			var m map[string]string
			if e.Event != "log" || json.Unmarshal(e.Data, &m) != nil || !strings.Contains(m["message"], "peer error") {
				continue
			}
			if strings.ContainsAny(m["message"], "\r\n") {
				t.Fatalf("the peer's error is logged over several lines: %q", m["message"])
			}
			return
		}
		if time.Now().After(end) {
			t.Fatal("the peer's error was not logged")
		}
	}
}

// M-15: the unsupported answers remembered in a session are bounded: the peer names them, as
// many as it likes.
func TestUnsupportedAnswersAreBounded(t *testing.T) {
	s, _ := startOwnIdentity(t, "Laptop")
	for i := range 3 * maxUnsupported {
		s.firstUnsupported(fmt.Sprintf("unsupported message type t%d", i))
	}
	s.mu.Lock()
	n := len(s.unsupported)
	s.mu.Unlock()
	if n > maxUnsupported {
		t.Fatalf("%d unsupported answers remembered; want %d at most", n, maxUnsupported)
	}
}
