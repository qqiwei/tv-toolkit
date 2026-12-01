#!/usr/bin/env bash
# 构建 tvhelper.dex（app_process 方式运行，随 SSH 的应用身份执行）
set -euo pipefail
SDK="${ANDROID_SDK_ROOT:-/opt/homebrew/share/android-commandlinetools}"
AJ="${SDK}/platforms/android-35/android.jar"
D8="${SDK}/build-tools/35.0.0/d8"
DIR="$(cd "$(dirname "$0")" && pwd)"
OUT="${DIR}/build"
rm -rf "${OUT}"
mkdir -p "${OUT}/classes"
javac -classpath "${AJ}" -d "${OUT}/classes" "${DIR}/Main.java"
"${D8}" --release --output "${OUT}" "${OUT}"/classes/com/neo/adbstarter/*.class
mv "${OUT}/classes.dex" "${OUT}/tvhelper.dex"
echo "built: ${OUT}/tvhelper.dex"
