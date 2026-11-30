package transfer

// The batch of small files (WP-4.11) on its way out of Run (audit of 29 November, lot T).
// A batch exists only where syncfs does: Linux and Android.

import (
	"bytes"
	"context"
	"crypto/sha256"
	"os"
	"sync"
	"testing"
	"time"

	"github.com/Medboy224/medXfer/pkg/protocol"
	"github.com/Medboy224/medXfer/pkg/store"
)

func skipWithoutBatch(t *testing.T) {
	t.Helper()
	root, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	if store.NewBatch(root) == nil {
		t.Skip("no batch on this system: syncfs is Linux's and Android's")
	}
}

// serveHolding serves offer on p, except item hold: its requests are read and never answered.
func serveHolding(t *testing.T, p *offerPair, offer protocol.Offer, contents [][]byte, hold int) {
	t.Helper()
	go func() {
		for {
			c, err := p.tl.Accept()
			if err != nil {
				return
			}
			go func() {
				defer c.Close()
				limits := protocol.Limits{
					protocol.TypeChunkRequest:  protocol.ChunkRequestLen,
					protocol.TypeDigestRequest: protocol.DigestRequestLen,
					protocol.TypeDone:          protocol.DoneLen,
				}
				for {
					h, pl, err := protocol.ReadFrame(c, limits, nil)
					if err != nil {
						return
					}
					if h.Type != protocol.TypeChunkRequest {
						continue // one-chunk items need no digest
					}
					item, index, _ := protocol.ParseChunkRequest(pl)
					if int(item) == hold || int(item) >= len(contents) {
						continue
					}
					data := contents[item]
					off := int(index) * int(offer.ChunkSize)
					chunk := data[off:min(off+int(offer.ChunkSize), len(data))]
					if _, err := c.Write(protocol.AppendChunkData(nil, item, index, sha256.Sum256(chunk), chunk)); err != nil {
						return
					}
				}
			}()
		}
	}()
	t.Cleanup(func() { p.tl.Close() })
}

// H-5: a batch flushed by its timer is still being flushed when the transfer is canceled. Run
// waits for it: the file gets its name and is reported done, before Run returns and closes
// the destination's root. Run returned at once; the flush went on after it, on a closed root.
func TestRunWaitsForTheBatchBeingFlushed(t *testing.T) {
	skipWithoutBatch(t)
	offer, _, contents := tree(t, []int{100, 3 * testChunk}) // one batched file, one held
	p := newOfferPair(t)
	offer.TransferID = p.id.String()
	serveHolding(t, p, offer, contents, 1)
	flushing, release := make(chan struct{}), make(chan struct{})
	var once sync.Once
	orig := batchFlush
	batchFlush = func(b *store.Batch) []error {
		once.Do(func() { close(flushing); <-release })
		return orig(b)
	}
	t.Cleanup(func() { batchFlush = orig })

	r := p.receiver(t.TempDir())
	ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
	defer cancel()
	done := make(chan []ItemResult, 1)
	go func() {
		res, _ := r.Run(ctx, p.addr, offer)
		done <- res
	}()
	select {
	case <-flushing: // the batch's timer fired: f0000.bin is being flushed
	case <-time.After(30 * time.Second):
		t.Fatal("no batch flushed")
	}
	cancel()
	select {
	case res := <-done:
		close(release)
		t.Fatalf("Run returned while a batch was being flushed: %+v", res)
	case <-time.After(300 * time.Millisecond):
	}
	close(release)
	res := <-done
	if res[0].State != ItemDone {
		t.Fatalf("the flushed file: %+v; want done", res[0])
	}
	if got, _ := os.ReadFile(res[0].SavedPath); !bytes.Equal(got, contents[0]) {
		t.Fatal("the flushed file differs")
	}
}
