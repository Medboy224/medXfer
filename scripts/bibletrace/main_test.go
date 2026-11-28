package main

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func write(t *testing.T, root, path, content string) {
	t.Helper()
	path = filepath.Join(root, path)
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestBibleTrace(t *testing.T) {
	root := t.TempDir()
	write(t, root, "bible.md", strings.Join([]string{
		"# Bible",
		"| ID | Exigence | Statut |",
		"|---|---|---|",
		"| `STO-12` | Named by a test. | ✅ |",
		"| `STO-13` | Its row names a test that exists. | ✅ ; `TestRootHolds` |",
		"| `STO-14` | Nothing cites it. | ✅ |",
		"| `XFER-05a` | Names a test that is gone. | ✅ ; `TestGone`, `TestRootHolds` |",
		"| `DEV-03` | Measured later: nothing to say. | 📏 WP-8.4 |",
		"| `DEV-04` | A pipe in a cell: `a \\| b`. | ✅ |",
		"| `LIM-02` | No status column | 5 s |",
		"| `CHAN-01` | A \"Raison / statut\" column. | Its reason. ✅ |",
		"| `DEV-10` | Checked by a script of the CI. | ✅ |",
		"| `API-05` | Checked by a C test program. | ✅ |",
		"| `API-06` | Named by a file that is not a test. | ✅ |",
	}, "\n"))
	write(t, root, "pkg/store/store_test.go", "package store\n\n// STO-12\nfunc TestRootHolds(t *testing.T) {}\n")
	write(t, root, "app/test/dev_test.dart", "// DEV-04: the stages are shown\n")
	write(t, root, "scripts/check-prod-binary.sh", "# DEV-10\n")
	write(t, root, "cmd/libmedxfer/testdata/smoke.c", "/* API-05 */\n")
	write(t, root, "pkg/core/core.go", "// API-06, CHAN-01\n")
	write(t, root, ".claude/worktrees/r4/x_test.go", "// STO-14\nfunc TestGone(t *testing.T) {}\n") // another worktree: not this tree

	var out, summary bytes.Buffer
	n, err := run(&out, &summary, root, "bible.md")
	if err != nil {
		t.Fatal(err)
	}
	want := "bible.md:6: STO-14 is marked ✅, but no test names it and its row names no existing test\n" +
		"bible.md:7: XFER-05a names TestGone, which no test defines\n" +
		"bible.md:11: CHAN-01 is marked ✅, but no test names it and its row names no existing test\n" +
		"bible.md:14: API-06 is marked ✅, but no test names it and its row names no existing test\n"
	if n != 4 || out.String() != want {
		t.Errorf("%d findings:\n%s\nwant:\n%s", n, out.String(), want)
	}
	if got := summary.String(); got != "bibletrace: 11 requirements, 9 marked done; 4 findings\n" {
		t.Errorf("summary %q", got)
	}
}
