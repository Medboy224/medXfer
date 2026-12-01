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
	// shut closes a connection that goes, outside the lock and without waiting: TLS's
	// close_notify may wait 5 s for a peer that reads nothing, and StateNew comes from the
	// server's accept loop. nil: closed at once.
	shut func(net.Conn)

	mu    sync.Mutex
	conns []*guarded // oldest first
}

type guarded struct {
	c     net.Conn
	addr  string
	state http.ConnState
}

func newConnGuard() *connGuard {
	return &connGuard{perAddr: maxConnsPerAddr, total: maxConns, shut: func(c net.Conn) { go c.Close() }}
}

func (g *connGuard) track(c net.Conn, st http.ConnState) {
	g.mu.Lock()
	drop := g.trackLocked(c, st)
	g.mu.Unlock()
	for _, x := range drop {
		if g.shut != nil {
			g.shut(x)
		} else {
			_ = x.Close()
		}
	}
}

// trackLocked records c's state and returns the connections to close.
func (g *connGuard) trackLocked(c net.Conn, st http.ConnState) (drop []net.Conn) {
	i := slices.IndexFunc(g.conns, func(x *guarded) bool { return x.c == c })
	switch st {
	case http.StateNew:
		addr := connHost(c)
		g.conns = append(g.conns, &guarded{c: c, addr: addr, state: st})
		if g.count(addr) > g.perAddr {
			drop = append(drop, g.oldest(addr, c, c)) // all its others serving: the newcomer goes
		}
		if len(g.conns) > g.total {
			x := g.oldest(addr, c, nil)
			if x == nil {
				x = g.oldest("", c, c)
			}
			drop = append(drop, x)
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
	return slices.DeleteFunc(drop, func(x net.Conn) bool { return x == nil })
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

// oldest takes out the oldest connection of addr ("": any) that serves no request, other
// than except; else fallback, taken out too (nil: none).
func (g *connGuard) oldest(addr string, except, fallback net.Conn) net.Conn {
	for i, x := range g.conns {
		if (addr == "" || x.addr == addr) && x.c != except && x.state != http.StateActive {
			g.conns = slices.Delete(g.conns, i, i+1)
			return x.c
		}
	}
	if fallback != nil {
		if i := slices.IndexFunc(g.conns, func(x *guarded) bool { return x.c == fallback }); i >= 0 {
			g.conns = slices.Delete(g.conns, i, i+1)
			return fallback
		}
	}
	return nil
}

// connHost is the address c comes from, without its port.
func connHost(c net.Conn) string {
	host, _, err := net.SplitHostPort(c.RemoteAddr().String())
	if err != nil {
		return c.RemoteAddr().String()
	}
	return host
}
