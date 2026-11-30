package transfer

// The sender stops cleanly (audit of 29 November, lot T): a connection whose write fails, or
// that arrives while Serve stops, holds nothing for good.

import (
	"context"
	"net"
	"sync"
	"testing"
	"time"

	"github.com/Medboy224/medXfer/pkg/protocol"
)

// H-4: the receiver has three requests in flight and reads nothing more; the write of the
// first answer then fails. serveConn ends: its preparing goroutine, which waited for a free
// buffer, no longer holds the connection's slot (LIM-07) and its buffers for good.
func TestServeConnEndsWhenItsWriteFails(t *testing.T) {
	offer, paths, _ := tree(t, []int{4 * testChunk})
	s, err := NewSender(offer, paths)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(s.closeFiles)  // Serve's part: the source must not stay open (Windows)
	conn, peer := net.Pipe() // a write waits for the other end to read
	done := make(chan struct{})
	go func() { s.serveConn(conn); close(done) }()
	for i := range 3 { // the third is read once the second answer waits to be written
		if _, err := peer.Write(protocol.AppendChunkRequest(nil, 0, uint32(i))); err != nil {
			t.Fatal(err)
		}
	}
	peer.Close() // the first answer, being written, fails
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("serveConn did not end after its write failed")
	}
}

// lateListener gives one connection only once it is closed, a moment later: a connection that
// arrives while Serve stops.
type lateListener struct {
	closed chan struct{}
	once   sync.Once
	mu     sync.Mutex
	conn   net.Conn
}

func (l *lateListener) Accept() (net.Conn, error) {
	<-l.closed
	l.mu.Lock()
	c := l.conn
	l.conn = nil
	l.mu.Unlock()
	if c == nil {
		return nil, net.ErrClosed
	}
	time.Sleep(50 * time.Millisecond) // the stop has closed the connections it knew of
	return c, nil
}

func (l *lateListener) Close() error {
	l.once.Do(func() { close(l.closed) })
	return nil
}

func (l *lateListener) Addr() net.Addr { return &net.TCPAddr{} }

// M-9: a connection accepted while Serve stops is closed too. Left open, its receiver idle,
// Serve waited for it to end.
func TestServeClosesAConnectionAcceptedWhileStopping(t *testing.T) {
	offer, paths, _ := tree(t, []int{testChunk})
	s, err := NewSender(offer, paths)
	if err != nil {
		t.Fatal(err)
	}
	conn, peer := net.Pipe()
	t.Cleanup(func() { peer.Close() })
	ln := &lateListener{closed: make(chan struct{}), conn: conn}
	ctx, cancel := context.WithCancel(context.Background())
	served := make(chan error, 1)
	go func() { served <- s.Serve(ctx, ln) }()
	cancel()
	select {
	case <-served:
	case <-time.After(5 * time.Second):
		t.Fatal("Serve did not return: a connection accepted while it stopped was left open")
	}
}
