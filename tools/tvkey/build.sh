#!/usr/bin/env bash
# 构建 tvkey.dex（adb shell 里以 shell 身份常驻注入按键）
set -euo pipefail
SDK="${ANDROID_SDK_ROOT:-/opt/homebrew/share/android-commandlinetools}"
AJ="${SDK}/platforms/android-35/android.jar"
D8="${SDK}/build-tools/35.0.0/d8"
DIR="$(cd "$(dirname "$0")" && pwd)"
OUT="${DIR}/build"
rm -rf "${OUT}"
mkdir -p "${OUT}/classes"
javac -classpath "${AJ}" -d "${OUT}/classes" "${DIR}/Main.java"
"${D8}" --release --output "${OUT}" "${OUT}"/classes/com/neo/tvkey/*.class
mv "${OUT}/classes.dex" "${OUT}/tvkey.dex"
echo "built: ${OUT}/tvkey.dex"
