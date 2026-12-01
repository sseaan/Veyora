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

"${HVIGOR}" assembleHap --mode module -p product=default -p buildMode=debug --no-daemon
"${HVIGOR}" assembleHap --mode module -p module=entry@ohosTest -p product=default -p buildMode=debug --no-daemon

"${HDC}" install -r entry/build/default/outputs/default/entry-default-unsigned.hap
"${HDC}" install -r entry/build/default/outputs/ohosTest/entry-ohosTest-unsigned.hap

"${HDC}" shell aa test -b dev.veyora.app -m entry_test -s unittest OpenHarmonyTestRunner -s timeout 60000
