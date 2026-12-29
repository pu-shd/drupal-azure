# Drupal core upgrades

**Read this when a "Drupal core X.Y upgrade" PR opens, or before you change the
core constraint by hand.** It covers how core updates reach a site built from
this template, how to carry the configuration a core minor changes, what 11.5
changed, and how to remove a contrib module safely.

The template itself ships an empty `config/sync`, so its own core upgrades
need nothing beyond the lock file. Everything below about exported config
applies to the site you build from it.

## How core updates arrive

`composer-update.yml` runs every Monday and opens up to two PRs:

| PR | Branch | Contains |
|---|---|---|
| Composer dependency update | `automated/composer-update` | everything allowed by `composer.json`, with Drupal core **held on its current minor**. Patch and security releases of core still arrive here |
| Drupal core X.Y upgrade | `automated/drupal-core-minor` | only `drupal/core*` and what core requires, and only when `composer.json` allows a newer minor |

The hold comes from `scripts/drupal-core-hold.sh`, which turns the locked core
version into `--with drupal/core…:~X.Y.0` constraints for every `drupal/core*`
package. Holding `drupal/core` alone is not enough: `core-recommended` and
`core-composer-scaffold` are root requirements and would move on their own. If
the minor moves anyway, the job fails instead of opening a PR.

Both PRs change `composer.lock`, so merging one makes the other conflict. **Merge
the dependency PR first**, then dispatch the workflow again (`gh workflow run
composer-update.yml`). The core branch is rebuilt from `main` and shrinks to the
core upgrade alone.

GitHub holds each PR's `pull_request` checks for approval (`action_required`)
because GITHUB_TOKEN pushed it. The workflow also dispatches `pull-request.yml`
on the branch, and that run starts straight away and reports on the PR's head
commit. Review once it passes; the held run can be ignored.

### Packages held back on purpose

- **`guzzlehttp/guzzle: ^7.18`.** Drupal core accepts Guzzle 7 or 8, and the
  dependency PR proposed 8.7.0 in December 2026. Guzzle 8 removed
  `RequestException::hasResponse()` and `getResponse()`. azure_oauth_sso 1.0.9
  still calls both, in `OauthLogin.php` and `OAuthTokenService.php`. On
  Guzzle 8, a rejected sign-in code or a Graph error would cause a 500
  instead of a retry. No test calls those paths over HTTP, so CI would not
  catch it. `tests/php/GuzzleMajorVersionTest.php` checks the pin. Remove
  both once azure_oauth_sso supports Guzzle 8.
- **`composer/installers: ^2.4`.** This is a security floor, not a hold.
  Versions before 2.4.0 have GHSA-cq4x-wmwc-7frq (path traversal during
  `composer install`).

A minor needs a `composer.json` change only when its constraint excludes it.
The template uses `^11.5`, which allows 11.6 and later 11.x. A major (12.0)
needs a deliberate constraint change and its own upgrade plan.

## Why a core minor gets its own PR

A minor ships database updates (`hook_update_N` and post-updates) that change
configuration, and it removes deprecated APIs. On deploy, the entrypoint runs
`drush updb`, then `config:import`, then `cache:rebuild` (see
[design notes](design-notes.md)). The import makes the active config match
`config/sync`. **If `config/sync` does not already contain what the updates
wrote, the import reverts it.** At best that undoes the update. At worst it
fails: 11.5 installs the new `text_with_summary` module and moves body fields
onto it, and an old `core.extension.yml` makes the import try to uninstall a
module that fields still use.

`config:import` is a critical step, so a failed import withholds the deploy
marker and the next boot retries. The pre-deploy dumps are timestamped, so the
retries do not overwrite the pre-upgrade backup. The site still is not
upgraded until `config/sync` is right.

## Carrying the config a core minor changes

Do this on the core upgrade PR's branch before merging it, on a copy of
production data. Two reference applications did it for 11.5. The method works
for any later minor.

1. **Load a recent production dump** into a local MySQL that matches
   production's version (8.4 here).
2. **On the old code** (`main`), confirm `drush config:status` reports no
   differences. Then export:
   `drush config:export --destination=/tmp/cex-before`.
   If the status is not clean, the site already drifts from `config/sync`. Fix
   that first, or the export mixes unrelated changes into the upgrade.
3. **On the new code** (the PR branch), run `drush updb -y`, then
   `drush config:export --destination=/tmp/cex-after`.
4. **For each file that differs between the two exports**, copy the *after*
   version into `config/sync` if `config/sync` matched *before*. Otherwise
   apply the before-to-after change by hand. Include added and removed files.
   For 11.5 this was 17 files in one application.
5. **Check, in deploy order**, on a fresh load of the same dump with the
   branch's code and config: `drush updb -y`, `drush config:import -y`
   ("There are no changes to import"), `drush cache:rebuild`. Then
   `drush updatedb:status` and `drush config:status` must both report nothing.
   Time it: the deploy sequence must fit within the container start limit.

**Do not derive the config from a fresh install.** A site installed from
`config/sync` differs from it right after a successful import, because saving
some entities adds keys (`allowed_formats: {  }` on body fields, and
`title`/`created`/`uid` components on displays that use manage_display). The
11.5 post-updates save those entities on production too. One application first
patched only the update's change into four such files. Its import then saved
them again on every deploy, and `config:status` never came back clean.

The entrypoint now reports this: after `config:import` it runs
`drush config:status` as a tolerated step (`config_drift` in the boot result).
Drift degrades the boot and is logged, but does not force a retry.

Pitfall: when you reset the local database between attempts, confirm it is
empty. `drush sql:drop` against a MySQL 8.4 container with a self-signed
certificate failed on TLS and still exited 0. Reset it from the database
container instead, and check the `system` schema version afterwards.

## What Drupal 11.5 changed

Database updates, all applied by `drush updb`:

- **`text_with_summary` is now its own (already deprecated) core module.**
  `text_update_11001` installs it, and the `text_post_update_*` updates move
  `text_with_summary` fields (usually `body`) and their displays' dependencies
  from `text` to it.
- **`search_user`** is installed by `search_update_11403` when Search is on.
- Config only: `allowed_html` in text formats is sorted, `admin_compact_mode`
  is removed from `system.site`, user displays gain a hidden `created`
  component, and exposed numeric filters in Views gain min/max labels.

New installs only (an existing site keeps its settings):

- **The standard profile's front page is `/admin/welcome`**, which answers
  anonymous visitors with 403 by design, and `default_admin` is the default
  theme. The profile also creates no content types, so `/node` and
  `/rss.xml` are 404 and nothing an anonymous visitor can read exists yet.
  `verify-site.sh` expects `/` to answer, so the template's install steps set
  the front page to `/user/login`, as core's standard recipe does. With Entra
  configured, `/` then redirects to `/oauth/login`, which `verify-site.sh`
  accepts for `/` as it already did for `/user/login`. Set your real home page
  once the site has content.

Code changes to check in custom code and contrib:

- **`user.toolbar_link_builder` is gone.** Toolbar now provides
  `toolbar.user_link_builder` (`Drupal\toolbar\UserToolbarLinkBuilder`), with
  no alias. Anything that decorates or injects the old service stops the
  container from building, so every page and every drush command fails.
  `login_destination` 2.0.0-beta10 did this. One application kept it running
  with a service provider pointing the decoration at the new service, then
  replaced the module (see below).
- **Kernel tests** that install body field config must list
  `text_with_summary` in `$modules`, or they fail with
  `SchemaIncompleteException … display_summary missing schema`.
- Run the deprecation scan (`phpstan` with the Drupal extension) on custom
  code. One application also had to replace uses of `options_allowed_values()`
  and `user_login_finalize()`.

Unit tests and a deprecation scan do not run `updb` or `config:import`, so CI
cannot see the config break. The steps above are the check.

## Removing a contrib module

Each boot runs `updb` before `config:import`, and the container is built from
the code in the image. So a module's code must still be present on the boot
that uninstalls it. Removing it takes two deploys:

1. **Uninstall through config.** Remove the module from `core.extension.yml`
   and delete its config files from `config/sync`, leaving the code in
   `composer.json`. Deploy, and confirm in the boot result and with
   `drush pm:list --status=enabled` that it is gone.
2. **Then remove the code** with `composer remove`, and anything that existed
   only to keep it working. Deploy again.

Doing both at once fails: the boot that would run the uninstall starts with the
module still enabled in the database and its code gone, so Drupal cannot build
its container and neither `updb` nor the import runs. Afterwards, check that the
uninstall did not leave a `system.schema` key-value row for the module, which
makes later status reports complain about a missing module.

A test that every module in `core.extension.yml` is installed and present
catches a half-done removal early.

## After a contrib update: plugin discovery

When a contrib module moves its plugins from annotations to PHP attributes,
plugins you define for it can quietly stop being discovered. Nothing errors;
the field type, formatter or constraint just disappears. A kernel test that
calls the plugin manager's `getDefinition()` for each custom plugin catches it.

## Rolling back a core upgrade

The image rolls back in seconds (`./scripts/rollback.sh --previous`). The
database does not roll back by itself. Once `updb` has run, the old code meets
a newer schema. Roll back the image **and** restore the pre-deploy dump the
entrypoint took before `updb`. See
[Restoring the database](operations.md#restoring-the-database).
