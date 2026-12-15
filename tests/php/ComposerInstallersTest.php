<?php

declare(strict_types=1);

namespace Drupal\Tests\Aca;

use PHPUnit\Framework\TestCase;

/**
 * composer/installers stays on a patched 2.x and still places every package.
 *
 * Installers decides where each drupal-* package lands. Before 2.4.0
 * (GHSA-cq4x-wmwc-7frq, high) a package could choose an install name that
 * escaped the project, so `composer install` could write files anywhere. The
 * ^2.4 floor keeps a later update from resolving back to a vulnerable release;
 * the lock check catches a lock built before the bump.
 *
 * The mapping checks guard the other way an installers change goes wrong: a
 * type installers does not know, or a locked drupal-* package with no
 * installer-paths entry, lands in vendor/ silently and Drupal never finds it.
 */
final class ComposerInstallersTest extends TestCase {

  /**
   * The Drupal types composer/installers 2.x supports (DrupalInstaller).
   */
  private const SUPPORTED = [
    'drupal-core', 'drupal-module', 'drupal-theme', 'drupal-library',
    'drupal-profile', 'drupal-database-driver', 'drupal-drush',
    'drupal-custom-theme', 'drupal-custom-module', 'drupal-custom-profile',
    'drupal-drupal-multisite', 'drupal-console', 'drupal-console-language',
    'drupal-config', 'drupal-recipe',
  ];

  private function json(string $file): array {
    $data = json_decode((string) file_get_contents(ACA_REPO_ROOT . "/$file"), TRUE);
    $this->assertIsArray($data, "$file parses");
    return $data;
  }

  /**
   * @return list<string>
   */
  private function mappedTypes(): array {
    $types = [];
    foreach ($this->json('composer.json')['extra']['installer-paths'] ?? [] as $entries) {
      foreach ($entries as $entry) {
        if (str_starts_with($entry, 'type:')) {
          $types[] = substr($entry, 5);
        }
      }
    }
    return $types;
  }

  public function testInstallersIsPatchedVersionTwo(): void {
    $this->assertSame('^2.4', $this->json('composer.json')['require']['composer/installers'] ?? NULL);
    $locked = array_column($this->json('composer.lock')['packages'], 'version', 'name');
    $this->assertArrayHasKey('composer/installers', $locked);
    $this->assertMatchesRegularExpression('/^v?2\./', $locked['composer/installers']);
    $this->assertTrue(
      version_compare(ltrim($locked['composer/installers'], 'v'), '2.4.0', '>='),
      'composer/installers is at least 2.4.0 (GHSA-cq4x-wmwc-7frq)'
    );
  }

  public function testEveryInstallerPathTypeIsSupported(): void {
    $types = $this->mappedTypes();
    $this->assertContains('drupal-module', $types, 'read the real installer-paths');
    $this->assertSame([], array_values(array_diff($types, self::SUPPORTED)), 'composer/installers 2.x does not know these types.');
  }

  public function testEveryLockedDrupalTypeHasAnInstallerPath(): void {
    $mapped = $this->mappedTypes();
    $lock = $this->json('composer.lock');
    $unmapped = [];
    $drupal = 0;
    foreach (array_merge($lock['packages'], $lock['packages-dev'] ?? []) as $package) {
      $type = $package['type'] ?? 'library';
      if (str_starts_with($type, 'drupal-')) {
        $drupal++;
        if (!in_array($type, $mapped, TRUE)) {
          $unmapped[] = $package['name'] . " ($type)";
        }
      }
    }
    // Guard against passing vacuously on a lock with no Drupal packages.
    $this->assertGreaterThan(5, $drupal, 'composer.lock lists drupal-* packages');
    $this->assertSame([], $unmapped);
  }

}
