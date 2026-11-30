package main

import (
	"bytes"
	"net"
	"testing"
	"time"
)

// answerAt serves one connection on a loopback port, which fetchPeer then asks, with answer;
// it returns how many bytes went out before fetchPeer stopped reading.
func answerAt(t *testing.T, answer func(c net.Conn) int64) <-chan int64 {
	t.Helper()
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	old := discoveryPort
	discoveryPort = ln.Addr().(*net.TCPAddr).Port
	t.Cleanup(func() { discoveryPort = old })
	sent := make(chan int64, 1)
	go func() {
		c, err := ln.Accept()
		if err != nil {
			sent <- 0
			return
		}
		defer c.Close()
		_ = c.SetWriteDeadline(time.Now().Add(5 * time.Second))
		sent <- answer(c)
	}()
	return sent
}

// H-12: the answer of the device at an address typed by hand is read up to the bound of a
// probe's (#307). A device that kept sending was read whole for 1.5 s.
func TestFetchPeerReadsABoundedAnswer(t *testing.T) {
	sent := answerAt(t, func(c net.Conn) int64 {
		chunk := bytes.Repeat([]byte("x"), 64<<10)
		var n int64
		for n < 128<<20 {
			m, err := c.Write(chunk)
			n += int64(m)
			if err != nil {
				break
			}
		}
		return n
	})
	if p := fetchPeer("127.0.0.1"); p != nil {
		t.Fatalf("fetchPeer took %+v", p)
	}
	if n := <-sent; n > 16<<20 {
		t.Fatalf("%d MiB were read before fetchPeer stopped", n>>20)
	}
}

// H-12, M-5: the answer is checked as a sweep's: a port that is none, or a name with a
// terminal escape, is no medXfer device.
func TestFetchPeerChecksTheAnswer(t *testing.T) {
	for name, answer := range map[string]string{
		"port": `{"id":"medXfer-ab12-70000","device_name":"medXfer-ab12","version":"1.0.0","port":70000,"role":"sender","offer":{"file_name":"x"}}`,
		"name": `{"id":"x","device_name":"medXfer-\u001b[2J","version":"1.0.0","port":18887,"role":"sender","offer":{"file_name":"x"}}`,
	} {
		t.Run(name, func(t *testing.T) {
			answerAt(t, func(c net.Conn) int64 {
				n, _ := c.Write([]byte(answer))
				return int64(n)
			})
			if p := fetchPeer("127.0.0.1"); p != nil {
				t.Fatalf("fetchPeer took %+v", p)
			}
		})
	}
	answerAt(t, func(c net.Conn) int64 {
		n, _ := c.Write([]byte(`{"id":"medXfer-ab12-18887","device_name":"medXfer-ab12","version":"1.0.0","port":18887,"role":"sender","offer":{"file_name":"x"}}`))
		return int64(n)
	})
	if p := fetchPeer("127.0.0.1"); p == nil || p.Port != 18887 || p.HostIP != "127.0.0.1" || p.Offer == nil {
		t.Fatalf("fetchPeer of a sender: %+v", p)
	}
}
