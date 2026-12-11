#!/usr/bin/env bash
# Reproducible checks without installing PHP or dependencies on the host.
#
# The PHP version comes from the production Dockerfile, so a version bump is one
# edit there (plus Dockerfile.dev, composer.json and the workflows, which
# tests/shell/run.sh checks agree), not a hunt for image tags.
set -euo pipefail
cd "$(dirname "$0")/.."
php_version=$(grep -m1 '^ARG PHP_VERSION=' Dockerfile | cut -d= -f2)
[[ -n "$php_version" ]] || { echo 'No ARG PHP_VERSION in Dockerfile' >&2; exit 1; }
docker build -f Dockerfile.dev -t "drupal-azure-dev:${php_version}" .
docker build -f Dockerfile.test --build-arg "PHP_VERSION=${php_version}" -t "drupal-azure-tests:${php_version}" .
docker run --rm "drupal-azure-tests:${php_version}"
