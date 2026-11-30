package store

import (
	"os"
	"strings"
	"testing"
	"time"
)

// holdCommits holds each background commit before it starts, until release is called.
func holdCommits(t *testing.T) (release func()) {
	t.Helper()
	hold := make(chan struct{})
	beforeCommit = func() { <-hold }
	t.Cleanup(func() { beforeCommit = func() {} })
	return func() { close(hold) }
}

// startCommit opens a one-chunk file of its transfer's own folder (Params.Owned), writes it,
// and starts its commit in the background, as the receiver's last write does.
func startCommit(t *testing.T, root *os.Root, noSync bool) *File {
	t.Helper()
	data, sums := content(t, 100)
	p := params(len(data))
	p.Owned, p.CommitBytes, p.NoSync = true, 1, noSync
	f, err := Open(root, "a.bin", p)
	if err != nil {
		t.Fatal(err)
	}
	if err := writeChunk(f, 0, data, sums[0]); err != nil {
		t.Fatal(err)
	}
	return f
}

// H-6 (audit of 29 November): a commit started in the background makes the journal of a file
// that had none. Until it ends, the file is not batchable: the batch would give the file its
// name, and the journal would appear next to it.
func TestBackgroundCommitKeepsAFileOutOfTheBatch(t *testing.T) {
	root, dir := openRoot(t)
	release := holdCommits(t)
	orig := openFile
	atJournal, journal := make(chan struct{}), make(chan struct{})
	openFile = func(root *os.Root, name string, flag int) (handle, error) {
		if strings.HasSuffix(name, JournalSuffix) && flag&os.O_CREATE != 0 {
			close(atJournal) // the commit synced the data, and makes the journal
			<-journal
		}
		return orig(root, name, flag)
	}
	t.Cleanup(func() { openFile = orig })

	f := startCommit(t, root, false)
	batchable := f.Batchable()
	release()
	<-atJournal
	if batchable {
		b := &Batch{root: root}
		if err := b.Add(f); err != nil {
			t.Fatal(err)
		}
		errs := b.Flush()
		close(journal)
		_ = f.Settle()
		if errs[0] != nil {
			t.Fatal(errs[0])
		}
	} else {
		close(journal)
		if err := f.Finalize(); err != nil {
			t.Fatal(err)
		}
	}
	if !exists(dir, "a.bin") || exists(dir, "a.bin"+JournalSuffix) || exists(dir, "a.bin"+PartSuffix) {
		t.Fatalf("batchable %v: the journal or the partial file is left next to the file", batchable)
	}
}

// H-6: Discard waits for a commit started in the background, which could make the journal
// once the partial file is gone. A commit that syncs fails on the closed file and makes
// nothing; without fsync (the bench's NoSync), it made the journal.
func TestDiscardWaitsForTheBackgroundCommit(t *testing.T) {
	root, dir := openRoot(t)
	release := holdCommits(t)
	f := startCommit(t, root, true)
	time.AfterFunc(20*time.Millisecond, release) // Discard, waiting, does not release it
	if err := f.Discard(); err != nil {
		t.Fatal(err)
	}
	_ = f.Settle()
	if exists(dir, "a.bin"+JournalSuffix) || exists(dir, "a.bin"+PartSuffix) {
		t.Fatal("Discard left the journal or the partial file")
	}
}
