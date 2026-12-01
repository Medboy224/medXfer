package webshare

import (
	"crypto/tls"
	"fmt"
	"sync"
	"testing"
	"time"
)

// #398, H-10 (audit of 29 November): past the TLS handshake, nothing bounded the connections.
// A device of the network, with neither PIN nor token, kept as many as it opened, each holding a
// goroutine and a descriptor. One address now keeps 16; its oldest go first, its newest stays.
func TestEstablishedConnectionsAreBounded(t *testing.T) {
	s, _, _ := startGuest(t, Options{})
	const opened = 24
	conns := make([]*tls.Conn, opened)
	for i := range conns {
		c, err := tls.Dial("tcp", fmt.Sprintf("127.0.0.1:%d", s.Port()), &tls.Config{InsecureSkipVerify: true})
		if err != nil {
			t.Fatal(err)
		}
		defer c.Close()
		conns[i] = c
	}
	open := make([]bool, opened)
	var wg sync.WaitGroup
	for i, c := range conns {
		wg.Add(1)
		go func() {
			defer wg.Done()
			_ = c.SetReadDeadline(time.Now().Add(time.Second))
			var b [1]byte
			_, err := c.Read(b[:])
			open[i] = isTimeout(err) // still open: only our deadline ended the read
		}()
	}
	wg.Wait()
	n := 0
	for _, o := range open {
		if o {
			n++
		}
	}
	if n > 16 {
		t.Fatalf("%d of %d idle TLS connections from one address stay open, want 16 at most", n, opened)
	}
	if !open[opened-1] {
		t.Fatal("the newest connection was closed: a guest arriving last would be kept out")
	}
}
