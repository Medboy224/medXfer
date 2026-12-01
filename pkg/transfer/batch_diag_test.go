//go:build diag

package transfer

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	"github.com/Medboy224/medXfer/pkg/store"
)

// resumeOnFullDisk is a user who frees room and resumes as soon as the disk is said full, once.
type resumeOnFullDisk struct {
	recorder
	r     *Receiver
	calls atomic.Int32
}

func (e *resumeOnFullDisk) OnDiskFull(error) {
	if e.calls.Add(1) == 1 {
		e.r.Resume()
	}
}

// #417: the files of a batch that met a full disk are all set aside before the disk is said
// full. They were set aside one by one: a resume as soon as the first was reported was undone
// by the next one, which paused the transfer again.
func TestBatchOnAFullDiskResumedAtOnce(t *testing.T) {
	skipWithoutBatch(t)
	offer, paths, contents := tree(t, []int{100, 200}) // both batched, flushed together
	p := newOfferPair(t)
	p.serve(t, offer, paths)
	offer.TransferID = p.id.String()
	var flushes atomic.Int32
	orig := batchFlush
	batchFlush = func(b *store.Batch) []error {
		if flushes.Add(1) > 1 {
			return orig(b)
		}
		errs := make([]error, b.Len())
		for i := range errs {
			errs[i] = fmt.Errorf("sync: %w", syscall.ENOSPC)
		}
		return errs
	}
	t.Cleanup(func() { batchFlush = orig })

	r := p.receiver(t.TempDir())
	ev := &resumeOnFullDisk{r: r}
	r.Events = ev
	ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
	defer cancel()
	done := make(chan []ItemResult, 1)
	go func() {
		res, _ := r.Run(ctx, p.addr, offer)
		done <- res
	}()
	var res []ItemResult
	select {
	case res = <-done:
	case <-time.After(20 * time.Second):
		t.Fatalf("the transfer stayed paused after the resume (disk said full %d times)", ev.calls.Load())
	}
	if n := ev.calls.Load(); n != 1 {
		t.Fatalf("the disk was said full %d times for one batch, want once", n)
	}
	for i, it := range res {
		if got, _ := os.ReadFile(it.SavedPath); it.State != ItemDone || !bytes.Equal(got, contents[i]) {
			t.Fatalf("item %d after the resume: %+v", i, it)
		}
	}
}

// M-11 (audit of 29 November): a batch whose flush meets a full disk pauses the transfer
// (STO-07), as a file made durable alone does. Its files, neither durable nor named, are
// received again once the user resumes. They failed for good.
func TestBatchOnAFullDiskPauses(t *testing.T) {
	skipWithoutBatch(t)
	offer, paths, contents := tree(t, []int{100, 200}) // both batched, flushed together
	p := newOfferPair(t)
	p.serve(t, offer, paths)
	offer.TransferID = p.id.String()
	var flushes atomic.Int32
	orig := batchFlush
	batchFlush = func(b *store.Batch) []error {
		if flushes.Add(1) > 1 {
			return orig(b)
		}
		errs := make([]error, b.Len()) // the disk is full: nothing made durable, nothing named
		for i := range errs {
			errs[i] = fmt.Errorf("sync: %w", syscall.ENOSPC)
		}
		return errs
	}
	t.Cleanup(func() { batchFlush = orig })

	r := p.receiver(t.TempDir())
	ev := &diskFullRecorder{full: make(chan error, 1)}
	r.Events = ev
	ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
	defer cancel()
	done := make(chan []ItemResult, 1)
	go func() {
		res, _ := r.Run(ctx, p.addr, offer)
		done <- res
	}()
	select {
	case <-ev.full:
	case res := <-done:
		t.Fatalf("the transfer ended on a full disk: %+v", res)
	case <-time.After(30 * time.Second):
		t.Fatal("no full disk reported")
	}
	ev.mu.Lock()
	for _, e := range ev.items {
		if e.State == ItemFailed {
			ev.mu.Unlock()
			t.Fatalf("an item failed on a full disk: %+v", e)
		}
	}
	ev.mu.Unlock()
	r.Resume() // room again
	var res []ItemResult
	select {
	case res = <-done:
	case <-time.After(30 * time.Second):
		t.Fatal("the transfer did not go on after the resume")
	}
	for i, it := range res {
		if it.State != ItemDone {
			t.Fatalf("item %d after the resume: %+v; want done", i, it)
		}
		if got, _ := os.ReadFile(it.SavedPath); !bytes.Equal(got, contents[i]) {
			t.Fatalf("item %d differs", i)
		}
	}
}
