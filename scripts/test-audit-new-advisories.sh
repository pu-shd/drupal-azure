#!/usr/bin/env bash
# Tests for scripts/audit-new-advisories.sh.
#
# The failure this guards against: one advisory on main that cannot be fixed
# yet (a Drupal core pin, say) failing the audit step of EVERY pull request,
# including the security pull request that fixes the rest. The PR gate must
# fail only on advisories the change introduces, and must still fail, not pass
# silently, when it cannot read the base or the audit output.
#
# A stub composer prints the audit JSON stored in each fixture lock, in the
# same shape `composer audit --format=json` uses: an object keyed by package
# when there are advisories, an empty array when there are none. The last
# case runs the real composer on this repository (uses Packagist).
# shellcheck disable=SC2015 # cond && ok || bad: ok and bad always return 0.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$REPO_ROOT/scripts/audit-new-advisories.sh"
TMP="$(mktemp -d)"
FINISHED=0
trap 'rm -rf "$TMP"; [ "$FINISHED" = 1 ] || { echo "FAIL: test did not finish" >&2; exit 1; }' EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); echo "ok   - $1"; }
bad() { fail=$((fail + 1)); echo "FAIL - $1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/    /'; return 0; }

# Stub: `composer audit ... --working-dir=DIR` prints DIR/composer.lock's
# _stub_audit (or _stub_raw verbatim) and exits 1 when it lists advisories,
# as composer does.
cat >"$TMP/composer" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
dir=.
for a in "$@"; do case "$a" in --working-dir=*) dir="${a#--working-dir=}" ;; esac; done
lock="$dir/composer.lock"
if jq -e 'has("_stub_raw")' "$lock" >/dev/null; then jq -r '._stub_raw' "$lock"; exit 1; fi
jq '._stub_audit' "$lock"
jq -e '._stub_audit.advisories | length == 0' "$lock" >/dev/null || exit 1
STUB
chmod +x "$TMP/composer"
export COMPOSER_BIN="$TMP/composer"

A='{"advisoryId":"PKSA-aaaa","packageName":"vendor/a","title":"A is bad"}'
B='{"advisoryId":"PKSA-bbbb","packageName":"vendor/b","title":"B is bad"}'
C='{"advisoryId":"PKSA-cccc","packageName":"vendor/c","title":"C is bad"}'
lock() { echo "{\"packages\":[],\"_stub_audit\":{\"advisories\":$1}}"; }
# Built here, not inline: nesting "{...}" inside "$(...)" inside "$(...)" loses
# the brace under bash 3.2 (macOS).
AB='{"vendor/a":['"$A"'],"vendor/b":['"$B"']}'
ONLY_A='{"vendor/a":['"$A"']}'
ONLY_B='{"vendor/b":['"$B"']}'
AC='{"vendor/a":['"$A"'],"vendor/c":['"$C"']}'

# repo NAME BASE_LOCK HEAD_LOCK: a git repo whose HEAD commit holds BASE_LOCK
# and whose working tree holds HEAD_LOCK.
repo() {
  local d="$TMP/$1"
  mkdir -p "$d"
  git -C "$d" init -q
  echo '{}' >"$d/composer.json"
  printf '%s\n' "$2" >"$d/composer.lock"
  git -C "$d" add composer.json composer.lock
  git -C "$d" -c user.name=t -c user.email=t@example.invalid commit -qm base
  printf '%s\n' "$3" >"$d/composer.lock"
  echo "$d"
}
run() { # dir, args...
  local d="$1"; shift
  set +e
  out=$(cd "$d" && "$SCRIPT" "$@" 2>&1)
  status=$?
  set -e
}

# 1. main has A and B; the change fixes A. B is inherited: pass, and say so.
d=$(repo partial "$(lock "$AB")" "$(lock "$ONLY_B")")
run "$d" --base HEAD
[ "$status" = 0 ] && ok "inherited advisory passes" || bad "inherited advisory passes (exit $status)" "$out"
grep -q '::warning::.*PKSA-bbbb' <<<"$out" && ok "inherited advisory is reported as a warning" || bad "inherited advisory is reported as a warning" "$out"
grep -q 'Fixed by this change: vendor/a PKSA-aaaa' <<<"$out" && ok "fixed advisory is listed" || bad "fixed advisory is listed" "$out"

# 2. main has A; the change adds C. C is new: fail, and name only C.
d=$(repo added "$(lock "$ONLY_A")" "$(lock "$AC")")
run "$d" --base HEAD
[ "$status" = 1 ] && ok "new advisory fails" || bad "new advisory fails (exit $status)" "$out"
grep -q '::error::.*vendor/c PKSA-cccc' <<<"$out" && ok "new advisory is named" || bad "new advisory is named" "$out"
grep -q '::error::.*PKSA-aaaa' <<<"$out" && bad "inherited advisory is not reported as new" "$out" || ok "inherited advisory is not reported as new"

# 3. Clean on both sides; composer prints "advisories": [] then.
d=$(repo clean "$(lock '[]')" "$(lock '[]')")
run "$d" --base HEAD
[ "$status" = 0 ] && grep -q 'No security advisories' <<<"$out" && ok "clean lock passes" || bad "clean lock passes (exit $status)" "$out"

# 4. A base that cannot be read fails rather than comparing against nothing.
run "$d" --base no-such-ref
[ "$status" -ne 0 ] && grep -q 'cannot read' <<<"$out" && ok "unreadable base fails" || bad "unreadable base fails (exit $status)" "$out"

# 5. Audit output that is not JSON fails rather than counting as clean.
d=$(repo garbage "$(lock '[]')" '{"packages":[],"_stub_raw":"Could not fetch advisories"}')
run "$d" --base HEAD
[ "$status" -ne 0 ] && grep -q 'unreadable' <<<"$out" && ok "unreadable audit fails" || bad "unreadable audit fails (exit $status)" "$out"

# 6. An unknown option fails.
run "$d" --bogus
[ "$status" -ne 0 ] && ok "unknown option fails" || bad "unknown option fails (exit $status)" "$out"

# 7. The real composer against this repository, compared with its own HEAD:
#    nothing can be new, and the real JSON shape must parse.
unset COMPOSER_BIN
run "$REPO_ROOT" --base HEAD
[ "$status" = 0 ] && ok "real composer on this repository" || bad "real composer on this repository (exit $status)" "$out"

echo "$pass passed, $fail failed"
FINISHED=1
[ "$fail" = 0 ]
