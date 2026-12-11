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

### Applying it to an application

The applications differ in file layout. They pin the version in their own
`Dockerfile`, `Dockerfile.dev`, `composer.json` and workflows (one application's update
workflow named `8.2` until its 11.5 upgrade). Find every pin first:

```bash
grep -rnE '8\.[0-9]+\.[0-9]+' --include=Dockerfile* --include=*.yml --include=composer.json .
```

Then check whether `setup-php` there pins a patch it does not honour. An
application can adopt the consistency check from `tests/shell/run.sh` as is.
