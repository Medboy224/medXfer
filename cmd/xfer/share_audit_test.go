package main

import (
	"fmt"
	"io"
	"os"
	"slices"
	"sync"
	"testing"
	"time"
)

// fakeShare is a Web Share session that records the host's answers.
type fakeShare struct {
	done     chan struct{}
	once     sync.Once
	mu       sync.Mutex
	answered []string // "ticket:accept"
}

func newFakeShare() *fakeShare { return &fakeShare{done: make(chan struct{})} }

func (f *fakeShare) Close()                { f.once.Do(func() { close(f.done) }) }
func (f *fakeShare) Done() <-chan struct{} { return f.done }
func (f *fakeShare) Answer(ticket string, accept bool) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.answered = append(f.answered, fmt.Sprintf("%s:%v", ticket, accept))
	return nil
}

func (f *fakeShare) answers() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return slices.Clone(f.answered)
}

func request(ticket string) map[string]any {
	return map[string]any{"ticket": ticket, "files": []string{"a.txt"}, "total": 4}
}

// M-15 (h, audit of 29 November): Ctrl+C stops xfer share even while it asks the host about a
// guest's request. It waited in ReadString, and the signal, taken from the terminal's default,
// did nothing until the host pressed Enter.
func TestShareStopsOnSignalWhileAsking(t *testing.T) {
	f := newFakeShare()
	answers := make(chan map[string]any, 4)
	sig := make(chan os.Signal, 1)
	in, w := io.Pipe()
	defer w.Close()
	ended := make(chan struct{})
	go func() { shareLoop(f, answers, in, sig); close(ended) }()
	answers <- request("t1")
	time.Sleep(100 * time.Millisecond) // the question is on screen
	sig <- os.Interrupt
	select {
	case <-ended:
	case <-time.After(2 * time.Second):
		t.Fatal("Ctrl+C did not stop xfer share while it asked about a request")
	}
	select {
	case <-f.Done():
	default:
		t.Fatal("the session was not closed")
	}
}

// M-15 (h): the guest's requests never wait for the host. While a question waited for its
// answer, the requests a guest made after cancelling queued up in 4 places, then held the
// guest's request in the session's Events. One upload lives at a time (WEB-06): the newest is
// the one asked, the older ones refused.
func TestShareRequestsNeverWaitForTheHost(t *testing.T) {
	f := newFakeShare()
	answers := make(chan map[string]any, 4)
	in, w := io.Pipe()
	defer w.Close()
	go shareLoop(f, answers, in, make(chan os.Signal))
	defer f.Close()
	for i := 1; i <= 10; i++ {
		select {
		case answers <- request(fmt.Sprintf("t%d", i)):
		case <-time.After(time.Second):
			t.Fatalf("request %d waited for the host's answer", i)
		}
	}
	for end := time.Now().Add(2 * time.Second); len(answers) > 0 && time.Now().Before(end); {
		time.Sleep(10 * time.Millisecond)
	}
	time.Sleep(50 * time.Millisecond)
	fmt.Fprintln(w, "y")
	for end := time.Now().Add(2 * time.Second); !slices.Contains(f.answers(), "t10:true") && time.Now().Before(end); {
		time.Sleep(10 * time.Millisecond)
	}
	got := f.answers()
	if !slices.Contains(got, "t10:true") || slices.Contains(got, "t9:true") {
		t.Fatalf("answers %v, want the newest request accepted and none before it", got)
	}
}

// M-15 (h): a closed input refuses the request asked, as an empty answer did.
func TestShareClosedInputRefuses(t *testing.T) {
	f := newFakeShare()
	answers := make(chan map[string]any, 4)
	in, w := io.Pipe()
	go shareLoop(f, answers, in, make(chan os.Signal))
	defer f.Close()
	answers <- request("t1")
	time.Sleep(100 * time.Millisecond)
	w.Close()
	for end := time.Now().Add(2 * time.Second); len(f.answers()) == 0 && time.Now().Before(end); {
		time.Sleep(10 * time.Millisecond)
	}
	if got := f.answers(); !slices.Equal(got, []string{"t1:false"}) {
		t.Fatalf("answers %v, want t1 refused", got)
	}
}
