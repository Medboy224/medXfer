package webshare

import (
	"net"
	"net/http"
	"slices"
	"sync"
)

// The HTTPS server's connections, past the TLS sniffing of WEB-08, are bounded (#398, H-10):
// maxConnsPerAddr for one address, maxConns in all; parameters (rule R4). An address may be a
// NAT's (WEB-09): 16 hold more than two browsers, which open 6 each.
const (
	maxConnsPerAddr = 16
	maxConns        = 128
)

// connGuard is the server's ConnState: past a bound, it closes the oldest connection that
// serves no request (still in its handshake, or idle between two), the same address's first.
// A request in progress is never cut, and a browser reopens a connection closed while idle. A
// newcomer is not kept out by the other addresses: one of theirs goes instead.
type connGuard struct {
	perAddr, total int

	mu    sync.Mutex
	conns []*guarded // oldest first
}

type guarded struct {
	c     net.Conn
	addr  string
	state http.ConnState
}

func newConnGuard() *connGuard { return &connGuard{perAddr: maxConnsPerAddr, total: maxConns} }

func (g *connGuard) track(c net.Conn, st http.ConnState) {
	g.mu.Lock()
	defer g.mu.Unlock()
	i := slices.IndexFunc(g.conns, func(x *guarded) bool { return x.c == c })
	switch st {
	case http.StateNew:
		addr := connHost(c)
		g.conns = append(g.conns, &guarded{c: c, addr: addr, state: st})
		if g.count(addr) > g.perAddr && !g.closeOldest(addr, c) {
			g.closeOldest(addr, nil) // all its others serve a request: the newcomer goes
		}
		if len(g.conns) > g.total && !g.closeOldest(addr, c) && !g.closeOldest("", c) {
			g.closeOldest("", nil)
		}
	case http.StateActive, http.StateIdle:
		if i >= 0 {
			g.conns[i].state = st
		}
	default: // closed or hijacked
		if i >= 0 {
			g.conns = slices.Delete(g.conns, i, i+1)
		}
	}
}

func (g *connGuard) count(addr string) int {
	n := 0
	for _, x := range g.conns {
		if x.addr == addr {
			n++
		}
	}
	return n
}

// closeOldest closes the oldest connection of addr ("": any) that serves no request, but
// except; it reports whether there was one.
func (g *connGuard) closeOldest(addr string, except net.Conn) bool {
	for i, x := range g.conns {
		if (addr == "" || x.addr == addr) && x.c != except && x.state != http.StateActive {
			_ = x.c.Close()
			g.conns = slices.Delete(g.conns, i, i+1)
			return true
		}
	}
	return false
}

// connHost is the address c comes from, without its port.
func connHost(c net.Conn) string {
	host, _, err := net.SplitHostPort(c.RemoteAddr().String())
	if err != nil {
		return c.RemoteAddr().String()
	}
	return host
}
