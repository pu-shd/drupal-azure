<?php

/**
 * @file
 * Report whether each inline alias in composer.lock is still needed.
 *
 * An inline alias ("masterminds/html5": "2.13.1 as 2.12.0") installs a newer
 * version than a dependency allows, by presenting it under an older version
 * number. It exists to get a security fix past a pin in Drupal core, see
 * docs/dependency-overrides.md. Nothing breaks when core later raises its pin,
 * so without this check the alias stays forever and goes on overriding
 * whatever core asks for.
 *
 * An alias can go once every locked package that requires the aliased package
 * accepts its real version. The weekly Composer update pull request includes
 * this report, and Pull Request Validation turns "can be removed" into a
 * warning.
 *
 * Usage:
 *   php scripts/dependency-overrides.php [--lock FILE] [--format text|markdown]
 *                                        [--annotate] [--vendor DIR]
 *
 * --annotate prints a GitHub Actions ::warning:: per removable alias instead
 * of the report. Exits 1 on a lock it cannot read or an alias of a package
 * that is not locked. Needs vendor/composer/semver from `composer install`;
 * --vendor DIR points elsewhere.
 */

declare(strict_types=1);

use Composer\Semver\Semver;

$root = dirname(__DIR__);
$lockPath = $root . '/composer.lock';
$vendor = $root . '/vendor';
$format = 'text';
$annotate = FALSE;

$args = array_slice($argv, 1);
while ($args) {
  $arg = array_shift($args);
  switch ($arg) {
    case '--lock':
      $lockPath = (string) array_shift($args);
      break;

    case '--format':
      $format = (string) array_shift($args);
      if (!in_array($format, ['text', 'markdown'], TRUE)) {
        fail("unknown format $format");
      }
      break;

    case '--vendor':
      $vendor = (string) array_shift($args);
      break;

    case '--annotate':
      $annotate = TRUE;
      break;

    default:
      fail("unknown option $arg");
  }
}

function fail(string $message): never {
  fwrite(STDERR, "dependency-overrides.php: $message\n");
  exit(1);
}

// Only composer/semver, not vendor/autoload.php: the full autoloader runs
// Composer's platform check, which dies when this PHP is older than the lock
// requires (a CI runner on 8.3 against a lock that needs 8.4).
$semver = $vendor . '/composer/semver/src';
if (!is_dir($semver)) {
  fail("$semver is missing; run composer install first");
}
spl_autoload_register(static function (string $class) use ($semver): void {
  $prefix = 'Composer\\Semver\\';
  if (str_starts_with($class, $prefix)) {
    $file = $semver . '/' . str_replace('\\', '/', substr($class, strlen($prefix))) . '.php';
    if (is_file($file)) {
      require $file;
    }
  }
});

$json = is_readable($lockPath) ? file_get_contents($lockPath) : FALSE;
$lock = $json === FALSE ? NULL : json_decode($json, TRUE);
if (!is_array($lock) || !isset($lock['packages']) || !is_array($lock['packages'])) {
  fail("cannot read $lockPath");
}

$packages = array_merge($lock['packages'], $lock['packages-dev'] ?? []);
$byName = array_column($packages, NULL, 'name');
$aliases = $lock['aliases'] ?? [];

$lines = [];
$removable = [];
foreach ($aliases as $alias) {
  $name = $alias['package'] ?? '';
  if (!isset($byName[$name]['version'])) {
    fail("the alias of $name names a package that is not in $lockPath");
  }
  $real = ltrim((string) $byName[$name]['version'], 'v');
  $label = sprintf('%s %s (as %s)', $name, $real, $alias['alias'] ?? '?');

  $blocking = [];
  foreach ($packages as $package) {
    $constraint = $package['require'][$name] ?? NULL;
    if ($constraint !== NULL && !Semver::satisfies($real, $constraint)) {
      $blocking[] = sprintf('%s requires %s', $package['name'], $constraint);
    }
  }

  if ($blocking) {
    $lines[] = [$label, 'still needed', implode(', ', $blocking)];
  }
  else {
    $lines[] = [$label, 'can be removed', "every locked package that requires it accepts $real"];
    $removable[] = $label;
  }
}

if ($annotate) {
  foreach ($removable as $label) {
    echo "::warning::Dependency override $label can be removed: nothing pins the older version any more. See docs/dependency-overrides.md.\n";
  }
  exit(0);
}

if ($format === 'markdown') {
  echo "### Dependency overrides\n\n";
  if (!$lines) {
    echo "No inline aliases in composer.lock.\n";
  }
  foreach ($lines as [$label, $verdict, $why]) {
    [$name, $rest] = explode(' ', $label, 2);
    echo "- `$name` $rest: **$verdict**: $why.\n";
  }
  if ($removable) {
    echo "\nRemove the override as docs/dependency-overrides.md describes.\n";
  }
  exit(0);
}

if (!$lines) {
  echo "No inline aliases in composer.lock.\n";
}
foreach ($lines as [$label, $verdict, $why]) {
  echo "$label: $verdict: $why\n";
}
