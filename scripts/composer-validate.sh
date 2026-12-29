#!/usr/bin/env bash
# Run `composer validate --strict`, allowing only Composer's warning about
# inline aliases.
#
# An inline alias such as "masterminds/html5": "2.13.1 as 2.12.0" installs a
# security fix past a Drupal core pin (docs/dependency-overrides.md). Composer
# requires the alias source to be an exact version, and --strict turns the
# exact-version warning into a failure. This wrapper accepts that one warning,
# and only for constraints of the form "<version> as <version>". Any error,
# any other warning, or a stale lock file still fails.
#
# Usage: scripts/composer-validate.sh [extra composer validate args]
# COMPOSER_BIN overrides the composer binary (used by the tests).
set -euo pipefail

composer_bin="${COMPOSER_BIN:-composer}"

status=0
output="$("$composer_bin" validate --strict "$@" 2>&1)" || status=$?
printf '%s\n' "$output"

if [ "$status" -eq 0 ]; then
  exit 0
fi

# Composer prints "is valid, but with a few warnings" only when there are no
# errors. Every warning or error is a line that begins with "- ".
if ! grep -q 'is valid, but with a few warnings' <<< "$output"; then
  exit "$status"
fi
if grep -q '^# .*[Ee]rrors' <<< "$output"; then
  exit "$status"
fi
issues="$(printf '%s\n' "$output" | grep '^- ' || true)"
if [ -z "$issues" ]; then
  exit "$status"
fi
other="$(printf '%s\n' "$issues" \
  | grep -vE '^- require(-dev)?\.[^ ]+ : exact version constraints \([^ ()]+ as [^ ()]+\) should be avoided' \
  || true)"
if [ -n "$other" ]; then
  exit "$status"
fi

echo "composer-validate: only inline-alias warnings found; see docs/dependency-overrides.md." >&2
exit 0
