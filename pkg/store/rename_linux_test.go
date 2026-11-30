package store

import (
	"errors"
	"testing"

	"golang.org/x/sys/unix"
)

// M-13 (audit of 29 November): a file system without RENAME_NOREPLACE may answer EOPNOTSUPP
// (some FUSE file systems), not only EINVAL or ENOSYS. The rename then checks the name, and
// renames: the received file gets its name, and a file of the user is still never replaced.
func TestRenameFallsBackWithoutNoReplace(t *testing.T) {
	saved := renameat2
	t.Cleanup(func() { renameat2 = saved })
	for _, errno := range []unix.Errno{unix.EINVAL, unix.ENOSYS, unix.EOPNOTSUPP} {
		renameat2 = func(int, string, int, string, uint) error { return errno }
		root, dir := openRoot(t)
		write(t, dir, "a.part", "received")
		if err := rename(root, "a.part", "a", false); err != nil || !exists(dir, "a") {
			t.Fatalf("%v: rename = %v; want the received file renamed", errno, err)
		}
		write(t, dir, "b.part", "received")
		write(t, dir, "b", "the user's")
		if err := rename(root, "b.part", "b", false); !errors.Is(err, ErrExists) {
			t.Fatalf("%v: rename over the user's file = %v; want ErrExists", errno, err)
		}
	}
}
