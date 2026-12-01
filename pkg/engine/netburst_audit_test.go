package engine

import (
	"net"
	"strconv"
	"testing"
	"time"
)

// M-15 (g, audit of 29 November): a burst ends within a bound, however slowly the peer sends.
// Its read deadline started again at each read: a byte now and then held the read forever.
func TestSlowBurstEnds(t *testing.T) {
	port, wait, err := RunNetworkBurstServer("127.0.0.1", "127.0.0.1", 1<<20, 200*time.Millisecond)
	if err != nil {
		t.Fatal(err)
	}
	c, err := net.Dial("tcp4", net.JoinHostPort("127.0.0.1", strconv.Itoa(port)))
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	stop := make(chan struct{})
	defer close(stop)
	go func() { // a byte every 100 ms: always within the read deadline
		for {
			select {
			case <-stop:
				return
			case <-time.After(100 * time.Millisecond):
				if _, err := c.Write([]byte{1}); err != nil {
					return
				}
			}
		}
	}()
	done := make(chan struct{})
	go func() {
		_, _ = wait()
		close(done)
	}()
	select {
	case <-done:
	case <-time.After(8 * time.Second):
		t.Fatal("a peer that sends a byte now and then holds the burst open")
	}
}
