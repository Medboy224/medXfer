package webshare

import (
	"net"
	"net/http"
	"testing"
)

// fakeConn is a connection from addr that knows whether it was closed.
type fakeConn struct {
	net.Conn
	addr   net.Addr
	closed bool
}

func (c *fakeConn) RemoteAddr() net.Addr { return c.addr }
func (c *fakeConn) Close() error         { c.closed = true; return nil }

func connFrom(ip string) *fakeConn {
	return &fakeConn{addr: &net.TCPAddr{IP: net.ParseIP(ip), Port: 50000}}
}

// The rules of the bound (#398): the oldest of the same address goes first; a request in
// progress is never cut; a newcomer is not kept out by the other addresses.
func TestConnGuardRules(t *testing.T) {
	t.Run("an address keeps its newest", func(t *testing.T) {
		g := &connGuard{perAddr: 2, total: 10}
		a1, a2, a3 := connFrom("192.0.2.1"), connFrom("192.0.2.1"), connFrom("192.0.2.1")
		b := connFrom("192.0.2.2")
		for _, c := range []*fakeConn{b, a1, a2, a3} {
			g.track(c, http.StateNew)
		}
		if !a1.closed || a2.closed || a3.closed || b.closed {
			t.Fatalf("closed: a1 %v a2 %v a3 %v b %v; want a1 only", a1.closed, a2.closed, a3.closed, b.closed)
		}
	})
	t.Run("a request in progress is never cut", func(t *testing.T) {
		g := &connGuard{perAddr: 2, total: 10}
		a1, a2, a3 := connFrom("192.0.2.1"), connFrom("192.0.2.1"), connFrom("192.0.2.1")
		for _, c := range []*fakeConn{a1, a2} {
			g.track(c, http.StateNew)
			g.track(c, http.StateActive)
		}
		g.track(a3, http.StateNew)
		if a1.closed || a2.closed || !a3.closed {
			t.Fatalf("closed: a1 %v a2 %v a3 %v; want the newcomer only, the others serving", a1.closed, a2.closed, a3.closed)
		}
	})
	t.Run("an idle connection goes before a newer one", func(t *testing.T) {
		g := &connGuard{perAddr: 2, total: 10}
		a1, a2, a3 := connFrom("192.0.2.1"), connFrom("192.0.2.1"), connFrom("192.0.2.1")
		g.track(a1, http.StateNew)
		g.track(a1, http.StateActive)
		g.track(a2, http.StateNew)
		g.track(a2, http.StateActive)
		g.track(a2, http.StateIdle) // its answer sent: waiting for the next request
		g.track(a3, http.StateNew)
		if a1.closed || !a2.closed || a3.closed {
			t.Fatalf("closed: a1 %v a2 %v a3 %v; want a2, idle", a1.closed, a2.closed, a3.closed)
		}
	})
	t.Run("the total: the same address first, else the oldest of all", func(t *testing.T) {
		g := &connGuard{perAddr: 10, total: 3}
		b1, b2, a1 := connFrom("192.0.2.2"), connFrom("192.0.2.3"), connFrom("192.0.2.1")
		for _, c := range []*fakeConn{b1, b2, a1} {
			g.track(c, http.StateNew)
		}
		a2 := connFrom("192.0.2.1")
		g.track(a2, http.StateNew) // a flood from a: its own oldest goes
		if b1.closed || b2.closed || !a1.closed || a2.closed {
			t.Fatalf("closed: b1 %v b2 %v a1 %v a2 %v; want a1", b1.closed, b2.closed, a1.closed, a2.closed)
		}
		guest := connFrom("192.0.2.9")
		g.track(guest, http.StateNew) // a newcomer: the oldest of all goes, not the guest
		if !b1.closed || guest.closed {
			t.Fatalf("closed: b1 %v guest %v; want b1, the guest kept", b1.closed, guest.closed)
		}
	})
	t.Run("a closed connection leaves room", func(t *testing.T) {
		g := &connGuard{perAddr: 1, total: 10}
		a1, a2 := connFrom("192.0.2.1"), connFrom("192.0.2.1")
		g.track(a1, http.StateNew)
		g.track(a1, http.StateClosed)
		g.track(a2, http.StateNew)
		if a2.closed || len(g.conns) != 1 {
			t.Fatalf("a2 closed %v, %d tracked; want a2 kept, alone", a2.closed, len(g.conns))
		}
	})
}
