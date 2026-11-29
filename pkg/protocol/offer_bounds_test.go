package protocol

import (
	"errors"
	"fmt"
	"math"
	"strings"
	"testing"
)

// LIM-05: an item has at most 2^24 chunks. Counted in uint32, 2^50 bytes made 0 chunks and
// 2^50 + 1 made 1, so such items passed (H-2, #368).
func TestItemOfTooManyChunksIsRefused(t *testing.T) {
	limit := int64(MaxItemChunks) * MinChunkSize
	for _, size := range []int64{limit + 1, 1 << 50, 1<<50 + 1, math.MaxInt64 - 1, math.MaxInt64} {
		o := Offer{ChunkSize: MinChunkSize, TotalBytes: size, Items: []OfferItem{{Item: 0, Path: "big.bin", Size: size}}}
		if err := o.Validate(); !errors.Is(err, ErrBadOffer) {
			t.Errorf("an item of %d bytes: %v, want ErrBadOffer", size, err)
		}
	}
	o := Offer{ChunkSize: MinChunkSize, TotalBytes: limit, Items: []OfferItem{{Item: 0, Path: "big.bin", Size: limit}}}
	if err := o.Validate(); err != nil {
		t.Errorf("an item of exactly %d chunks: %v", MaxItemChunks, err)
	}
	if got := Chunks(limit, MinChunkSize); got != MaxItemChunks {
		t.Errorf("Chunks(%d) = %d, want %d", limit, got, MaxItemChunks)
	}
}

// LIM-05, LIM-06: a paged offer is checked as its pages arrive. A path too long or a negative
// size is refused on its page, and so is the page that takes the manifest past its limit:
// Validate, after the last page, came after up to 100,000 frames of 1 MiB (C-3, #368).
func TestPagedOfferIsBoundedAsItArrives(t *testing.T) {
	newHead := func() *Offer {
		o := &Offer{ChunkSize: MinChunkSize, Count: MaxOfferItems, Items: []OfferItem{{Item: 0, Path: "a", Size: 1}}}
		if err := o.CheckHead(); err != nil {
			t.Fatal(err)
		}
		return o
	}
	for name, it := range map[string]OfferItem{
		"a path too long": {Item: 1, Path: strings.Repeat("x", maxPathBytes+1), Size: 1},
		"an empty path":   {Item: 1, Path: "", Size: 1},
		"a negative size": {Item: 1, Path: "b", Size: -1},
	} {
		if err := newHead().AddPage([]OfferItem{it}); !errors.Is(err, ErrBadOffer) {
			t.Errorf("%s: %v, want ErrBadOffer", name, err)
		}
	}
	long := Offer{ChunkSize: MinChunkSize, Count: 2, Items: []OfferItem{{Item: 0, Path: strings.Repeat("x", maxPathBytes+1), Size: 1}}}
	if err := long.CheckHead(); !errors.Is(err, ErrBadOffer) {
		t.Errorf("a path too long in the first frame: %v, want ErrBadOffer", err)
	}

	o := newHead()
	stem := strings.Repeat("y", maxPathBytes-8)
	var err error
	for i := 1; i < MaxOfferItems && err == nil; i++ {
		err = o.AddPage([]OfferItem{{Item: i, Path: fmt.Sprintf("%s%07d", stem, i), Size: 1}})
	}
	perItem := len(stem) + 7 + 64 // as Validate counts it
	// The head's item, the items that fit, and the one refused, which its page carried.
	if !errors.Is(err, ErrBadOffer) || len(o.Items) > MaxManifestBytes/perItem+2 {
		t.Fatalf("%d items of %d bytes accepted (%v); the manifest is limited to %d bytes", len(o.Items), perItem, err, MaxManifestBytes)
	}
}
