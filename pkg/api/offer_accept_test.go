package api

import (
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/Medboy224/medXfer/pkg/session"
	"github.com/Medboy224/medXfer/pkg/testkit"
)

// M-15 (audit of 29 November): an accept naming another transfer leaves the offer waiting as it
// was. It was dropped, its listener closed: the receiver's own accept then found nothing.
func TestAcceptOfAnotherTransferKeepsTheOffer(t *testing.T) {
	sendDir, recvDir := t.TempDir(), t.TempDir()
	file := filepath.Join(sendDir, "a.txt")
	if err := os.WriteFile(file, []byte("the file sent"), 0o644); err != nil {
		t.Fatal(err)
	}
	sender := NewDaemonServer(0, sendDir, "SenderNode")
	pair := testkit.StartPair(t, sender, NewDaemonServer(0, recvDir, "ReceiverNode"))
	pair.Send([]string{file}, testkit.SendOptions{})
	pair.Receiver.WaitEvent("incoming_offer", 0)
	sender.handleSessionMessage(session.Message{Type: "accept", TransferID: "an-older-transfer"})
	pair.Receiver.Request("respond_offer", map[string]any{"accept": true})
	if e := pair.Receiver.WaitEventAny(30*time.Second, "transfer_complete", "transfer_failed"); e.Event != "transfer_complete" {
		t.Fatalf("the transfer: %s %s", e.Event, e.Data)
	}
	if got, _ := os.ReadFile(filepath.Join(recvDir, "Documents", "a.txt")); string(got) != "the file sent" {
		t.Fatalf("received %q", got)
	}
}

// M-15: a "complete" that names no transfer, this device sending none, ends nothing. It was
// taken as the end of a transfer: transfer_complete, and the cancel of whatever ran.
func TestCompleteWithoutTransferEndsNothing(t *testing.T) {
	s, n := startOwnIdentity(t, "Laptop")
	s.handleSessionMessage(session.Message{Type: "complete"})
	time.Sleep(300 * time.Millisecond) // an event, if any, arrives meanwhile
	for _, e := range n.Client.Events() {
		if e.Event == "transfer_complete" {
			t.Fatalf("a complete without a transfer: %s %s", e.Event, e.Data)
		}
	}
}
