#!/usr/bin/env bash
# Runs this product's checks: tests, type check, format check, build.
#
#   scripts/ci/test.sh
#
# product: replace everything below "set -euo pipefail" with this product's commands. Install only what the
# tracked lock files name. Until then this script fails, so that an empty "ci" check never passes.
#
# Exit status: 0 every check passed; non-zero otherwise.
set -euo pipefail

echo "::error::test: scripts/ci/test.sh holds no checks yet; write this product's checks into it"
exit 1
