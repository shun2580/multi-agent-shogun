#!/usr/bin/env bash
# Runs this product's checks: tests, type check, format check, build.
#
#   scripts/ci/test.sh
#
# product: replace everything below "set -euo pipefail" with this product's commands. Install only what the
# tracked lock files name. Until then this script fails, so that an empty "ci" check never passes.
#
# The test results go to JUnit XML: write one or more *.xml files into test-results/ at the root of the repository (the
# root is two levels above this file; do not use a path that depends on the working directory). scripts/ci/check-test-count.sh
# counts the <testcase> elements that have no <skipped> child, and fails the "ci" check when none was executed, when one
# was skipped, or when fewer were executed than at the base commit. Several tools print "no tests" or skip and exit 0, so
# the exit status is not enough.
# The same script runs at the base commit of a pull request (to count its tests), so it must work in any checkout of
# the repository and must not depend on a file that is not tracked.
# Ways to write the XML (the exit status is the tool's own: keep set -e on). Create the directory first
# (mkdir -p test-results): bats and node do not:
#   bats       bats --report-formatter junit --output test-results tests/
#   pytest     python3 -m pytest --junitxml=test-results/pytest.xml
#   Node.js    node --test --test-reporter=junit --test-reporter-destination=test-results/node.xml
#   Go         gotestsum --junitfile test-results/go.xml ./...   (go test has no JUnit output of its own)
#   PHPUnit    vendor/bin/phpunit --log-junit test-results/phpunit.xml
# Keep test-results/ out of the repository (.gitignore).
#
# Exit status: 0 every check passed; non-zero otherwise.
set -euo pipefail

echo "::error::test: scripts/ci/test.sh holds no checks yet; write this product's checks into it"
exit 1
