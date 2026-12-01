package main

import (
	"bufio"
	"fmt"
	"io"
	"os"
	"strings"
)

// sharer is what xfer share needs of its Web Share session.
type sharer interface {
	Close()
	Done() <-chan struct{}
	Answer(ticket string, accept bool) error
}

// shareLoop runs xfer share until its session ends or a signal comes (M-15):
//   - the host's answers are read apart, so Ctrl+C stops it even while it asks;
//   - the guest's requests to send (answers) are taken at once, never waiting for the host. One
//     upload lives at a time (WEB-06): a newer request is the one asked, an older one is over,
//     refused quietly;
//   - a closed input refuses the request asked, and those that follow.
func shareLoop(sess sharer, answers <-chan map[string]any, in io.Reader, sig <-chan os.Signal) {
	stop := make(chan struct{})
	defer close(stop)
	lines := readLines(in, stop)
	var asked map[string]any
	closed := false
	answer := func(req map[string]any, accept, quiet bool) {
		if err := sess.Answer(fmt.Sprint(req["ticket"]), accept); err != nil && !quiet {
			fmt.Printf("[-] %v\n", err)
		}
	}
	for {
		select {
		case <-sig:
			sess.Close()
			<-sess.Done()
			return
		case <-sess.Done():
			return
		case req := <-answers:
			if closed {
				answer(req, false, false)
				continue
			}
			if asked != nil {
				answer(asked, false, true)
			}
			asked = req
			fmt.Printf("[?] The guest sends %v (%v bytes). Accept? [y/N] ", req["files"], req["total"])
		case line, ok := <-lines:
			if !ok {
				lines, closed = nil, true
			}
			if asked != nil {
				answer(asked, ok && strings.EqualFold(strings.TrimSpace(line), "y"), false)
				asked = nil
			}
		}
	}
}

// readLines gives the lines of in as they come, until its end or stop.
func readLines(in io.Reader, stop <-chan struct{}) <-chan string {
	lines := make(chan string)
	go func() {
		defer close(lines)
		r := bufio.NewReader(in)
		for {
			l, err := r.ReadString('\n')
			if l != "" {
				select {
				case lines <- l:
				case <-stop:
					return
				}
			}
			if err != nil {
				return
			}
		}
	}()
	return lines
}
