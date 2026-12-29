package transfer

import (
	"bytes"
	"context"
	"errors"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"
)

// M-8 (audit of 29 November): a chunk written just before its item is set aside on a full disk
// (diskFull: a new generation, nothing counted) is not counted in the new generation. Counted
// there, the item ended one chunk early once resumed, and its file was "not complete".
func TestChunkOfASetAsideGenerationIsNotCounted(t *testing.T) {
	offer, paths, data := singleFile(t, 8*testChunk+5)
	p := newOfferPair(t)
	p.serve(t, offer, paths)
	offer.TransferID = p.id.String()
	out := t.TempDir()
	r := p.receiver(out)
	r.Workers = 1
	held, release := make(chan struct{}), make(chan struct{})
	var once sync.Once
	chunkWritten = func() { once.Do(func() { close(held); <-release }) }
	t.Cleanup(func() { chunkWritten = func() {} })

	ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
	defer cancel()
	done := make(chan []ItemResult, 1)
	go func() {
		res, _ := r.Run(ctx, p.addr, offer)
		done <- res
	}()
	select {
	case <-held: // chunk 0 is written, its item lock released
	case <-time.After(30 * time.Second):
		t.Fatal("no chunk written")
	}
	r.mu.Lock()
	ru := r.run
	r.mu.Unlock()
	// Another worker's write failed on a full disk: the item is set aside.
	ru.diskFull(0, ru.items[0].gen.Load(), errors.New("no space left on device"))
	close(release)
	r.Resume() // room again
	res := <-done
	want := filepath.Join(out, "Other", "f.bin")
	if res[0].State != ItemDone {
		t.Fatalf("after the resume: %+v; want done", res[0])
	}
	if got, _ := os.ReadFile(want); !bytes.Equal(got, data) {
		t.Fatal("the file differs")
	}
}
