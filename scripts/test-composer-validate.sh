#!/usr/bin/env bash
# Tests for scripts/composer-validate.sh with a stub composer.
#
# The wrapper exists so an inline Composer alias for a security fix
# (docs/dependency-overrides.md) can pass `composer validate --strict`. The
# risk it guards against is the opposite: letting a real error or any other
# warning through. Every case other than the alias warning must still fail.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fails=0
run_case() {
  local name="$1" expect="$2" code="$3" output="$4"
  printf '%s' "$output" > "$tmp/out"
  cat > "$tmp/composer" <<STUB
#!/usr/bin/env bash
cat "$tmp/out"
exit $code
STUB
  chmod +x "$tmp/composer"
  local got=0
  COMPOSER_BIN="$tmp/composer" "$here/composer-validate.sh" > /dev/null 2>&1 || got=$?
  if { [ "$expect" = pass ] && [ "$got" -eq 0 ]; } || { [ "$expect" = fail ] && [ "$got" -ne 0 ]; }; then
    echo "ok - $name"
  else
    echo "not ok - $name (exit $got, expected $expect)"
    fails=$((fails + 1))
  fi
}

alias_warning='./composer.json is valid, but with a few warnings
See https://getcomposer.org/doc/04-schema.md for details on the schema
# General warnings
- require.masterminds/html5 : exact version constraints (2.13.1 as 2.12.0) should be avoided if the package follows semantic versioning
'

run_case "clean validation passes" pass 0 './composer.json is valid
'
run_case "inline alias warning alone passes" pass 1 "$alias_warning"
run_case "exact constraint without an alias fails" fail 1 './composer.json is valid, but with a few warnings
# General warnings
- require.foo/bar : exact version constraints (1.2.3) should be avoided if the package follows semantic versioning
'
run_case "alias warning plus another warning fails" fail 1 "${alias_warning}- No license specified, it is recommended to do so.
"
run_case "stale lock file fails" fail 1 "${alias_warning}# Lock file errors
- The lock file is not up to date with the latest changes in composer.json, it is recommended that you run \`composer update\` or \`composer update <package name>\`.
"
run_case "invalid composer.json fails" fail 2 './composer.json is invalid, the following errors/warnings were found:
# General errors
- require.foo : invalid version constraint
'
run_case "composer failing with no output fails" fail 1 ''

echo "$((7 - fails))/7 passed"
[ "$fails" -eq 0 ]
