#!/usr/bin/env bash
###############################################################################
# drupal-core-hold.sh — read the locked Drupal core version from composer.lock
#
#   ./scripts/drupal-core-hold.sh minor   [composer.lock]   # e.g. 11.5
#   ./scripts/drupal-core-hold.sh version [composer.lock]   # e.g. 11.5.0
#   ./scripts/drupal-core-hold.sh with    [composer.lock]   # one --with
#                                                           # constraint per line,
#                                                           # e.g. drupal/core:~11.5.0
#
# The Composer update workflow uses this to keep a Drupal core MINOR upgrade
# (11.4 -> 11.5) out of the routine dependency PR. composer.json allows ^11.x,
# so a plain `composer update` takes a new core minor the week it ships, next to
# dozens of unrelated bumps. A core minor brings database updates, config
# changes and removed APIs (11.5 moved body fields to a new text_with_summary
# module and removed user.toolbar_link_builder), so it gets a PR, a deploy and,
# if needed, a rollback of its own.
#
# "with" lists drupal/core and every drupal/core-* package in the lock. Holding
# drupal/core alone is not enough: core-composer-scaffold and core-recommended
# are root requirements of their own and would still move to the new minor.
#
# Exits non-zero if drupal/core is missing or is not a stable X.Y.Z release, so
# a broken lock cannot produce an empty hold that silently lets core through.
###############################################################################
set -euo pipefail

mode="${1:-}"
lock="${2:-composer.lock}"

die() { echo "drupal-core-hold.sh: $*" >&2; exit 1; }

[[ -r "$lock" ]] || die "cannot read $lock"
command -v jq >/dev/null || die "jq is required"

core_version=$(jq -r '
  [.packages[]?, (."packages-dev" // [])[]?]
  | map(select(.name == "drupal/core")) | .[0].version // empty
' "$lock")

[[ -n "$core_version" ]] || die "drupal/core is not in $lock"
core_version="${core_version#v}"
[[ "$core_version" =~ ^([0-9]+)\.([0-9]+)\.[0-9]+$ ]] ||
  die "drupal/core version '$core_version' is not a stable X.Y.Z release"
core_minor="${BASH_REMATCH[1]}.${BASH_REMATCH[2]}"

case "$mode" in
  minor)   echo "$core_minor" ;;
  version) echo "$core_version" ;;
  with)
    jq -r --arg c "~${core_minor}.0" '
      [.packages[]?, (."packages-dev" // [])[]?]
      | map(.name)
      | map(select(. == "drupal/core" or startswith("drupal/core-")))
      | unique[]
      | "\(.):\($c)"
    ' "$lock"
    ;;
  *) die "usage: $0 minor|version|with [composer.lock]" ;;
esac
