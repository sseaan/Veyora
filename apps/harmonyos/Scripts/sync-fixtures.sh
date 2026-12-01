#!/usr/bin/env bash
# Copies the shared cross-platform fixtures into the app's rawfile directory so
# the ArkTS tests read the same bytes as the Go and Swift suites.
set -euo pipefail

cd "$(dirname "$0")/../../.."
ROOT="$(pwd)"
TARGET="${ROOT}/apps/harmonyos/entry/src/main/resources/rawfile/fixtures"

rm -rf "${TARGET}"
mkdir -p "${TARGET}/sync" "${TARGET}/stats" "${TARGET}/domain" "${TARGET}/file-sync" "${TARGET}/steam"
cp tests/fixtures/sync/*.json "${TARGET}/sync/"
cp tests/fixtures/stats/*.json "${TARGET}/stats/"
cp tests/fixtures/domain/*.json "${TARGET}/domain/"
cp tests/fixtures/file-sync/*.json "${TARGET}/file-sync/"
cp tests/fixtures/steam/*.json "${TARGET}/steam/"
echo "fixtures synced to apps/harmonyos/entry/src/main/resources/rawfile/fixtures"
