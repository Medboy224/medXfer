package store

import (
	"errors"
	"os"
	"path/filepath"

	"golang.org/x/sys/unix"
)

// renameNoReplace renames from to to, in the same folder of root, unless a file is at to
// (ErrExists): renameat2 with RENAME_NOREPLACE, one call. errNoReplace where the file system
// does not support it.
var renameNoReplace = func(root *os.Root, from, to string) error {
	d, err := root.Open(filepath.Dir(to))
	if err != nil {
		return err
	}
	defer d.Close()
	fd := int(d.Fd())
	err = renameat2(fd, filepath.Base(from), fd, filepath.Base(to), unix.RENAME_NOREPLACE)
	switch {
	case errors.Is(err, unix.EEXIST):
		return ErrExists
	case errors.Is(err, unix.EINVAL), errors.Is(err, unix.ENOSYS), errors.Is(err, unix.EOPNOTSUPP): // M-13
		return errNoReplace
	}
	return err
}

// renameat2 is unix.Renameat2; tests replace it with a file system's answers.
var renameat2 = unix.Renameat2
