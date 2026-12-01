package api

import (
	"net"
	"testing"
	"time"

	"github.com/Medboy224/medXfer/pkg/session"
)

// benchPair is a session's two ends over the loopback: the side that answers, the side that asks.
func benchPair(t *testing.T) (answering, asking *session.Channel) {
	t.Helper()
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	accepted := make(chan net.Conn, 1)
	go func() {
		c, _ := ln.Accept()
		accepted <- c
	}()
	c, err := net.Dial("tcp4", ln.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	s := <-accepted
	answering, asking = session.NewChannel(s), session.NewChannel(c)
	t.Cleanup(func() { answering.Close(); asking.Close() })
	return answering, asking
}

// M-15 (g, audit of 29 November): one network burst is served at a time. Each bench_burst_req
// of the peer opened a listener and its goroutine, as many as it asked for.
func TestBenchBurstsOneAtATime(t *testing.T) {
	answering, asking := benchPair(t)
	for range 5 {
		AnswerBench(answering, session.Message{Type: "bench_burst_req", BenchSize: 1 << 20})
	}
	ready := make(chan int, 1)
	go func() {
		n := 0
		defer func() { ready <- n }()
		for {
			m, err := asking.Read()
			if err != nil {
				return
			}
			if m.Type == "bench_burst_ready" && m.DataPort > 0 {
				n++
			}
		}
	}()
	time.Sleep(500 * time.Millisecond)
	asking.Close()
	if n := <-ready; n != 1 {
		t.Fatalf("%d bursts served at once for 5 requests, want 1", n)
	}
}
