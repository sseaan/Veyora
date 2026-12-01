#!/usr/bin/env bash
# Builds the Veyora HarmonyOS HAP with the hvigor bundled in DevEco Studio.
#
#   ./Scripts/build.sh          # debug
#   ./Scripts/build.sh release  # release
set -euo pipefail

DEVECO_HOME="${DEVECO_HOME:-/Applications/DevEco-Studio.app}"
SDK_HOME="${DEVECO_HOME}/Contents/sdk"
HVIGOR="${DEVECO_HOME}/Contents/tools/hvigor/bin/hvigorw"

export DEVECO_SDK_HOME="${SDK_HOME}"
export JAVA_HOME="${DEVECO_HOME}/Contents/jbr/Contents/Home"
export PATH="${DEVECO_HOME}/Contents/tools/node/bin:${JAVA_HOME}/bin:${SDK_HOME}/default/openharmony/toolchains:${PATH}"

MODE="${1:-debug}"
cd "$(dirname "$0")/.."

# Signing material is local (.sign/) and cheap to regenerate.
"$(dirname "$0")/setup-signing.sh"

"${HVIGOR}" assembleHap --mode module -p product=default -p buildMode="${MODE}" --no-daemon
echo "HAP (signed): entry/build/default/outputs/default/entry-default-signed.hap"
