# Upgrading PHP

**Read this before changing the PHP version.** The template is where a PHP
upgrade is tried first. The reference applications follow with the same steps
once it has passed here, so record anything that surprised you below.

## Where the version lives

The production `Dockerfile`'s `ARG PHP_VERSION` is the source of truth.
Everything else either reads it or is checked against it by
`tests/shell/run.sh` (the "consistency" group):

| Place | Holds | Why it is separate |
|---|---|---|
| `Dockerfile` `ARG PHP_VERSION` | `X.Y.Z` | the image production runs |
| `Dockerfile.dev` `ARG PHP_VERSION` | `X.Y.Z` | local dev and the test image are built from it |
| `composer.json` `config.platform.php` | `X.Y.Z` | Composer resolves the lock file for this PHP, whatever PHP runs Composer |
| `php-version` in `pull-request.yml`, `composer-update.yml`, `security-audit.yml` | `X.Y` | `setup-php` installs the newest patch of the named minor and ignores a patch number (asked for 8.4.27, it installed 8.4.28) |
| `tests/shell/template.sh` `test_runtime_parity` | `X.Y.Z` | the deliberate pin: a bump has to change the expected value on purpose |

`Dockerfile.test`, `scripts/test-container.sh` and `docker-compose.yml` carry no
version. They inherit it, so they cannot be missed.

`scripts/verify-production-image.sh` builds the production image with `--pull`
and checks that the PHP **inside** it matches the Dockerfile. Without `--pull`,
Docker can reuse a cached layer from the old base image and report success.

## A patch upgrade (8.4.27 → 8.4.28)

1. Check the tag exists: `docker manifest inspect php:X.Y.Z-fpm-bookworm`.
2. Change `ARG PHP_VERSION` in `Dockerfile`, then run
   `bash tests/shell/run.sh`. The consistency group fails once for each pin
   still on the old version. That list is the rest of the checklist.
3. Change `Dockerfile.dev` and `composer config platform.php X.Y.Z`. Then run
   `composer update --lock --no-install`. The platform setting is part of the
   lock's `content-hash`, so `composer validate --strict` fails until the lock
   is refreshed. Expect "Nothing to modify in lock file": only the hash and
   `platform-overrides` change.
4. Update the expected value in `tests/shell/template.sh` and the version named
   in `README.md`, `docs/new-project.md` and the baseline in
   `production-learnings.md`.
5. Run the full suite:
   ```bash
   bash scripts/test.sh --unit --shell
   ./scripts/test-container.sh          # dev image, phpcs, phpstan, all tests
   ./scripts/test.sh --integration      # production image against MySQL 8.4
   ./scripts/verify-production-image.sh # --pull, PHP inside the image, extensions
   ```

A patch bump needs no code changes and no dependency changes. If Composer wants
to change packages, stop: that is not a patch bump.

## A minor upgrade (8.4 → 8.5)

The same steps, plus three things a patch bump does not need.

1. **Workflows move to the new minor.** The consistency check lists them.
2. **Check the extensions build.** A new minor is where a PECL extension
   without a compatible release breaks the image build. Build a throwaway image
   first, with only the base image and `install-php-extensions`, and run
   `php -m`. For 8.5.13 every extension built, with the existing installer
   (2.9.13): apcu 5.1.28, uploadprogress 2.0.2, and opcache, which 8.5
   compiles in.
3. **Run phpstan on the new PHP before anything else.** Deprecations surface
   there first. `test-container.sh` runs it inside the new dev image, which the
   host PHP cannot stand in for.

What 8.5 changed for the template:

- **`PDO::MYSQL_ATTR_*` is deprecated** in favour of `Pdo\Mysql::ATTR_*`
  (available since 8.4). The settings overlay uses them for the database TLS
  options and runs on every request, so the old names would log a deprecation
  on each one. phpstan reported 4 uses in the overlay and its test, and
  `scripts/db-probe.sh` had 2 more outside phpstan's reach. The template now
  uses `Pdo\Mysql::*` only; since 8.4 is its oldest PHP, no fallback is
  needed. Search an application with
  `grep -rn 'PDO::MYSQL_ATTR' --exclude-dir=vendor --exclude-dir=core .`
  (both reference applications had none on 2026-12-11).
- Composer 2.11.4 runs on 8.5 without deprecation output. Composer 2.8.12,
  which the images shipped before, has advisories of its own (see
  [production learnings](production-learnings.md)).
- The lock file did not change: every locked package allows 8.5.

## Applying it to an application

The applications differ in file layout. They pin the version in their own
`Dockerfile`, `Dockerfile.dev`, `composer.json` and workflows (one application's update
workflow named `8.2` until its 11.5 upgrade). Find every pin first:

```bash
grep -rnE '8\.[0-9]+\.[0-9]+' --include=Dockerfile* --include=*.yml --include=composer.json .
```

Then check whether `setup-php` there pins a patch it does not honour. An
application can adopt the consistency check from `tests/shell/run.sh` as is.
