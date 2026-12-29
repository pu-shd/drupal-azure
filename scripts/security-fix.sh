#!/usr/bin/env bash
# Propose the narrowest Composer update that clears the security advisories
# reported by `composer audit --locked`.
#
# The Daily Security Audit workflow runs this when the audit fails. If the
# lock file changes, the workflow opens or refreshes a security pull request
# with it. Only composer.json and composer.lock are written, and nothing is
# installed. On every outcome other than a proposed fix, both files are
# restored, so the working tree is left as it was found.
#
#   - Only the affected packages are updated. Unrelated packages stay locked
#     so the security change can be reviewed on its own.
#   - drupal/core is updated the way Drupal documents ('drupal/core-*' with
#     its dependencies), but never to a new minor. A core minor brings
#     database updates and config changes, and gets its own pull request.
#   - When no patched version fits composer.json (a core pin, for example),
#     that package stays and the summary lists it as remaining. See
#     docs/dependency-overrides.md for the manual route. A fix is proposed
#     only when it lowers the number of advisories.
#   - The update runs with --no-security-blocking. Without it, Composer
#     refuses to load a locked package that has an unfixable advisory, and
#     the whole update fails, so the fixable packages would not be updated
#     either.
#
# Usage: scripts/security-fix.sh [--dry-run] [--summary FILE] [--output FILE]
#   --dry-run   print the update that would run and write nothing
#   --summary   write a Markdown summary (package changes, audit after)
#   --output    append key=value results (changed, packages, reason), for
#               example to "$GITHUB_OUTPUT"
# COMPOSER_BIN overrides the composer binary.
# The inline PHP is single-quoted on purpose; $ belongs to PHP, not the shell.
# shellcheck disable=SC2016
set -euo pipefail

dry_run=false
summary=/dev/null
output=/dev/null
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) dry_run=true ;;
    --summary) summary="$2"; shift ;;
    --output) output="$2"; shift ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

composer_bin="${COMPOSER_BIN:-composer}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

result() {
  local changed="$1" reason="$2"
  echo "security-fix: changed=${changed}: ${reason}"
  {
    echo "changed=${changed}"
    echo "packages=${affected_list:-}"
    echo "reason=${reason}"
  } >> "$output"
}

# Package names with advisories. composer audit exits non-zero when it finds
# any, so its status is not an error here; unreadable JSON is.
"$composer_bin" audit --locked --no-interaction --format=json --abandoned=ignore \
  > "$work/audit.json" 2> "$work/audit.err" || true
if ! affected_list="$(php -r '
  $d = json_decode(file_get_contents($argv[1]), true);
  if (!is_array($d) || !array_key_exists("advisories", $d)) { exit(1); }
  $names = array_keys($d["advisories"] ?: []);
  sort($names);
  echo implode(" ", $names);
' "$work/audit.json")"; then
  echo "security-fix: could not read composer audit output:" >&2
  cat "$work/audit.err" "$work/audit.json" >&2
  exit 1
fi

if [ -z "$affected_list" ]; then
  : > "$summary"
  result false "no advisories"
  exit 0
fi
read -r -a affected <<< "$affected_list"

# Number of advisories composer audit reports for the current lock file.
# composer audit exits non-zero when it finds advisories, so its status is
# ignored; JSON that cannot be read fails the script.
advisory_count() {
  "$composer_bin" audit --locked --no-interaction --format=json --abandoned=ignore \
    > "$work/count.json" 2> /dev/null || true
  php -r '
    $d = json_decode(file_get_contents($argv[1]), true);
    if (!is_array($d) || !array_key_exists("advisories", $d)) { exit(1); }
    echo array_sum(array_map("count", $d["advisories"] ?: []));
  ' "$work/count.json"
}

core_minor() {
  php -r '
    $d = json_decode(file_get_contents("composer.lock"), true);
    foreach ($d["packages"] ?? [] as $p) {
      if ($p["name"] === "drupal/core") {
        echo implode(".", array_slice(explode(".", $p["version"]), 0, 2));
      }
    }
  '
}

args=()
core=false
for name in "${affected[@]}"; do
  case "$name" in
    drupal/core|drupal/core-*) core=true ;;
    *) args+=("$name") ;;
  esac
done
if [ "$core" = true ]; then
  args+=('drupal/core-*' --with-all-dependencies)
fi

echo "security-fix: advisories affect: ${affected_list}"
echo "security-fix: composer update ${args[*]} --no-install --no-scripts --no-security-blocking"
if [ "$dry_run" = true ]; then
  echo "security-fix: dry run, nothing written."
  exit 0
fi

cp composer.json "$work/composer.json"
cp composer.lock "$work/composer.lock"
restore() {
  cp "$work/composer.json" composer.json
  cp "$work/composer.lock" composer.lock
}
minor_before="$(core_minor)"
count_before="$(advisory_count)"

if ! "$composer_bin" update "${args[@]}" --no-install --no-scripts --no-security-blocking \
    --no-interaction --no-progress > "$work/update.log" 2>&1; then
  cat "$work/update.log"
  restore
  reason="composer update failed"
  {
    echo "No fix could be proposed: ${reason}."
    echo
    echo '```'
    tail -n 20 "$work/update.log"
    echo '```'
  } > "$summary"
  result false "$reason"
  exit 0
fi
cat "$work/update.log"

if [ "$(core_minor)" != "$minor_before" ]; then
  restore
  reason="the fix needs a new Drupal core minor, which gets its own pull request"
  echo "No fix could be proposed: ${reason}." > "$summary"
  result false "$reason"
  exit 0
fi

count_after="$(advisory_count)"
if [ "$count_after" -ge "$count_before" ]; then
  restore
  reason="composer.json allows no patched version of ${affected_list}"
  echo "No fix could be proposed: ${reason}." > "$summary"
  result false "$reason"
  exit 0
fi

{
  echo "### Package changes"
  echo
  php -r '
    $flat = function (array $lock): array {
      $out = [];
      foreach (array_merge($lock["packages"] ?? [], $lock["packages-dev"] ?? []) as $p) {
        $out[$p["name"]] = $p["version"];
      }
      return $out;
    };
    $before = $flat(json_decode(file_get_contents($argv[1]), true));
    $after = $flat(json_decode(file_get_contents("composer.lock"), true));
    echo "| Package | From | To |\n| --- | --- | --- |\n";
    foreach ($after as $name => $version) {
      $was = $before[$name] ?? "(new)";
      if ($was !== $version) { echo "| `$name` | $was | $version |\n"; }
    }
    foreach ($before as $name => $version) {
      if (!isset($after[$name])) { echo "| `$name` | $version | (removed) |\n"; }
    }
  ' "$work/composer.lock"
  echo
  echo "### Audit of the new lock file"
  echo '```'
  "$composer_bin" audit --locked --no-interaction --abandoned=report 2>&1 || true
  echo '```'
} > "$summary"
result true "advisories ${count_before} -> ${count_after}"
