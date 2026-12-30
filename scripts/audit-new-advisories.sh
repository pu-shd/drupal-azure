#!/usr/bin/env bash
# Fail a pull request only on security advisories it introduces.
#
# Pull Request Validation used to run `composer audit --locked`, which fails on
# ANY advisory. Once main has an advisory that cannot be fixed yet (on
# 2026-12-28 Drupal core pinned a vulnerable masterminds/html5), every pull
# request failed, including the security pull request that fixed the other
# advisories. The Daily Security Audit is what tracks advisories on main: it
# fails, files an issue and proposes a fix. This gate answers the pull
# request's own question: does this change make things worse?
#
# It audits this checkout's composer.lock and the base ref's, then:
#   - fails (exit 1) if this lock has an advisory the base does not;
#   - warns about advisories inherited from the base, and lists those fixed.
#
# Usage: audit-new-advisories.sh [--base REF]    (default: origin/main)
#
# Run from the repository root. Read-only: it writes only a temp directory.
# COMPOSER_BIN overrides the composer executable (tests use a stub).
set -euo pipefail

base=origin/main
while [ $# -gt 0 ]; do
  case "$1" in
    --base) base="${2:?--base needs a ref}"; shift 2 ;;
    --base=*) base="${1#--base=}"; shift ;;
    -h|--help) sed -n '2,19p' "$0"; exit 0 ;;
    *) echo "audit-new-advisories.sh: unknown option $1" >&2; exit 2 ;;
  esac
done

composer_bin="${COMPOSER_BIN:-composer}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

mkdir "$tmp/base"
for f in composer.json composer.lock; do
  git show "$base:$f" >"$tmp/base/$f" 2>/dev/null || {
    echo "::error::audit-new-advisories.sh: cannot read $f at $base. Fetch it first, e.g. git fetch --depth=1 origin main." >&2
    exit 2
  }
done

# audit DIR OUT: one "package advisoryId<TAB>title" line per advisory, sorted.
# composer exits non-zero when it finds advisories, so its status says
# nothing; the JSON decides, and output that is not audit JSON fails.
audit() {
  local raw="$tmp/raw.json"
  "$composer_bin" audit --locked --format=json --abandoned=ignore --no-interaction \
    --working-dir="$1" >"$raw" 2>"$tmp/stderr" || true
  if ! jq -e 'has("advisories")' "$raw" >/dev/null 2>&1; then
    echo "::error::audit-new-advisories.sh: composer audit output for $1 is unreadable:" >&2
    head -c 2000 "$raw" "$tmp/stderr" >&2 || true
    exit 2
  fi
  jq -r '[.advisories[]?[]?] | .[] | "\(.packageName) \(.advisoryId)\t\(.title // "")"' "$raw" |
    LC_ALL=C sort -u >"$2"
}

audit "$tmp/base" "$tmp/base.txt"
audit "$PWD" "$tmp/head.txt"

ids() { cut -f1 "$1" | LC_ALL=C sort -u; }
ids "$tmp/base.txt" >"$tmp/base.ids"
ids "$tmp/head.txt" >"$tmp/head.ids"
LC_ALL=C comm -13 "$tmp/base.ids" "$tmp/head.ids" >"$tmp/new.ids"
LC_ALL=C comm -12 "$tmp/base.ids" "$tmp/head.ids" >"$tmp/kept.ids"
LC_ALL=C comm -23 "$tmp/base.ids" "$tmp/head.ids" >"$tmp/fixed.ids"

title() { awk -F'\t' -v id="$1" '$1 == id { print $2; exit }' "$tmp/head.txt"; }

if [ ! -s "$tmp/head.ids" ] && [ ! -s "$tmp/base.ids" ]; then
  echo "No security advisories in composer.lock or at $base."
  exit 0
fi

while IFS= read -r id; do
  echo "Fixed by this change: $id"
done <"$tmp/fixed.ids"

while IFS= read -r id; do
  echo "::warning::Inherited from $base, not introduced by this change: $id $(title "$id"). The Daily Security Audit tracks it."
done <"$tmp/kept.ids"

if [ -s "$tmp/new.ids" ]; then
  while IFS= read -r id; do
    echo "::error::Introduced by this change: $id $(title "$id")"
  done <"$tmp/new.ids"
  echo "$(wc -l <"$tmp/new.ids" | tr -d ' ') new security advisory(ies). Full report:"
  "$composer_bin" audit --locked --abandoned=report --no-interaction || true
  exit 1
fi

echo "No new security advisories: $(wc -l <"$tmp/kept.ids" | tr -d ' ') inherited from $base, $(wc -l <"$tmp/fixed.ids" | tr -d ' ') fixed."
