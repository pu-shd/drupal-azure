#!/usr/bin/env bash
# Regression coverage for deployment patterns shared by the reference deployments.
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 - <<'PY'
import json
import pathlib
import re
import unittest

class TemplateTest(unittest.TestCase):
    def test_runtime_parity(self):
        for path in ('Dockerfile', 'Dockerfile.dev'):
            self.assertIn('ARG PHP_VERSION=8.5.13', pathlib.Path(path).read_text())
        manifest = json.loads(pathlib.Path('composer.json').read_text())
        self.assertEqual('8.5.13', manifest['config']['platform']['php'])
        # The core constraints move together, and the lock must sit on that
        # minor: a scaffold or core-dev left on the old minor resolves, but
        # scaffolds and tests against a different core than the one deployed.
        self.assertEqual('^11.5', manifest['require']['drupal/core-recommended'])
        self.assertEqual('^11.5', manifest['require']['drupal/core-composer-scaffold'])
        self.assertEqual('^11.5', manifest['require-dev']['drupal/core-dev'])
        lock = json.loads(pathlib.Path('composer.lock').read_text())
        core = next(p['version'] for p in lock['packages'] if p['name'] == 'drupal/core')
        self.assertTrue(core.startswith('11.5.'), f'composer.lock has drupal/core {core}')

    def test_database_version_parity(self):
        for path in ('infra/modules/mysql.bicep', 'infra/appservice/main.bicep', 'infra/containerapps/main.bicep'):
            self.assertIn("param mysqlVersion string = '8.4'", pathlib.Path(path).read_text())
        for platform in ('appservice', 'containerapps'):
            self.assertIn("'MYSQL_VERSION', '8.4'", pathlib.Path('infra', platform, 'main.bicepparam').read_text())
        self.assertIn('image: mysql:8.4.7', pathlib.Path('docker-compose.yml').read_text())
        self.assertIn('MYSQL_VERSION=8.4', pathlib.Path('example.env').read_text())

    def test_upload_chain(self):
        ini = pathlib.Path('docker/php/drupal.ini').read_text()
        def value(name):
            return int(re.search(r'^' + name + r'\s*=\s*(\d+)', ini, re.M)[1])
        self.assertGreater(value('post_max_size'), value('upload_max_filesize'))
        self.assertGreaterEqual(value('max_input_time'), 300)
        nginx = pathlib.Path('docker/nginx/default.conf').read_text()
        self.assertGreaterEqual(int(re.search(r'client_max_body_size (\d+)M', nginx)[1]), value('post_max_size'))
        self.assertIn('COPY docker/php/drupal.ini', pathlib.Path('Dockerfile.dev').read_text())

    def test_context_hygiene(self):
        for path in ('.gitignore', '.dockerignore'):
            content = pathlib.Path(path).read_text()
            for pattern in ('build/', '.audit/', 'cutovers/', 'rehearsals/', '__pycache__/', '*.db'):
                self.assertIn(pattern, content, (path, pattern))

    def test_local_ports_are_configurable(self):
        compose = pathlib.Path('docker-compose.yml').read_text()
        self.assertIn('${DRUPAL_HTTP_PORT:-8080}:80', compose)
        self.assertIn('${DRUPAL_DB_FORWARD_PORT:-13306}:3306', compose)

    def test_cron_wiring(self):
        self.assertIn('[program:drupal-cron]', pathlib.Path('docker/supervisor/supervisord.conf').read_text())
        self.assertIn('DRUPAL_CRON_INTERVAL', pathlib.Path('infra/modules/appservice.bicep').read_text())
        self.assertIn('DRUPAL_CRON_INTERVAL', pathlib.Path('infra/modules/aca.bicep').read_text())

    def test_site_auth_is_opt_in_and_covers_all_paths(self):
        for platform, module in (('appservice', 'appservice'), ('containerapps', 'aca')):
            main = pathlib.Path('infra', platform, 'main.bicep').read_text()
            hosting = pathlib.Path('infra', 'modules', module + '.bicep').read_text()
            self.assertIn('param siteAuthClientId string?', main)
            self.assertIn('siteAuthClientId: siteAuthClientId', main)
            self.assertIn('enabled: siteAuthEnabled', hosting)
            self.assertIn("siteAuthEnabled ? 'RedirectToLoginPage' : 'AllowAnonymous'", hosting)
            self.assertIn('excludedPaths: []', hosting)
            self.assertIn('allowedApplications: [siteAuthClientId!]', hosting)
            self.assertIn('secrets/site-auth-client-secret', main)

    # Lowest major version of each action whose runtime is Node 24. GitHub
    # forces Node 20 actions onto Node 24 with a deprecation warning, and will
    # eventually stop doing so. An action missing from this table fails the
    # test, so a new dependency has to be checked rather than slipping in.
    NODE24_MIN_MAJOR = {
        'actions/checkout': 5,
        'actions/create-github-app-token': 3,
        'azure/login': 3,
        'peter-evans/create-pull-request': 8,
        'shivammathur/setup-php': 2,
    }

    def test_workflow_actions_run_on_node24(self):
        uses = re.compile(r'^\s*(?:-\s*)?uses:\s*([\w.-]+/[\w.-]+)@v(\d+)\s*$', re.M)
        found = 0
        for path in sorted(pathlib.Path('.github/workflows').glob('*.yml')):
            for action, major in uses.findall(path.read_text()):
                found += 1
                self.assertIn(action, self.NODE24_MIN_MAJOR, f'{path}: {action} has no known Node 24 version')
                self.assertGreaterEqual(int(major), self.NODE24_MIN_MAJOR[action], f'{path}: {action}@v{major} runs on Node 20')
        # A regex that stopped matching would otherwise pass vacuously.
        self.assertGreater(found, 10)

    def test_composer_binary_is_pinned_and_verified(self):
        # The phar ships in the image, so its advisories ship too, and composer
        # audit only reads composer.lock. A composer:X image tag also lags
        # Composer's security releases. Both images must take the same phar,
        # pinned by version and checksum.
        pins = []
        for path in ('Dockerfile', 'Dockerfile.dev'):
            text = pathlib.Path(path).read_text()
            self.assertIsNone(re.search(r'^COPY --from=composer', text, re.M), f'{path} copies Composer from an image')
            version = re.search(r'^ARG COMPOSER_VERSION=(\d+\.\d+\.\d+)$', text, re.M)
            checksum = re.search(r'^ADD --checksum=sha256:([0-9a-f]{64}) \\\n\s+https://getcomposer\.org/download/\$\{COMPOSER_VERSION\}/composer\.phar ', text, re.M)
            self.assertIsNotNone(version, f'{path} has no ARG COMPOSER_VERSION')
            self.assertIsNotNone(checksum, f'{path} does not ADD the phar with a sha256 checksum')
            pins.append((version[1], checksum[1]))
        self.assertEqual(pins[0], pins[1], 'Dockerfile and Dockerfile.dev take different Composer phars')

    def test_composer_update_body_stays_out_of_the_commit(self):
        # create-pull-request commits every change in the working tree. A body
        # file written there lands in the update PR and then on main.
        workflow = pathlib.Path('.github/workflows/composer-update.yml').read_text()
        self.assertIsNone(re.search(r'(?<![/\w])pr-body\.md', workflow), 'composer-update.yml writes pr-body.md inside the checkout')
        self.assertFalse(pathlib.Path('pr-body.md').exists(), 'pr-body.md is checked in at the repository root')

    def test_composer_bot_dispatches_validation(self):
        # The bot pushes with GITHUB_TOKEN, and the pull_request run that push
        # starts waits for approval ("action_required", no jobs). Bot PRs then
        # show no validation at all until someone approves it. A
        # workflow_dispatch run starts straight away and its checks attach to
        # the PR's head commit.
        self.assertIn('workflow_dispatch:', pathlib.Path('.github/workflows/pull-request.yml').read_text())
        workflow = pathlib.Path('.github/workflows/composer-update.yml').read_text()
        self.assertRegex(workflow, r'(?m)^permissions:\n(?:  .*\n)*  actions: write$')
        pr = workflow.index('id: pr')
        dispatch = workflow.find('gh workflow run pull-request.yml')
        self.assertGreater(dispatch, pr, 'validation is dispatched after the PR branch is pushed')
        step = workflow[workflow.rindex('- name:', 0, dispatch):dispatch + 120]
        self.assertIn('--ref "$BRANCH"', step)
        self.assertIn('BRANCH: ${{ matrix.branch }}', step)
        self.assertIn("'created'", step)
        self.assertIn("'updated'", step)

    def test_security_audit_proposes_a_fix(self):
        # Until 2026-12-29 the audit only filed an issue. It now opens the
        # narrowest fix as a PR (scripts/security-fix.sh), validates it, and
        # links it from the issue. The fix steps must never stop the issue,
        # and the PR must carry only composer.json and composer.lock.
        workflow = pathlib.Path('.github/workflows/security-audit.yml').read_text()
        for scope in ('contents', 'pull-requests', 'issues', 'actions'):
            self.assertRegex(workflow, r'(?m)^permissions:\n(?:  .*\n)*  ' + scope + r': write$')
        self.assertIn('FIX_BRANCH: automated/security-fix', workflow)
        fix = workflow.index('./scripts/security-fix.sh')
        fix_step = workflow[workflow.rindex('- name:', 0, fix):fix]
        self.assertIn("if: steps.audit.outputs.exit_code != '0'", fix_step)
        self.assertIn('continue-on-error: true', fix_step)
        cpr = workflow.index('peter-evans/create-pull-request@')
        cpr_step = workflow[workflow.rindex('- name:', 0, cpr):workflow.index('- name:', cpr)]
        self.assertIn('id: cpr', cpr_step)
        self.assertIn('branch: automated/security-fix', cpr_step)
        self.assertRegex(cpr_step, r'add-paths: \|\n\s+composer\.json\n\s+composer\.lock\n')
        self.assertIn('continue-on-error: true', cpr_step)
        dispatch = workflow.index('gh workflow run pull-request.yml')
        self.assertGreater(dispatch, cpr)
        self.assertIn('--ref automated/security-fix', workflow[dispatch:dispatch + 120])
        self.assertGreater(workflow.index('PR_NUMBER: ${{ steps.cpr.outputs.pull-request-number }}'), cpr, 'the issue is written after the PR, and links it')
        self.assertIn('gh pr list --state open --head "$FIX_BRANCH"', workflow, 'a clean audit closes the unneeded PR')
        self.assertIn('./scripts/test-security-fix.sh', pathlib.Path('.github/workflows/pull-request.yml').read_text())

    def test_pr_audit_fails_only_on_new_advisories(self):
        # On 2026-12-28 an advisory that Drupal core's pin made unfixable
        # failed the plain `composer audit` of every PR, including a security
        # PR fixing the rest. The PR gate compares with the base branch; the
        # daily Security audit still fails on any advisory on main.
        pr = pathlib.Path('.github/workflows/pull-request.yml').read_text()
        self.assertNotRegex(pr, r'(?m)^\s*(?:run:\s*)?composer audit\b')
        gate = pr.index('./scripts/audit-new-advisories.sh --base')
        self.assertIn('git fetch --no-tags --depth=1 origin', pr[pr.rindex('- name:', 0, gate):gate], 'the checkout is shallow')
        self.assertIn('./scripts/test-audit-new-advisories.sh', pr)
        audit = pathlib.Path('.github/workflows/security-audit.yml').read_text()
        self.assertIn('composer audit --no-interaction --abandoned=report --locked', audit)
        self.assertNotIn('audit-new-advisories', audit)

    def test_overrides_report_when_they_can_go(self):
        # Nothing fails when core raises the pin an inline alias works around,
        # so dependency-overrides.php says when the alias can go: in the weekly
        # update PRs and as a PR validation warning (after install: it needs
        # composer/semver from vendor/).
        pr = pathlib.Path('.github/workflows/pull-request.yml').read_text()
        install = pr.index('composer-retry.sh install')
        self.assertGreater(pr.index('./scripts/test-dependency-overrides.sh'), install)
        self.assertGreater(pr.index('php scripts/dependency-overrides.php --annotate'), install)
        update = pathlib.Path('.github/workflows/composer-update.yml').read_text()
        self.assertIn('php scripts/dependency-overrides.php --format markdown >> "$body"', update)

unittest.main(verbosity=2)
PY
bash tests/shell/cron.sh
bash tests/shell/db-probe.sh
bash tests/shell/site-auth.sh
bash tests/shell/site-auth-readback.sh
bash tests/shell/credential-expiry.sh
bash tests/shell/setup-site-gate.sh
bash tests/shell/drupal-core-hold.sh
