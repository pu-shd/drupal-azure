#!/usr/bin/env bash
# scripts/drupal-core-hold.sh against fixture locks.
#
# The failure this guards against: the routine dependency PR quietly carrying a
# Drupal core minor upgrade. That happens if the hold comes out empty or
# incomplete, so these cases check the exact constraint list, and check that a
# lock without drupal/core, or with a dev version, makes the script fail rather
# than print nothing and exit 0.
#
# Pure jq over fixtures: no network, no Composer, no Docker.
set -euo pipefail
cd "$(dirname "$0")/../.."

HOLD=./scripts/drupal-core-hold.sh
work=$(mktemp -d)
# FINISHED guards a verdict-less exit: macOS bash 3.2 with `set -e` and an EXIT
# trap exits 0 on a syntax error, so a broken test would otherwise pass.
rc=0  # assigned again inside the trap; declared so shellcheck sees it
trap 'rc=$?; rm -rf "$work"; [[ $rc -ne 0 || "${FINISHED:-}" == 1 ]] || { echo "FAIL: $0 exited 0 before its verdict" >&2; exit 1; }' EXIT

pass=0 fail=0
check() { # check <name> <expected> <actual>
  if [[ "$2" == "$3" ]]; then pass=$((pass + 1)); echo "ok   - $1"
  else fail=$((fail + 1)); printf 'FAIL - %s\n  expected: %q\n  actual:   %q\n' "$1" "$2" "$3"; fi
}
check_fails() { # check_fails <name> <command...>
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then fail=$((fail + 1)); echo "FAIL - $name (exited 0)"
  else pass=$((pass + 1)); echo "ok   - $name"; fi
}

cat > "$work/good.lock" <<'JSON'
{"packages":[
  {"name":"drupal/core","version":"11.5.0"},
  {"name":"drupal/core-recommended","version":"11.5.0"},
  {"name":"drupal/core-composer-scaffold","version":"11.5.0"},
  {"name":"drupal/core-project-message","version":"11.5.0"},
  {"name":"drupal/coresearches","version":"1.0.0"},
  {"name":"drupal/externalauth","version":"2.0.15"}
],"packages-dev":[
  {"name":"drupal/core-dev","version":"11.5.0"}
]}
JSON

check "minor" "11.5" "$("$HOLD" minor "$work/good.lock")"
check "version" "11.5.0" "$("$HOLD" version "$work/good.lock")"
check "with: every drupal/core* package, dev included, nothing else" \
"drupal/core-composer-scaffold:~11.5.0
drupal/core-dev:~11.5.0
drupal/core-project-message:~11.5.0
drupal/core-recommended:~11.5.0
drupal/core:~11.5.0" "$("$HOLD" with "$work/good.lock" | LC_ALL=C sort)"

# The real lock must yield a hold on drupal/core itself and on each drupal/core-*
# root requirement, or `composer update --with` would let those move.
real=$("$HOLD" with composer.lock)
check "real composer.lock holds drupal/core" "1" \
  "$(grep -c '^drupal/core:~[0-9]*\.[0-9]*\.0$' <<<"$real")"
for req in $(jq -r '.require | keys[] | select(startswith("drupal/core-"))' composer.json); do
  check "real composer.lock holds root requirement $req" "1" "$(grep -c "^${req}:~" <<<"$real")"
done

echo '{"packages":[{"name":"drupal/externalauth","version":"2.0.15"}]}' > "$work/nocore.lock"
check_fails "lock without drupal/core fails" "$HOLD" with "$work/nocore.lock"
echo '{"packages":[{"name":"drupal/core","version":"11.x-dev"}]}' > "$work/dev.lock"
check_fails "dev core version fails" "$HOLD" with "$work/dev.lock"
check_fails "missing lock fails" "$HOLD" with "$work/absent.lock"
check_fails "unknown mode fails" "$HOLD" bogus "$work/good.lock"

echo "drupal-core-hold: $pass passed, $fail failed"
FINISHED=1
[[ "$fail" == 0 && "$pass" -gt 0 ]]
