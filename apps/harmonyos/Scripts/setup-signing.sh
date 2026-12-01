#!/usr/bin/env bash
# Generates the local debug signing material used by build-profile.json5.
#
# The HarmonyOS SDK ships OpenHarmony debug keys and a profile template. We sign
# a profile for this bundle with them, so `./Scripts/build.sh` produces an
# installable signed HAP without a Huawei developer account.
#
#   ./Scripts/setup-signing.sh
#
# Files are written to .sign/ (gitignored). The same SDK material is public, but
# a real device may still require a Huawei-issued profile; in that case use
# DevEco's automatic signing instead and point build-profile.json5 at it.
set -euo pipefail

DEVECO_HOME="${DEVECO_HOME:-/Applications/DevEco-Studio.app}"
SDK_LIB="${DEVECO_HOME}/Contents/sdk/default/openharmony/toolchains/lib"
JAVA="${DEVECO_HOME}/Contents/jbr/Contents/Home/bin/java"
KEYTOOL="${DEVECO_HOME}/Contents/jbr/Contents/Home/bin/keytool"
SIGN_TOOL="${SDK_LIB}/hap-sign-tool.jar"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SIGN_DIR="${ROOT}/.sign"

PASSWORD="123456"
APP_ALIAS="openharmony application release"
PROFILE_ALIAS="openharmony application profile debug"

if [[ ! -f "${SIGN_TOOL}" ]]; then
  echo "hap-sign-tool.jar not found under ${SDK_LIB}" >&2
  echo "Install DevEco Studio or set DEVECO_HOME." >&2
  exit 1
fi

mkdir -p "${SIGN_DIR}"

# Bundle name lives in AppScope/app.json5; keep the profile in sync with it.
BUNDLE="$(sed -n 's/.*"bundleName"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "${ROOT}/AppScope/app.json5" | head -n 1)"
if [[ -z "${BUNDLE}" ]]; then
  echo "could not read bundleName from AppScope/app.json5" >&2
  exit 1
fi

cp -f "${SDK_LIB}/OpenHarmony.p12" "${SIGN_DIR}/OpenHarmony.p12"
cp -f "${SDK_LIB}/OpenHarmonyProfileDebug.pem" "${SIGN_DIR}/OpenHarmonyProfileDebug.pem"

python3 - "${SDK_LIB}/UnsgnedDebugProfileTemplate.json" "${SIGN_DIR}/profile.json" "${BUNDLE}" <<'PY'
import json
import sys
import time

template_path, output_path, bundle = sys.argv[1], sys.argv[2], sys.argv[3]
with open(template_path, "r", encoding="utf-8") as handle:
    profile = json.load(handle)
profile["bundle-info"]["bundle-name"] = bundle
now = int(time.time())
profile["validity"] = {"not-before": now - 86400, "not-after": now + 10 * 365 * 86400}
with open(output_path, "w", encoding="utf-8") as handle:
    json.dump(profile, handle, ensure_ascii=False, indent=2)
    handle.write("\n")
PY

"${JAVA}" -jar "${SIGN_TOOL}" sign-profile \
  -mode localSign \
  -keyAlias "${PROFILE_ALIAS}" \
  -keyPwd "${PASSWORD}" \
  -profileCertFile "${SIGN_DIR}/OpenHarmonyProfileDebug.pem" \
  -inFile "${SIGN_DIR}/profile.json" \
  -signAlg SHA256withECDSA \
  -keystoreFile "${SIGN_DIR}/OpenHarmony.p12" \
  -keystorePwd "${PASSWORD}" \
  -outFile "${SIGN_DIR}/veyora.p7b" >/dev/null

"${KEYTOOL}" -exportcert -rfc \
  -alias "${APP_ALIAS}" \
  -keystore "${SIGN_DIR}/OpenHarmony.p12" \
  -storetype PKCS12 \
  -storepass "${PASSWORD}" \
  -file "${SIGN_DIR}/veyora.cer" >/dev/null

echo "signing material ready for ${BUNDLE}: ${SIGN_DIR}"
