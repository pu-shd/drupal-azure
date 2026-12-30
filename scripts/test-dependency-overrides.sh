#!/usr/bin/env bash
# Tests for scripts/dependency-overrides.php.
#
# The failure this guards against: an inline alias in composer.json (e.g.
# "masterminds/html5": "2.13.1 as 2.12.0", docs/dependency-overrides.md)
# staying in place after Drupal core stops needing it, because nothing says
# when it can go. The checker must call an override removable only when every
# locked package that requires the aliased package accepts its real version,
# and must fail, not report "nothing to do", on a lock it cannot read.
#
# Fixture locks only; composer/semver comes from this repository's vendor/,
# so run it after `composer install`.
# shellcheck disable=SC2015,SC2016 # cond && ok || bad: both always return 0; backticks in patterns are literal.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHECK=(php "$REPO_ROOT/scripts/dependency-overrides.php")
TMP="$(mktemp -d)"
FINISHED=0
trap 'rm -rf "$TMP"; [ "$FINISHED" = 1 ] || { echo "FAIL: test did not finish" >&2; exit 1; }' EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); echo "ok   - $1"; }
bad() { fail=$((fail + 1)); echo "FAIL - $1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/    /'; return 0; }
run() {
  set +e
  out=$("${CHECK[@]}" "$@" 2>&1)
  status=$?
  set -e
}

# fixture NAME CORE_CONSTRAINT: html5 2.13.1 aliased as 2.12.0, required by
# core-recommended with CORE_CONSTRAINT and by dom-crawler with ^2.6.
fixture() {
  cat >"$TMP/$1.lock" <<JSON
{"packages":[
  {"name":"masterminds/html5","version":"2.13.1"},
  {"name":"drupal/core-recommended","version":"11.5.1","require":{"masterminds/html5":"$2"}},
  {"name":"symfony/dom-crawler","version":"v7.4.28","require":{"masterminds/html5":"^2.6"}}
],"packages-dev":[],
"aliases":[{"package":"masterminds/html5","version":"2.13.1.0","alias":"2.12.0","alias_normalized":"2.12.0.0"}]}
JSON
}

fixture pinned '~2.12.0'
run --lock "$TMP/pinned.lock"
[ "$status" = 0 ] && ok "pinned: exits 0" || bad "pinned: exits 0 (exit $status)" "$out"
grep -q 'masterminds/html5 2.13.1 (as 2.12.0): still needed: drupal/core-recommended requires ~2.12.0' <<<"$out" \
  && ok "pinned: still needed, naming the pin" || bad "pinned: still needed, naming the pin" "$out"
grep -q 'dom-crawler' <<<"$out" && bad "pinned: only the blocking requirer is named" "$out" || ok "pinned: only the blocking requirer is named"
run --lock "$TMP/pinned.lock" --annotate
grep -q '::' <<<"$out" && bad "pinned: no annotation while still needed" "$out" || ok "pinned: no annotation while still needed"

fixture raised '~2.13.0'
run --lock "$TMP/raised.lock"
[ "$status" = 0 ] && grep -q 'masterminds/html5 2.13.1 (as 2.12.0): can be removed' <<<"$out" \
  && ok "raised: can be removed" || bad "raised: can be removed (exit $status)" "$out"
run --lock "$TMP/raised.lock" --annotate
grep -q '^::warning::.*masterminds/html5.*can be removed.*docs/dependency-overrides.md' <<<"$out" \
  && ok "raised: annotated as a warning pointing at the docs" || bad "raised: annotated as a warning pointing at the docs" "$out"
run --lock "$TMP/raised.lock" --format markdown
grep -q '^### Dependency overrides' <<<"$out" && grep -q '^- `masterminds/html5` 2.13.1 (as 2.12.0): \*\*can be removed\*\*' <<<"$out" \
  && ok "raised: markdown for the pull request body" || bad "raised: markdown for the pull request body" "$out"

cat >"$TMP/rootonly.lock" <<'JSON'
{"packages":[{"name":"vendor/x","version":"1.2.0"}],"packages-dev":[],
"aliases":[{"package":"vendor/x","version":"1.2.0.0","alias":"1.1.0","alias_normalized":"1.1.0.0"}]}
JSON
run --lock "$TMP/rootonly.lock"
grep -q 'vendor/x 1.2.0 (as 1.1.0): can be removed' <<<"$out" && ok "required by nothing else: can be removed" || bad "required by nothing else: can be removed" "$out"

echo '{"packages":[],"packages-dev":[],"aliases":[]}' >"$TMP/none.lock"
run --lock "$TMP/none.lock"
[ "$status" = 0 ] && grep -q 'No inline aliases' <<<"$out" && ok "no aliases" || bad "no aliases (exit $status)" "$out"

cat >"$TMP/missing.lock" <<'JSON'
{"packages":[],"packages-dev":[],
"aliases":[{"package":"vendor/gone","version":"1.0.0.0","alias":"0.9.0","alias_normalized":"0.9.0.0"}]}
JSON
run --lock "$TMP/missing.lock"
[ "$status" -ne 0 ] && ok "aliased package missing from the lock fails" || bad "aliased package missing from the lock fails (exit $status)" "$out"

echo 'not json' >"$TMP/bad.lock"
run --lock "$TMP/bad.lock"
[ "$status" -ne 0 ] && ok "unreadable lock fails" || bad "unreadable lock fails (exit $status)" "$out"
run --lock "$TMP/absent.lock"
[ "$status" -ne 0 ] && ok "missing lock fails" || bad "missing lock fails (exit $status)" "$out"
run --bogus
[ "$status" -ne 0 ] && ok "unknown option fails" || bad "unknown option fails (exit $status)" "$out"

# A runner's PHP can be older than the lock requires (thesis-system's ran 8.3
# against a lock needing 8.4). vendor/autoload.php then dies in Composer's
# platform check, so the checker must load composer/semver on its own.
mkdir -p "$TMP/vendor/composer"
ln -s "$REPO_ROOT/vendor/composer/semver" "$TMP/vendor/composer/semver"
echo '<?php throw new RuntimeException("platform check failed");' >"$TMP/vendor/autoload.php"
run --lock "$TMP/pinned.lock" --vendor "$TMP/vendor"
[ "$status" = 0 ] && grep -q 'still needed' <<<"$out" && ok "works when vendor/autoload.php would fail" || bad "works when vendor/autoload.php would fail (exit $status)" "$out"

# The real lock parses and reports on its override, whichever way it goes.
run
[ "$status" = 0 ] && grep -q '^masterminds/html5 ' <<<"$out" && ok "real composer.lock" || bad "real composer.lock (exit $status)" "$out"

echo "$pass passed, $fail failed"
FINISHED=1
[ "$fail" = 0 ]
