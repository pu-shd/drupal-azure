# Dependency overrides

Temporary Composer overrides in `composer.json`, why they exist, and when to
remove them.

## masterminds/html5 `2.13.1 as 2.12.0`

- **Why:** On 2026-12-28 the maintainers published advisories against
  masterminds/html5 up to 2.13.0. They include a sanitizer bypass and
  quadratic-time parsing. The first fixed release is 2.13.1.
  `drupal/core-recommended` (11.5.1 and 12.0.1) pins `~2.12.0`. Without the
  alias, `composer audit` fails in CI and Composer refuses the insecure 2.12.0.
- **What it does:** It installs 2.13.1, a parser-fix release with no API
  changes. It reports that release as 2.12.0, so core's pin is satisfied.
  `composer audit` checks the real version.
- **When to remove it:** Remove it once a `drupal/core-recommended` release
  allows a fixed version. Nothing fails when that happens, so check the pin
  on each core update:
  `composer show drupal/core-recommended | grep html5`. To remove it:
  `composer remove masterminds/html5 --no-update` and
  `composer update drupal/core-recommended masterminds/html5 -W`. Then confirm
  that `composer audit --locked` is clean.

## Automatic security pull requests

When the Security audit finds advisories, it files the tracking issue
and runs `scripts/security-fix.sh`. The script updates only the affected
packages, never to a new Drupal core minor. If that lowers the number of
advisories, the workflow opens or refreshes a pull request on the
`automated/security-fix` branch, starts its validation on it, and links it
from the issue. Advisories the update can't clear stay listed in the pull
request and the issue; those need a manual fix such as the alias above. Once
the audit passes on main, the workflow closes the issue and any security pull
request still open.

To preview what it would do: `scripts/security-fix.sh --dry-run`.
