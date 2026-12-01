#!/usr/bin/env bash
# Builds, installs and runs the ArkTS fixture tests on a connected device/emulator.
#
#   ./Scripts/test.sh
set -euo pipefail

DEVECO_HOME="${DEVECO_HOME:-/Applications/DevEco-Studio.app}"
SDK_HOME="${DEVECO_HOME}/Contents/sdk"
HVIGOR="${DEVECO_HOME}/Contents/tools/hvigor/bin/hvigorw"
HDC="${SDK_HOME}/default/openharmony/toolchains/hdc"

export DEVECO_SDK_HOME="${SDK_HOME}"
export JAVA_HOME="${DEVECO_HOME}/Contents/jbr/Contents/Home"
export PATH="${DEVECO_HOME}/Contents/tools/node/bin:${JAVA_HOME}/bin:${SDK_HOME}/default/openharmony/toolchains:${PATH}"

cd "$(dirname "$0")/.."

"$(dirname "$0")/setup-signing.sh"

"${HVIGOR}" assembleHap --mode module -p product=default -p buildMode=debug --no-daemon
"${HVIGOR}" assembleHap --mode module -p module=entry@ohosTest -p product=default -p buildMode=debug --no-daemon

APP_HAP="entry/build/default/outputs/default/entry-default-signed.hap"
TEST_HAP="entry/build/default/outputs/ohosTest/entry-ohosTest-signed.hap"
if [[ ! -f "${TEST_HAP}" ]]; then
  TEST_HAP="entry/build/default/outputs/ohosTest/entry-ohosTest-unsigned.hap"
fi
"${HDC}" install -r "${APP_HAP}"
"${HDC}" install -r "${TEST_HAP}"

"${HDC}" shell aa test -b dev.veyora.app -m entry_test -s unittest OpenHarmonyTestRunner -s timeout 60000
