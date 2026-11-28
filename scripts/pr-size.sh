#!/usr/bin/env bash
# The lines a pull request changes, without tests and golden files: a PR stays under 600
# (roadmap §5). Prints the count; past the limit, a GitHub warning (lot Revue R-6).
#   bash scripts/pr-size.sh BASE [HEAD]      for example: bash scripts/pr-size.sh origin/main
set -euo pipefail
base=${1:?usage: pr-size.sh BASE [HEAD]}
head=${2:-HEAD}
limit=${PR_SIZE_LIMIT:-600}

n=$(git diff --numstat -M "$base...$head" | awk -F'\t' '
	$1 == "-" { next }                                   # a binary file
	{
		path = $3                                        # a rename: "a/{old => new}.go" or "old => new"
		if (path ~ / => /) { gsub(/\{[^}]* => /, "", path); gsub(/\}/, "", path); sub(/^.* => /, "", path) }
	}
	path ~ /_test\.(go|dart)$/ { next }                  # tests
	path ~ /(^|\/)testdata\// { next }                   # golden files and scenarios
	path ~ /^app\/(test|integration_test)\// { next }    # the app tests and their helpers
	{ n += $1 + $2 }
	END { print n + 0 }')

echo "$n lines changed without tests and golden files (limit $limit)"
if [ "$n" -gt "$limit" ]; then
	echo "::warning title=Taille de la PR::$n lignes modifiées hors tests et golden, plus que les $limit de la feuille de route (§5) : découper le lot."
fi
