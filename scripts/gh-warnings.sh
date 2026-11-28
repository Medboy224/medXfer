#!/usr/bin/env bash
# Turns the "file:line[:col]: message" lines of a tool (staticcheck, bibletrace) into GitHub
# warnings, shown on the pull request; other lines pass through. Warnings only, not errors:
# these tools do not block yet (decision R7 of the review plan).
#   staticcheck ./... | bash scripts/gh-warnings.sh staticcheck
set -euo pipefail
title=${1:?usage: gh-warnings.sh TITLE}
# % is escaped first, in its own sed: a substitution there would make "t" skip the second form.
sed 's/%/%25/g' | sed -E \
	-e "s/^([^: ]+):([0-9]+):([0-9]+): (.*)$/::warning file=\\1,line=\\2,col=\\3,title=$title::\\4/" \
	-e 't' \
	-e "s/^([^: ]+):([0-9]+): (.*)$/::warning file=\\1,line=\\2,title=$title::\\3/"
