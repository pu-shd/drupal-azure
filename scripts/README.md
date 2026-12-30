# Scripts

Every script:

- **reads its configuration from the environment** and prompts only for what is
  missing, so the same script works interactively and in CI;
- **is safe to re-run** — the Azure ones are idempotent;
- **exits non-zero when it fails**, including the ones that run commands remotely.

Common variables: `AZURE_RESOURCE_GROUP`, `AZURE_PLATFORM` (`appservice` by
default), `AZURE_APP_NAME`. Export them once and nothing prompts. Full list in
[docs/configuration.md](../docs/configuration.md).

**Never export a password.** No script asks you for a credential this deployment
owns — they read it from Key Vault via `lib/secrets.sh` and unset it afterwards.
If one does prompt you for a password, that is a signal that something is wrong
with the vault or your access to it, and it says so. See
[docs/secrets.md](../docs/secrets.md).

## Day to day

| | |
|---|---|
| `local-dev.sh` | Bring up the local stack. `--reset`, `--down`, `--shell`, `--import <dump>` |
| `test.sh` | Run the suites. `--unit`, `--shell`, `--integration` |
| `azure-logs.sh` | Stream logs from the deployment |
| `drush.sh` | Run drush against the deployment, **with a real exit code** |
| `kudu.sh` | App Service ops channel: `ls`, `cat`, `get`, `put`, `run` |

## Deploying and recovering

| | |
|---|---|
| `azure-up.sh` | Create or update the infrastructure. `--what-if` previews |
| `rollback.sh` | `--list`, `--current`, `--previous`, `--to <ref>` |
| `azure-backup.sh` | PITR point + share snapshots + a portable dump |
| `azure-nuke.sh` | Tear down. `--keep-storage` preserves the uploads |
| `rotate-secrets.sh` | `--list`, `--rotate db\|salt` |
| `migrate.sh` | Existing site → Azure. **`--audit` first, always** |
| `setup-email.sh` | Finish wiring outbound email. `--status`, `--test <addr>` |
| `setup-site-gate.sh` | Entra gate registration and secret; `--rotate`, `--set-repo-vars` records its expiry. `--dry-run` |

## Called by other things

You will rarely run these directly; the workflows and the Dockerfile do.

| | |
|---|---|
| `verify-site.sh` | Smoke test. Exits 0 pass, 1 fail, **2 inconclusive** |
| `verify-production-image.sh` | Structural gate on the built image |
| `site-auth-check.sh` | Reads the Entra gate back and checks it (after `azure-up.sh` and each rollout) |
| `check-credential-expiry.sh` | Opens, refreshes or closes the `credential-expiry` issue (Credential Expiry Reminder workflow) |
| `composer-retry.sh` | Bounded retries around composer, for transient registry failures |
| `composer-validate.sh` | `composer validate --strict`, allowing only the inline-alias warning ([dependency overrides](../docs/dependency-overrides.md)) |
| `security-fix.sh` | Narrowest composer update that clears audit advisories; the Security audit opens it as a PR ([dependency overrides](../docs/dependency-overrides.md)) |
| `audit-new-advisories.sh` | PR audit gate: fails only on advisories the change adds compared with `--base` (default `origin/main`) |
| `dependency-overrides.php` | Says whether each inline alias in `composer.lock` is still needed; in the weekly update PRs and as a PR warning ([dependency overrides](../docs/dependency-overrides.md)) |
| `lib/prompt.sh` | Interactive prompts that skip when a value is already set |
| `lib/platform.sh` | App Service / Container Apps abstraction |
| `lib/secrets.sh` | Resolves credentials from Key Vault so no human handles them |
| `lib/compose.sh` | `COMPOSE`, and a bounded retry around the local stack coming up |

## Reading one

Each script's header explains what it does and, where the behaviour is
non-obvious, what failure it exists to prevent. `verify-site.sh`,
`composer-retry.sh` and `../docker/entrypoint-lib.sh` are the ones most worth
reading before changing.

## Container checks and database probes

`./scripts/test-container.sh` builds the development image and `Dockerfile.test`,
then runs unit and shell suites, PHP formatting checks, and PHPStan.
`./scripts/test.sh --integration` runs the separate real-database image tests.

Run `bash scripts/db-probe.sh --drupal` inside an app container to verify the
configured database login, PDO, dump and bootstrap paths before and after an
engine or authentication change. It uses `DRUPAL_DB_*` and defaults to verified TLS.
