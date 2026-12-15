<?php

declare(strict_types=1);

namespace Drupal\Tests\Aca;

use PHPUnit\Framework\TestCase;

/**
 * Guzzle stays on 7.x until the Entra sign-in code handles Guzzle 8.
 *
 * Guzzle 8 removed RequestException::hasResponse() and getResponse().
 * azure_oauth_sso 1.0.9 still calls both: in OauthLogin.php (the sign-in
 * token exchange) and in OAuthTokenService.php (the Graph calls). On Guzzle 8
 * a rejected sign-in code or any Graph error becomes a fatal 500 instead of a
 * retry. Drupal core accepts Guzzle 7 or 8, so without a root requirement the
 * weekly update proposes 8.x (it did, in #20), and no test here exercises
 * those error paths over HTTP.
 *
 * Remove this test with the pin in composer.json once azure_oauth_sso handles
 * Guzzle 8.
 */
final class GuzzleMajorVersionTest extends TestCase {

  public function testGuzzleIsPinnedToSeven(): void {
    $composer = json_decode((string) file_get_contents(ACA_REPO_ROOT . '/composer.json'), TRUE);
    $this->assertSame('^7.18', $composer['require']['guzzlehttp/guzzle'] ?? NULL, 'composer.json pins guzzlehttp/guzzle to 7.x');

    $lock = json_decode((string) file_get_contents(ACA_REPO_ROOT . '/composer.lock'), TRUE);
    $locked = array_column($lock['packages'], 'version', 'name');
    $this->assertMatchesRegularExpression('/^v?7\./', $locked['guzzlehttp/guzzle'] ?? '', 'composer.lock has guzzlehttp/guzzle 7.x');
  }

}
