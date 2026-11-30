package transfer

import (
	"bytes"
	"fmt"
	"math"
	"path/filepath"
	"runtime"
	"testing"

	"github.com/Medboy224/medXfer/pkg/protocol"
)

// STO-07, STO-08: the space an offer needs is counted before it is accepted without the
// memory of its chunks. newRun took 33 bytes a chunk: 138 MB for an item of 2^22 chunks,
// about 5.5 GB for ten of 2^24, from a peer before anyone said yes (C-2, #368).
func TestCheckSpaceTakesNoMemoryPerChunk(t *testing.T) {
	size := int64(1<<22) * protocol.MinChunkSize
	offer := protocol.Offer{TransferID: "t", ChunkSize: protocol.MinChunkSize, TotalBytes: size,
		Items: []protocol.OfferItem{{Item: 0, Path: "big.bin", Size: size}}}
	r := &Receiver{OutDir: t.TempDir(), Device: newID(t)}
	var before, after runtime.MemStats
	runtime.GC()
	runtime.ReadMemStats(&before)
	if _, err := r.CheckSpace(offer); err != nil {
		t.Fatal(err)
	}
	runtime.ReadMemStats(&after)
	if got := after.TotalAlloc - before.TotalAlloc; got > 16<<20 {
		t.Fatalf("CheckSpace allocated %d MiB for an offer not yet accepted", got>>20)
	}
}

// STO-07: an offer whose size nears the int64 limit does not wrap the space it needs around
// to a negative number, which any disk would hold (#368).
func TestCheckSpaceDoesNotWrap(t *testing.T) {
	const per = int64(protocol.MaxItemChunks) * protocol.MaxChunkSize // the most an item may have
	offer := protocol.Offer{TransferID: "t", ChunkSize: protocol.MaxChunkSize}
	for i := 0; i < int(math.MaxInt64/per); i++ {
		offer.Items = append(offer.Items, protocol.OfferItem{Item: i, Path: fmt.Sprintf("f%05d", i), Size: per})
		offer.TotalBytes += per
	}
	r := &Receiver{OutDir: filepath.Join(t.TempDir(), "absent"), Device: newID(t)} // nothing there yet
	s, err := r.CheckSpace(offer)
	if err != nil {
		t.Fatal(err)
	}
	if s.Need < offer.TotalBytes {
		t.Fatalf("need %d bytes for an offer of %d", s.Need, offer.TotalBytes)
	}
}

// An item number of 2^31 or more, sent by the receiver, is no such chunk. On 32 bits, int of
// it was negative and passed the bound, then the index panicked the whole process: a paired
// receiver made the TECNO's app fall (H-1, #368). GOARCH=386 runs it in the CI.
func TestSenderRefusesAnItemPastInt32(t *testing.T) {
	offer, paths, _ := singleFile(t, 1000)
	s, err := NewSender(offer, paths)
	if err != nil {
		t.Fatal(err)
	}
	data := make([]byte, offer.ChunkSize)
	const item = 1 << 31
	if got, want := s.chunk(nil, data, item, 0), protocol.AppendChunkError(nil, item, 0, protocol.ChunkErrNoSuchChunk); !bytes.Equal(got, want) {
		t.Errorf("chunk of item %d: %x, want no such chunk", uint32(item), got)
	}
	if got, want := s.digest(nil, data, item), protocol.AppendChunkError(nil, item, protocol.DigestIndex, protocol.ChunkErrNoSuchChunk); !bytes.Equal(got, want) {
		t.Errorf("digest of item %d: %x, want no such chunk", uint32(item), got)
	}
}
