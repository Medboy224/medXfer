package main

import (
	"context"
	"io"
	"testing"
	"time"

	"github.com/Medboy224/medXfer/pkg/pairing"
)

// answers replaces the terminal for one test: lines is what stdinLines gives.
func answers(t *testing.T, lines <-chan string) {
	t.Helper()
	old := stdinLines
	stdinLines = func() <-chan string { return lines }
	t.Cleanup(func() { stdinLines = old })
}

// typed is a terminal on which line is typed once the question is on screen.
func typed(line string) <-chan string {
	c := make(chan string, 1)
	time.AfterFunc(100*time.Millisecond, func() { c <- line })
	return c
}

func closedInput() <-chan string {
	c := make(chan string)
	close(c)
	return c
}

// A [Y/n] question: Enter alone is yes, but no answer is no, without a terminal or with
// nothing typed in time (#301). xfer send -i sent without confirmation 60 s after the
// receiver paired.
func TestYesByDefaultNeedsAnAnswer(t *testing.T) {
	oldWait := trustPromptTimeout
	trustPromptTimeout = time.Second
	t.Cleanup(func() { trustPromptTimeout = oldWait })
	for _, c := range []struct {
		name string
		in   func() <-chan string // the terminal, from the moment the question is asked
		want bool
	}{
		{"no terminal", closedInput, false},
		{"nothing typed in time", func() <-chan string { return make(chan string) }, false},
		{"Enter", func() <-chan string { return typed("\n") }, true},
		{"yes", func() <-chan string { return typed("y\n") }, true},
		{"no", func() <-chan string { return typed("n\n") }, false},
	} {
		t.Run(c.name, func(t *testing.T) {
			answers(t, c.in())
			if got := yesByDefault(context.Background()); got != c.want {
				t.Fatalf("yesByDefault = %v; want %v", got, c.want)
			}
		})
	}
}

// A line typed before a question does not answer it: an Enter pressed while xfer send -i
// waited for the receiver authorized the sending as soon as the question showed (#347).
func TestQuestionIgnoresLinesTypedBefore(t *testing.T) {
	oldWait := trustPromptTimeout
	trustPromptTimeout = 2 * time.Second
	t.Cleanup(func() { trustPromptTimeout = oldWait })
	lines := make(chan string, 2)
	lines <- "\n" // typed during the wait
	answers(t, lines)
	time.AfterFunc(300*time.Millisecond, func() { lines <- "n\n" }) // the answer, once asked
	if yesByDefault(context.Background()) {
		t.Fatal("a line typed before the question answered it")
	}

	// The same for the other device's offer of mutual trust.
	early := make(chan string, 1)
	early <- "y\n"
	ctx, cancel := context.WithTimeout(context.Background(), 300*time.Millisecond)
	defer cancel()
	if askTrustFrom(io.Discard, early)(ctx, pairing.Result{Name: "phone"}) {
		t.Fatal("a line typed before the trust question accepted mutual trust")
	}
}

// Lines that never pause (yes | xfer send -i) are dropped for a second at most, then read: the
// question never hangs.
func TestDropTypedEnds(t *testing.T) {
	lines := make(chan string)
	stop := make(chan struct{})
	t.Cleanup(func() { close(stop) })
	go func() {
		for {
			select {
			case lines <- "y\n":
			case <-stop:
				return
			}
		}
	}()
	done := make(chan struct{})
	go func() {
		dropTyped(lines)
		close(done)
	}()
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("dropTyped never ended on lines that never pause")
	}
}

// The answers every question reads, xfer node's among them, which took anything but « n »
// for a yes (#347): an explicit yes, or Enter where yes is the default.
func TestYesAnswer(t *testing.T) {
	for _, c := range []struct {
		line       string
		enterIsYes bool
		want       bool
	}{
		{"\n", true, true}, {"y", true, true}, {" Oui \n", true, true}, {"yes", false, true}, {"o", false, true},
		{"\n", false, false}, {"n", true, false}, {"non", true, false}, {"no", true, false}, {"x", true, false}, {"nope", true, false},
	} {
		if got := yesAnswer(c.line, c.enterIsYes); got != c.want {
			t.Errorf("yesAnswer(%q, %v) = %v; want %v", c.line, c.enterIsYes, got, c.want)
		}
	}
}

// xfer recv asks before downloading: without a terminal the answer is no, where
// `xfer recv </dev/null` accepted everything (#314). --auto-accept accepts without asking.
func TestRecvConfirmation(t *testing.T) {
	answers(t, closedInput())
	if acceptOffer(false) {
		t.Fatal("xfer recv without a terminal accepted the offer")
	}
	answers(t, typed("n\n")) // not read: nothing is asked
	if !acceptOffer(true) {
		t.Fatal("--auto-accept did not accept")
	}
}
