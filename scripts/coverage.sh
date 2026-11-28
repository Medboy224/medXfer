#!/usr/bin/env bash
# Runs the Go tests once with coverage, and prints the coverage of each package as a Markdown
# table, for the job summary of the CI (lot Revue R-6). The test output goes to stderr; a
# failing test makes the script fail.
#   bash scripts/coverage.sh >> "$GITHUB_STEP_SUMMARY"
set -euo pipefail
profile=$(mktemp)
trap 'rm -f "$profile"' EXIT
module=$(go list -m)

table=$(go test -coverprofile="$profile" ./... | tee /dev/stderr | awk -v module="$module" '
	/coverage: [0-9.]+%/ {
		pkg = ""
		for (i = 1; i <= NF; i++) if ($i == module || index($i, module "/") == 1) pkg = $i
		if (pkg == "") next
		sub("^" module "/?", "", pkg)
		match($0, /coverage: [0-9.]+%/)
		printf "| `%s` | %s %% |\n", (pkg == "" ? "." : pkg), substr($0, RSTART + 10, RLENGTH - 11)
	}' | sort)
total=$(go tool cover -func="$profile" | awk 'END { print $NF }')

echo "### Couverture des tests Go"
echo
echo "Total : **${total%\%} %**"
echo
echo "| Paquet | Couverture |"
echo "|---|---|"
echo "$table"
