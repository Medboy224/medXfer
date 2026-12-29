package transfer

// CR-05 (audit of 29 November, lot S): the names the receiver keeps for itself (a partial
// file, its journal, the temporary name of a root folder) are derived from what the sender
// knows. A sender must not use them to make the receiver change or remove a file it did not
// create in this transfer (STO-09).

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"hash/crc32"
	"os"
	"path/filepath"
	"testing"

	"github.com/Medboy224/medXfer/pkg/protocol"
	"github.com/Medboy224/medXfer/pkg/store"
)

// single writes data to a fresh folder and returns the offer of that one file, sent as name.
func single(t *testing.T, name string, data []byte) (protocol.Offer, []string) {
	t.Helper()
	full := filepath.Join(t.TempDir(), "source")
	if err := os.WriteFile(full, data, 0o644); err != nil {
		t.Fatal(err)
	}
	offer := protocol.Offer{ChunkSize: testChunk, TotalBytes: int64(len(data))}
	offer.Items = []protocol.OfferItem{{Item: 0, Path: name, Size: int64(len(data))}}
	return offer, []string{full}
}

// knownKey is a key as a sender computes it from what it knows: SHA-256 of label, its own key,
// a name and two numbers, laid out as the receiver's keys (store.keyOf). A receiver whose keys
// depend on nothing else (CR-05) reads it as its own.
func knownKey(label string, sender [32]byte, name string, a, b int64) [32]byte {
	h := sha256.New()
	h.Write([]byte(label))
	h.Write(sender[:])
	h.Write(binary.BigEndian.AppendUint64(nil, uint64(len(name))))
	h.Write([]byte(name))
	h.Write(binary.BigEndian.AppendUint64(nil, uint64(a)))
	h.Write(binary.BigEndian.AppendUint64(nil, uint64(b)))
	return [32]byte(h.Sum(nil))
}

// forgedJournal is a journal header (bible §9.3) for item it, from sender, with the resume key
// that sender can compute.
func forgedJournal(sender [32]byte, it protocol.OfferItem, chunk uint32) []byte {
	key := knownKey("medxfer-v1-resume", sender, it.Path, it.Size, it.MTime)
	b := make([]byte, 57)
	copy(b[0:4], "MXST")
	b[4] = 1
	copy(b[5:37], key[:])
	binary.BigEndian.PutUint64(b[37:45], uint64(it.Size))
	binary.BigEndian.PutUint32(b[45:49], chunk)
	binary.BigEndian.PutUint32(b[49:53], uint32((it.Size+int64(chunk)-1)/int64(chunk)))
	binary.BigEndian.PutUint32(b[53:57], crc32.ChecksumIEEE(b[:53]))
	return b
}

// A sender sends "target.part.state", a journal of its making, then "target". The receive
// folder holds "target.part", which another program is writing (a browser's download): the
// receiver must neither write into it, nor rename it, nor remove it when the digest does not
// match (Discard).
func TestSenderCannotForgeAResumeJournal(t *testing.T) {
	for _, wrongDigest := range []bool{false, true} {
		t.Run(fmt.Sprintf("wrong digest %v", wrongDigest), func(t *testing.T) {
			out := t.TempDir()
			theirs := []byte("another program's download, in progress")
			foreign := filepath.Join(out, "Other", "target"+store.PartSuffix)
			if err := os.MkdirAll(filepath.Dir(foreign), 0o755); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(foreign, theirs, 0o644); err != nil {
				t.Fatal(err)
			}
			data := make([]byte, 3*testChunk)
			_, _ = rand.Read(data)
			target, targetPaths := single(t, "target", data)

			p := newOfferPair(t)
			journal, journalPaths := single(t, "target"+store.JournalSuffix, forgedJournal(p.device.Fingerprint, target.Items[0], testChunk))
			p.serve(t, journal, journalPaths)
			journal.TransferID = p.id.String()
			if res := runOffer(t, p.receiver(out), p.addr, journal); res[0].State != ItemDone {
				t.Fatalf("the journal was not received: %+v", res[0])
			}

			q := p.again(t)
			target.TransferID = q.id.String()
			if wrongDigest {
				serveWrongDigest(t, q, target, [][]byte{data})
			} else {
				q.serve(t, target, targetPaths)
			}
			res := runOffer(t, q.receiver(out), q.addr, target)
			if got, err := os.ReadFile(foreign); err != nil || !bytes.Equal(got, theirs) {
				t.Fatalf("the other program's partial file was taken (%v); the item: %+v", err, res[0])
			}
		})
	}
}

// A sender sends a file named as the temporary folder of a later transfer's root
// (".medxfer-" and 8 bytes of its key), then that transfer. The file, received earlier, is
// the user's: MarkRoot must not remove it as a leftover of its own.
func TestSenderCannotPlantATemporaryRootFolder(t *testing.T) {
	out := t.TempDir()
	folder, folderPaths, _ := tree(t, []int{testChunk, testChunk})
	p := newOfferPair(t)
	key := knownKey("medxfer-v1-root", p.device.Fingerprint, "Folders/folder", int64(len(folder.Items)), folder.TotalBytes)
	name := ".medxfer-" + hex.EncodeToString(key[:8])
	kept := []byte("received earlier: the user's file")
	planted, plantedPaths := single(t, name, kept)
	p.serve(t, planted, plantedPaths)
	planted.TransferID = p.id.String()
	if res := runOffer(t, p.receiver(out), p.addr, planted); res[0].State != ItemDone {
		t.Fatalf("the file was not received: %+v", res[0])
	}
	// Also place a user file directly under Folders/ with the forged temporary name.
	inFolders := filepath.Join(out, "Folders", name)
	writeUserFile(t, inFolders, string(kept))

	q := p.again(t)
	q.serve(t, folder, folderPaths)
	folder.TransferID = q.id.String()
	res := runOffer(t, q.receiver(out), q.addr, folder)
	if got, err := os.ReadFile(filepath.Join(out, "Other", name)); err != nil || !bytes.Equal(got, kept) {
		t.Fatalf("%s, received earlier, was removed or changed (%v); the items: %+v", name, err, res)
	}
	if got, err := os.ReadFile(inFolders); err != nil || !bytes.Equal(got, kept) {
		t.Fatalf("Folders/%s was removed or changed (%v)", name, err)
	}
}

// ID-07: a receiver that writes uses its device's local key, or does nothing. Keys a sender
// could compute are never used.
func TestReceiverWithoutItsDeviceDoesNothing(t *testing.T) {
	offer, _ := single(t, "f.bin", []byte("data"))
	id, _ := NewID()
	offer.TransferID = id.String()
	out := t.TempDir()
	r := NewReceiver(out, nil)
	if _, err := r.CheckSpace(offer); !errors.Is(err, errNoDevice) {
		t.Fatalf("CheckSpace = %v, want errNoDevice", err)
	}
	if _, err := r.Run(context.Background(), "127.0.0.1:1", offer); !errors.Is(err, errNoDevice) {
		t.Fatalf("Run = %v, want errNoDevice", err)
	}
	if entries, _ := os.ReadDir(out); len(entries) != 0 {
		t.Fatalf("the receive folder is not empty: %v", entries)
	}
}
