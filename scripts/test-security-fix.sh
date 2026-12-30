#!/usr/bin/env bash
# Tests for scripts/security-fix.sh against a throwaway Composer project.
#
# The failure modes it guards against: a "security" PR that quietly updates
# unrelated packages, a dry run that writes, an unfixable advisory that leaves
# a half-edited composer.json or lock behind, and a fix that is reported but
# does not clear the audit. It uses Packagist and the real advisory database:
# masterminds/html5 2.12.0 has advisories that will not be withdrawn, fixed
# from 2.13.1.
# Checks are single-quoted strings that check() evals later.
# shellcheck disable=SC2016,SC2034
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/security-fix.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export COMPOSER_HOME="$tmp/home" COMPOSER_NO_INTERACTION=1

fails=0
check() {
  if eval "$2"; then echo "ok - $1"; else echo "not ok - $1"; fails=$((fails + 1)); fi
}
locked() { php -r '$d=json_decode(file_get_contents("composer.lock"),true);foreach($d["packages"] as $p){if($p["name"]===$argv[1]){echo $p["version"];}}' "$1"; }

# A project locked to a vulnerable html5 and an old, unrelated psr/log.
fixture() {
  local dir="$tmp/$1" html5_constraint="$2"
  mkdir -p "$dir"
  cd "$dir"
  printf '{"name":"test/fixture","require":{"masterminds/html5":"2.12.0","psr/log":"3.0.0"},"config":{"platform":{"php":"8.3.0"}}}\n' > composer.json
  composer update --no-install --no-security-blocking --quiet
  php -r '$j=json_decode(file_get_contents("composer.json"),true);$j["require"]["masterminds/html5"]=$argv[1];$j["require"]["psr/log"]="^3.0";file_put_contents("composer.json",json_encode($j,JSON_PRETTY_PRINT|JSON_UNESCAPED_SLASHES)."\n");' "$html5_constraint"
  composer update --lock --no-install --no-security-blocking --quiet
}

# 1. Dry run writes nothing.
fixture dry '^2.12'
sum_before="$(cat composer.json composer.lock | shasum)"
"$script" --dry-run > "$tmp/dry.log" 2>&1 || true
check "dry run leaves composer.json and composer.lock untouched" '[ "$(cat composer.json composer.lock | shasum)" = "$sum_before" ]'
check "dry run names the affected package" 'grep -q "composer update masterminds/html5 " "$tmp/dry.log"'

# 2. A fixable advisory: only the affected package moves, and the audit clears.
fixture fix '^2.12'
"$script" --summary "$tmp/fix.md" --output "$tmp/fix.out" > /dev/null 2>&1 || true
check "fix reports changed=true" 'grep -qx "changed=true" "$tmp/fix.out"'
check "fix reports the affected package" 'grep -qx "packages=masterminds/html5" "$tmp/fix.out"'
check "html5 moves past 2.13.0" 'php -r "exit(version_compare(\$argv[1], \"2.13.1\", \">=\") ? 0 : 1);" "$(locked masterminds/html5)"'
check "unrelated psr/log stays at 3.0.0" '[ "$(locked psr/log)" = "3.0.0" ]'
check "audit of the new lock is clean" 'composer audit --locked --no-interaction > /dev/null 2>&1'
check "summary lists the html5 change" 'grep -q "masterminds/html5" "$tmp/fix.md"'

# 3. An unfixable advisory (exact pin): nothing changes and the reason is given.
fixture pinned '2.12.0'
sum_before="$(cat composer.json composer.lock | shasum)"
"$script" --summary "$tmp/pinned.md" --output "$tmp/pinned.out" > /dev/null 2>&1 || true
check "pinned reports changed=false" 'grep -qx "changed=false" "$tmp/pinned.out"'
check "pinned leaves composer.json and composer.lock untouched" '[ "$(cat composer.json composer.lock | shasum)" = "$sum_before" ]'
check "pinned summary says no fix could be proposed" 'grep -q "No fix could be proposed" "$tmp/pinned.md"'

# 4. One fixable and one pinned advisory: Composer's security blocking would
#    refuse the whole update because of the pinned package, so the fixable one
#    must still be proposed, with the pinned one reported as remaining.
mkdir -p "$tmp/partial" && cd "$tmp/partial"
printf '{"name":"test/fixture","require":{"masterminds/html5":"2.12.0","egulias/email-validator":"4.0.5"},"config":{"platform":{"php":"8.3.0"}}}\n' > composer.json
composer update --no-install --no-security-blocking --quiet
php -r '$j=json_decode(file_get_contents("composer.json"),true);$j["require"]["egulias/email-validator"]="^4.0";file_put_contents("composer.json",json_encode($j,JSON_PRETTY_PRINT|JSON_UNESCAPED_SLASHES)."\n");'
composer update --lock --no-install --no-security-blocking --quiet
"$script" --summary "$tmp/partial.md" --output "$tmp/partial.out" > /dev/null 2>&1 || true
check "partial reports changed=true" 'grep -qx "changed=true" "$tmp/partial.out"'
check "partial moves email-validator past 4.0.6" 'php -r "exit(version_compare(\$argv[1], \"4.0.7\", \">=\") ? 0 : 1);" "$(locked egulias/email-validator)"'
check "partial leaves pinned html5 at 2.12.0" '[ "$(locked masterminds/html5)" = "2.12.0" ]'
# One awk, not sed | grep -q: grep -q exits at the first match, sed then dies
# writing to the closed pipe, and pipefail fails the check (seen in CI).
check "partial summary reports html5 as remaining" 'awk "/Audit of the new lock/ { f = 1 } f && /masterminds\/html5/ { found = 1 } END { exit !found }" "$tmp/partial.md"'

# 5. A clean project: nothing to do.
cd "$tmp/fix"
"$script" --output "$tmp/clean.out" > /dev/null 2>&1 || true
check "clean audit reports changed=false" 'grep -qx "changed=false" "$tmp/clean.out" && grep -qx "reason=no advisories" "$tmp/clean.out"'

total=17
echo "$((total - fails))/${total} passed"
[ "$fails" -eq 0 ]
