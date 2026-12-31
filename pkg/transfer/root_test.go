package transfer

// Where the files of a transfer go (WP-4.7, STO-10, decisions D5 and D11 of the J4b plan): a
// single file goes to the destination itself; several files go to a root folder of their
// own, resolved once, never merged with what the user has.

import (
	"bytes"
	"context"
	"crypto/rand"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/Medboy224/medXfer/pkg/protocol"
	"github.com/Medboy224/medXfer/pkg/store"
)

// singleFile is the offer of one file, "f.bin", with no folder.
func singleFile(t *testing.T, size int) (protocol.Offer, []string, []byte) {
	t.Helper()
	data := make([]byte, size)
	_, _ = rand.Read(data)
	src := filepath.Join(t.TempDir(), "f.bin")
	if err := os.WriteFile(src, data, 0o644); err != nil {
		t.Fatal(err)
	}
	offer := protocol.Offer{Root: "f.bin", ChunkSize: testChunk, TotalBytes: int64(size),
		Items: []protocol.OfferItem{{Item: 0, Path: "f.bin", Size: int64(size)}}}
	return offer, []string{src}, data
}

func writeUserFile(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
}

func readFile(t *testing.T, path string) string {
	t.Helper()
	b, _ := os.ReadFile(path)
	return string(b)
}

// STO-10, #459: a folder sent to a destination whose Folders/ already has a folder of that
// name is received whole in "Folders/folder (1)"; the user's folder gets nothing and loses nothing.
func TestFolderGoesToAFreshRoot(t *testing.T) {
	offer, paths, contents := tree(t, []int{testChunk + 3, 10})
	out := t.TempDir()
	mine := filepath.Join(out, "Folders", "folder", "d0", "f0000.bin")
	writeUserFile(t, mine, "the user's own file")
	p := newOfferPair(t)
	p.serve(t, offer, paths)
	offer.TransferID = p.id.String()
	res := runOffer(t, p.receiver(out), p.addr, offer)
	for i, r := range res {
		want := filepath.Join(out, "Folders", "folder (1)", filepath.FromSlash(offer.Items[i].Path[len("folder/"):]))
		if r.State != ItemDone || r.SavedPath != want {
			t.Fatalf("item %d: %+v; want it in %s", i, r, want)
		}
		if got, _ := os.ReadFile(r.SavedPath); !bytes.Equal(got, contents[i]) {
			t.Fatalf("item %d differs", i)
		}
	}
	if got := readFile(t, mine); got != "the user's own file" {
		t.Fatalf("the user's file was changed: %q", got)
	}
	if entries, _ := os.ReadDir(filepath.Join(out, "Folders", "folder")); len(entries) != 1 {
		t.Fatalf("something was added to the user's folder: %v", entries)
	}
	if _, err := os.Stat(filepath.Join(out, "Folders", "folder (1)", store.MarkerName)); err == nil {
		t.Fatal("the marker stayed after a complete transfer")
	}
}

// D11: a transfer cut in "Folders/folder (1)" resumes in "Folders/folder (1)", not in a new
// "Folders/folder (2)": the marker of its root holds its key. The marker goes once every file is there.
func TestResumeFindsItsRootAgain(t *testing.T) {
	offer, paths, contents := tree(t, []int{8 * testChunk})
	out := t.TempDir()
	writeUserFile(t, filepath.Join(out, "Folders", "folder", "x.txt"), "the user's")
	p := newOfferPair(t)
	p.serve(t, offer, paths)
	offer.TransferID = p.id.String()
	first := p.receiver(out)
	first.Workers = 1
	v := newValve(3 * testChunk)
	first.dial = v.dial
	ctx, cancel := context.WithCancel(context.Background())
	go func() { <-v.reached; cancel() }()
	_, _ = first.Run(ctx, p.addr, offer)
	if _, err := os.Stat(filepath.Join(out, "Folders", "folder (1)", store.MarkerName)); err != nil {
		t.Fatalf("no marker in the root of a cut transfer: %v", err)
	}

	q := p.again(t)
	q.serve(t, offer, paths)
	offer.TransferID = q.id.String()
	res := runOffer(t, q.receiver(out), q.addr, offer)
	if want := filepath.Join(out, "Folders", "folder (1)", "d0", "f0000.bin"); res[0].State != ItemDone || res[0].SavedPath != want {
		t.Fatalf("resumed into %+v; want %s", res[0], want)
	}
	if _, err := os.Stat(filepath.Join(out, "Folders", "folder (2)")); err == nil {
		t.Fatal("the resume made a new root folder")
	}
	if got, _ := os.ReadFile(res[0].SavedPath); !bytes.Equal(got, contents[0]) {
		t.Fatal("the resumed file differs")
	}
	if _, err := os.Stat(filepath.Join(out, "Folders", "folder (1)", store.MarkerName)); err == nil {
		t.Fatal("the marker stayed after the transfer completed")
	}
}

// D5: "skip" with a folder already there refuses the whole offer: nothing is served, nothing
// is touched.
func TestSkipRefusesTheWholeFolder(t *testing.T) {
	offer, paths, contents := tree(t, []int{3*testChunk + 7, 10})
	p := newOfferPair(t)
	p.serve(t, offer, paths)
	out := t.TempDir()
	offer.TransferID = p.id.String()
	runOffer(t, p.receiver(out), p.addr, offer)

	q := newOfferPair(t)
	again := q.serve(t, offer, paths)
	offer.TransferID = q.id.String()
	r := q.receiver(out)
	r.Policy = store.PolicySkip
	for _, res := range runOffer(t, r, q.addr, offer) {
		if res.State != ItemSkipped {
			t.Fatalf("second run: %+v; want skipped", res)
		}
	}
	if served := again.Progress().Bytes; served != 0 {
		t.Fatalf("the sender served %d bytes for a refused offer", served)
	}
	checkFiles(t, out, offer, contents, nil)
	if _, err := os.Stat(filepath.Join(out, "Folders", "folder (1)")); err == nil {
		t.Fatal("a copy was made")
	}
}

// D5: for a folder, "overwrite" behaves as "rename": a folder of the user is never emptied.
func TestOverwriteNeverEmptiesAFolder(t *testing.T) {
	offer, paths, contents := tree(t, []int{10})
	out := t.TempDir()
	mine := filepath.Join(out, "Folders", "folder", "d0", "f0000.bin")
	writeUserFile(t, mine, "the user's own file")
	p := newOfferPair(t)
	p.serve(t, offer, paths)
	offer.TransferID = p.id.String()
	r := p.receiver(out)
	r.Policy = store.PolicyOverwrite
	res := runOffer(t, r, p.addr, offer)
	if res[0].State != ItemDone || res[0].SavedPath != filepath.Join(out, "Folders", "folder (1)", "d0", "f0000.bin") {
		t.Fatalf("result %+v", res[0])
	}
	if got := readFile(t, mine); got != "the user's own file" {
		t.Fatalf("the user's file was overwritten: %q", got)
	}
	if got, _ := os.ReadFile(res[0].SavedPath); !bytes.Equal(got, contents[0]) {
		t.Fatal("received file differs")
	}
}

// A single file goes to its category folder; a name taken by the user gives "f (1).bin".
func TestSingleFileNameTakenIsRenamed(t *testing.T) {
	offer, paths, data := singleFile(t, testChunk+3)
	out := t.TempDir()
	mine := filepath.Join(out, "Other", "f.bin")
	writeUserFile(t, mine, "the user's own file")
	p := newOfferPair(t)
	p.serve(t, offer, paths)
	offer.TransferID = p.id.String()
	res := runOffer(t, p.receiver(out), p.addr, offer)
	if res[0].State != ItemDone || res[0].SavedPath != filepath.Join(out, "Other", "f (1).bin") {
		t.Fatalf("result %+v", res[0])
	}
	if got := readFile(t, mine); got != "the user's own file" {
		t.Fatalf("the user's file was changed: %q", got)
	}
	if got, _ := os.ReadFile(res[0].SavedPath); !bytes.Equal(got, data) {
		t.Fatal("received file differs")
	}
}

// #75: with the overwrite policy, the user's file under the offered name stays whole until a
// verified chunk replaces it; a transfer that brings nothing leaves it as it was.
func TestOverwriteKeepsTheFileUntilDataArrives(t *testing.T) {
	offer, paths, data := singleFile(t, 2*testChunk+5)
	out := t.TempDir()
	mine := filepath.Join(out, "Other", "f.bin")
	writeUserFile(t, mine, "the user's own file, to be replaced only by real data")

	silent := newOfferPair(t)
	offer.TransferID = silent.id.String()
	r := silent.receiver(out)
	r.Policy = store.PolicyOverwrite
	ctx, cancel := context.WithTimeout(context.Background(), 500*time.Millisecond)
	_, _ = r.Run(ctx, silent.addr, offer)
	cancel()
	if got := readFile(t, mine); got != "the user's own file, to be replaced only by real data" {
		t.Fatalf("the user's file was changed by a transfer that brought nothing: %q", got)
	}

	p := newOfferPair(t)
	p.serve(t, offer, paths)
	offer.TransferID = p.id.String()
	r = p.receiver(out)
	r.Policy = store.PolicyOverwrite
	if res := runOffer(t, r, p.addr, offer); res[0].State != ItemDone || res[0].SavedPath != mine {
		t.Fatalf("run: %+v", res)
	}
	if got, _ := os.ReadFile(mine); !bytes.Equal(got, data) {
		t.Fatal("the file was not replaced")
	}
}

// #459, STO-10: a mixed offer puts flat files in their category and folders under Folders/.
func TestSeveralPathsGetARoot(t *testing.T) {
	offer, paths, contents := tree(t, []int{10, 20})
	offer.Items[0].Path, offer.Items[1].Path = "a.bin", "sub/b.bin"
	offer.Root = "medXfer 2026-10-13 10h42"
	p := newOfferPair(t)
	p.serve(t, offer, paths)
	out := t.TempDir()
	offer.TransferID = p.id.String()
	res := runOffer(t, p.receiver(out), p.addr, offer)
	want := []string{
		filepath.Join(out, "Other", "a.bin"),
		filepath.Join(out, "Folders", "sub", "b.bin"),
	}
	for i, full := range want {
		if res[i].SavedPath != full {
			t.Fatalf("item %d in %s; want %s", i, res[i].SavedPath, full)
		}
		if got, _ := os.ReadFile(full); !bytes.Equal(got, contents[i]) {
			t.Fatalf("item %d differs", i)
		}
	}
	if _, err := os.Stat(filepath.Join(out, offer.Root)); err == nil {
		t.Fatalf("timestamped root folder %q must not exist", offer.Root)
	}
}

// The speed counts what this session receives, not what a resume finds on disk: a resume used
// to show hundreds of MB/s in its first second (J4b exit tests).
func TestResumeIsNoSpeed(t *testing.T) {
	offer, paths, _ := singleFile(t, 8*testChunk)
	p := newOfferPair(t)
	p.serve(t, offer, paths)
	out := t.TempDir()
	offer.TransferID = p.id.String()
	first := p.receiver(out)
	first.Workers = 1
	v := newValve(4 * testChunk)
	first.dial = v.dial
	ctx, cancel := context.WithCancel(context.Background())
	go func() { <-v.reached; cancel() }()
	_, _ = first.Run(ctx, p.addr, offer)

	q := p.again(t)
	q.serve(t, offer, paths)
	offer.TransferID = q.id.String()
	second := q.receiver(out)
	second.Workers = 1
	stall := newValve(16 << 10) // the handshake goes through, no chunk does
	second.dial = stall.dial
	ev := &recorder{}
	second.Events = ev
	ctx2, cancel2 := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() { defer close(done); _, _ = second.Run(ctx2, q.addr, offer) }()
	defer func() { cancel2(); <-done }()

	deadline := time.Now().Add(10 * time.Second)
	for {
		ev.mu.Lock()
		var resumed []Progress
		for _, pr := range ev.progress {
			if pr.Bytes > 0 {
				resumed = append(resumed, pr)
			}
		}
		ev.mu.Unlock()
		for _, pr := range resumed {
			// The few KiB the valve lets through are real network bytes; the bytes found on
			// disk would show hundreds of MB/s.
			if pr.SpeedMBps > 1 {
				t.Fatalf("a resume that received almost nothing shows %.1f MB/s (%d bytes found on disk)", pr.SpeedMBps, pr.Bytes)
			}
		}
		if len(resumed) >= 3 {
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("the resumed bytes never showed in the progress: %d reports", len(resumed))
		}
		time.Sleep(50 * time.Millisecond)
	}
}

// #459, STO-10: flat files (single or multi-file) land directly in their English category
// folder without any timestamped "medXfer 2006-..." folder; whole folders land under Folders/.
func TestCategoryFoldersReceive(t *testing.T) {
	names := []string{"a.jpg", "clip.mp4", "song.mp3", "app.apk", "report.pdf", "archive.zip"}
	wantDirs := []string{"Images", "Videos", "Audio", "Apps", "Documents", "Other"}
	src := t.TempDir()
	var paths []string
	var items []protocol.OfferItem
	var total int64
	for i, n := range names {
		p := filepath.Join(src, n)
		data := []byte("payload-" + n)
		writeUserFile(t, p, string(data))
		paths = append(paths, p)
		items = append(items, protocol.OfferItem{Item: i, Path: n, Size: int64(len(data))})
		total += int64(len(data))
	}
	offer := protocol.Offer{
		Root:       "medXfer 2026-10-13 10h42",
		ChunkSize:  testChunk,
		TotalBytes: total,
		Items:      items,
	}
	p := newOfferPair(t)
	p.serve(t, offer, paths)
	out := t.TempDir()
	offer.TransferID = p.id.String()
	res := runOffer(t, p.receiver(out), p.addr, offer)
	if _, err := os.Stat(filepath.Join(out, offer.Root)); err == nil {
		t.Fatalf("timestamped root folder %q must not be created", offer.Root)
	}
	for i, n := range names {
		want := filepath.Join(out, wantDirs[i], n)
		if res[i].State != ItemDone || res[i].SavedPath != want {
			t.Fatalf("item %s saved at %+v; want %s", n, res[i], want)
		}
		if got := readFile(t, want); got != "payload-"+n {
			t.Fatalf("item %s content = %q", n, got)
		}
	}
}

// STO-11, #459: if a category name (Images or Folders) already exists as a regular file of the
// user, the transfer fails with PATH_CONFLICT and never deletes or overwrites the user's file.
func TestCategoryFolderConflictWithUserFile(t *testing.T) {
	t.Run("Images is a file", func(t *testing.T) {
		out := t.TempDir()
		blocker := filepath.Join(out, "Images")
		writeUserFile(t, blocker, "user file")
		src := filepath.Join(t.TempDir(), "photo.jpg")
		writeUserFile(t, src, "img")
		offer := protocol.Offer{
			Root: "photo.jpg", ChunkSize: testChunk, TotalBytes: 3,
			Items: []protocol.OfferItem{{Item: 0, Path: "photo.jpg", Size: 3}},
		}
		p := newOfferPair(t)
		p.serve(t, offer, []string{src})
		offer.TransferID = p.id.String()
		res := runOffer(t, p.receiver(out), p.addr, offer)
		if res[0].State != ItemFailed {
			t.Fatalf("expected failed item on Images file conflict, got %+v", res[0])
		}
		if got := readFile(t, blocker); got != "user file" {
			t.Fatalf("user file Images altered: %q", got)
		}
	})
	t.Run("Folders is a file", func(t *testing.T) {
		out := t.TempDir()
		blocker := filepath.Join(out, "Folders")
		writeUserFile(t, blocker, "user file")
		offer, paths, _ := tree(t, []int{10})
		p := newOfferPair(t)
		p.serve(t, offer, paths)
		offer.TransferID = p.id.String()
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		if _, err := p.receiver(out).Run(ctx, p.addr, offer); err == nil {
			t.Fatal("expected error when Folders is a regular file")
		}
		if got := readFile(t, blocker); got != "user file" {
			t.Fatalf("user file Folders altered: %q", got)
		}
	})
}

// STO-09, #459: flat multi-file collisions reserve distinct candidate names even when an offer
// includes both "a.jpg" (colliding with existing "Images/a.jpg") and "a (1).jpg".
func TestFlatMultiFileRenameCollisionReservation(t *testing.T) {
	out := t.TempDir()
	existing := filepath.Join(out, "Images", "a.jpg")
	writeUserFile(t, existing, "original")
	src := t.TempDir()
	p0, p1 := filepath.Join(src, "a.jpg"), filepath.Join(src, "a (1).jpg")
	writeUserFile(t, p0, "first-new")
	writeUserFile(t, p1, "second-new")
	offer := protocol.Offer{
		Root: "medXfer 2026-10-13 10h42", ChunkSize: testChunk, TotalBytes: int64(len("first-new") + len("second-new")),
		Items: []protocol.OfferItem{
			{Item: 0, Path: "a.jpg", Size: int64(len("first-new"))},
			{Item: 1, Path: "a (1).jpg", Size: int64(len("second-new"))},
		},
	}
	p := newOfferPair(t)
	p.serve(t, offer, []string{p0, p1})
	offer.TransferID = p.id.String()
	res := runOffer(t, p.receiver(out), p.addr, offer)
	if res[0].State != ItemDone || res[1].State != ItemDone || res[0].SavedPath == res[1].SavedPath {
		t.Fatalf("expected two distinct completed files, got %+v", res)
	}
	if got := readFile(t, existing); got != "original" {
		t.Fatalf("existing user file altered: %q", got)
	}
	if readFile(t, res[0].SavedPath) != "first-new" || readFile(t, res[1].SavedPath) != "second-new" {
		t.Fatalf("received contents mismatch: %q / %q", readFile(t, res[0].SavedPath), readFile(t, res[1].SavedPath))
	}
}

// STO-10, #459: two folders in one offer ("Photos/" and "Photos (1)/") never resolve to the
// same directory when "Folders/Photos" already exists on disk.
func TestTwoFoldersInSameOfferDoNotCollideOnResolvedRoot(t *testing.T) {
	out := t.TempDir()
	writeUserFile(t, filepath.Join(out, "Folders", "Photos", "keep.txt"), "user-data")
	src := t.TempDir()
	p0, p1 := filepath.Join(src, "a.txt"), filepath.Join(src, "b.txt")
	writeUserFile(t, p0, "from-photos")
	writeUserFile(t, p1, "from-photos-1")
	offer := protocol.Offer{
		Root: "medXfer 2026-10-13 10h42", ChunkSize: testChunk, TotalBytes: int64(len("from-photos") + len("from-photos-1")),
		Items: []protocol.OfferItem{
			{Item: 0, Path: "Photos/a.txt", Size: int64(len("from-photos"))},
			{Item: 1, Path: "Photos (1)/b.txt", Size: int64(len("from-photos-1"))},
		},
	}
	p := newOfferPair(t)
	p.serve(t, offer, []string{p0, p1})
	offer.TransferID = p.id.String()
	res := runOffer(t, p.receiver(out), p.addr, offer)
	want0 := filepath.Join(out, "Folders", "Photos (1)", "a.txt")
	want1 := filepath.Join(out, "Folders", "Photos (1) (1)", "b.txt")
	if res[0].State != ItemDone || res[0].SavedPath != want0 || res[1].State != ItemDone || res[1].SavedPath != want1 {
		t.Fatalf("resolved paths = %+v; want %s and %s", res, want0, want1)
	}
	if got := readFile(t, filepath.Join(out, "Folders", "Photos", "keep.txt")); got != "user-data" {
		t.Fatalf("existing user folder altered: %q", got)
	}
	if readFile(t, want0) != "from-photos" || readFile(t, want1) != "from-photos-1" {
		t.Fatalf("folder contents mismatch")
	}
}
