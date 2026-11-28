// Command bibletrace lists the requirements the bible marks ✅ that no test cites, and the tests
// the bible names that no longer exist (lot Revue R-6, decision R7). A requirement is cited
// when a test names its identifier (`// STO-12`), or when its row names a Go test that exists.
// Tests are the Go and Dart test files, the files of testdata folders, and the scripts/check-*
// and scripts/test-* the CI runs.
//
//	go run ./scripts/bibletrace [-bible docs/medxfer-bible-technique-v8.md] [-strict]
//
// Each finding is a line "file:line: text", as compilers print them; a summary goes to stderr.
// The exit code is 0, or 1 with -strict when something is found: warnings first (R7).
package main

import (
	"bufio"
	"flag"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
)

var (
	// A requirement row: | `STO-12` | text | ... | status |
	rowID = regexp.MustCompile("^\\| `([A-Z]+-[0-9]+[a-z]?)` \\|")
	// A test named in a row, and one defined in a Go test file.
	citedTest   = regexp.MustCompile(`\b(?:Test|Fuzz|Benchmark)[A-Z0-9_]\w*`)
	definedTest = regexp.MustCompile(`(?m)^func ((?:Test|Fuzz|Benchmark)\w*)\(`)
	anyID       = regexp.MustCompile(`\b[A-Z]+-[0-9]+[a-z]?\b`)
)

type requirement struct {
	id    string
	line  int
	done  bool     // its status starts with ✅
	tests []string // the tests its row names
}

// tests is what the test files of the repository say.
type tests struct {
	ids   map[string]bool // requirement identifiers they name
	funcs map[string]bool // Go tests they define
}

type finding struct {
	line int
	text string
}

func main() {
	bible := flag.String("bible", "docs/medxfer-bible-technique-v8.md", "the bible, relative to -root")
	root := flag.String("root", ".", "the repository")
	strict := flag.Bool("strict", false, "exit 1 when something is found")
	flag.Parse()
	n, err := run(os.Stdout, os.Stderr, *root, *bible)
	if err != nil {
		fmt.Fprintln(os.Stderr, "bibletrace:", err)
		os.Exit(2)
	}
	if *strict && n > 0 {
		os.Exit(1)
	}
}

// run writes the findings to out and a summary to summary, and returns how many it found.
func run(out, summary io.Writer, root, bible string) (int, error) {
	reqs, err := readBible(filepath.Join(root, bible))
	if err != nil {
		return 0, err
	}
	t, err := scanTests(root)
	if err != nil {
		return 0, err
	}
	found := check(reqs, t)
	for _, f := range found {
		fmt.Fprintf(out, "%s:%d: %s\n", filepath.ToSlash(bible), f.line, f.text)
	}
	done := 0
	for _, r := range reqs {
		if r.done {
			done++
		}
	}
	fmt.Fprintf(summary, "bibletrace: %d requirements, %d marked done; %d findings\n", len(reqs), done, len(found))
	return len(found), nil
}

func readBible(file string) ([]requirement, error) {
	f, err := os.Open(file)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	var reqs []requirement
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 0, 64*1024), 1<<20) // rows can be long
	for n := 1; sc.Scan(); n++ {
		line := sc.Text()
		m := rowID.FindStringSubmatch(line)
		if m == nil {
			continue
		}
		st := status(line) // "✅ ; TestX", or a "Raison / statut" cell: "… texte. ✅"
		r := requirement{id: m[1], line: n, done: strings.HasPrefix(st, "✅") || strings.HasSuffix(st, "✅")}
		seen := map[string]bool{}
		for _, name := range citedTest.FindAllString(line, -1) {
			if !seen[name] {
				seen[name] = true
				r.tests = append(r.tests, name)
			}
		}
		reqs = append(reqs, r)
	}
	return reqs, sc.Err()
}

// status is the last cell of a table row; an escaped pipe (\|) does not end a cell.
func status(row string) string {
	cells := strings.Split(strings.ReplaceAll(row, `\|`, "\x00"), "|")
	for i := len(cells) - 1; i >= 0; i-- {
		if c := strings.TrimSpace(cells[i]); c != "" {
			return c
		}
	}
	return ""
}

// isTest is whether a file, at its slash path relative to the repository, is a test.
func isTest(rel string) bool {
	name := path.Base(rel)
	switch {
	case strings.HasSuffix(name, "_test.go"), strings.HasSuffix(name, "_test.dart"):
		return true
	case strings.Contains("/"+rel, "/testdata/"):
		return true
	}
	return path.Dir(rel) == "scripts" && strings.HasSuffix(name, ".sh") &&
		(strings.HasPrefix(name, "check-") || strings.HasPrefix(name, "test-"))
}

// scanTests reads the tests, outside hidden folders (.git, the agents' worktrees) and build
// outputs.
func scanTests(root string) (tests, error) {
	t := tests{ids: map[string]bool{}, funcs: map[string]bool{}}
	err := filepath.WalkDir(root, func(file string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		name := d.Name()
		if d.IsDir() {
			if file != root && (strings.HasPrefix(name, ".") || name == "build" || name == "node_modules") {
				return filepath.SkipDir
			}
			return nil
		}
		rel, err := filepath.Rel(root, file)
		if err != nil || !isTest(filepath.ToSlash(rel)) {
			return err
		}
		data, err := os.ReadFile(file)
		if err != nil {
			return err
		}
		for _, id := range anyID.FindAllString(string(data), -1) {
			t.ids[id] = true
		}
		if strings.HasSuffix(name, ".go") {
			for _, m := range definedTest.FindAllStringSubmatch(string(data), -1) {
				t.funcs[m[1]] = true
			}
		}
		return nil
	})
	return t, err
}

func check(reqs []requirement, t tests) []finding {
	var found []finding
	for _, r := range reqs {
		cited := t.ids[r.id]
		var missing []string
		for _, name := range r.tests {
			if t.funcs[name] {
				cited = true
			} else {
				missing = append(missing, name)
			}
		}
		if len(missing) > 0 {
			sort.Strings(missing)
			found = append(found, finding{r.line, fmt.Sprintf("%s names %s, which no test defines", r.id, strings.Join(missing, ", "))})
		}
		if r.done && !cited {
			found = append(found, finding{r.line, fmt.Sprintf("%s is marked ✅, but no test names it and its row names no existing test", r.id)})
		}
	}
	return found
}
