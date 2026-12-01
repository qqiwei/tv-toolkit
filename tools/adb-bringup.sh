#!/usr/bin/env bash
# 在只有 SSH（应用身份）通道时，开启电视的网络 ADB（5555）。
#
# 原理（实测于 PPTV p34a4p / Android 5.1）：
#   该 ROM SELinux 关闭、属性 ACL 极宽松，任意应用 uid 都能：
#     setprop service.adb.tcp.port 5555
#     setprop ctl.start adbd          （即 SystemProperties.set("ctl.start","adbd")）
#   且 ro.adb.secure 未设置 → adbd 无鉴权。
#
# 用法：先 `tv-sh` 可用（此时会走 SSH，SimpleSSHD 在跑），然后：
#   tools/adb-bringup.sh [-h IP]
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../bin/lib.sh
. "${DIR}/../bin/lib.sh"

TV_HELPER_DEX="${DIR}/tvhelper/build/tvhelper.dex"
REMOTE_DIR="/data/data/org.galexander.sshd/files"

CLI_HOST=""
[ "${1:-}" = "-h" ] && { CLI_HOST="$2"; }

if [ ! -f "${TV_HELPER_DEX}" ]; then
  echo "· 构建 tvhelper.dex …"
  bash "${DIR}/tvhelper/build.sh"
fi

tv_resolve "${CLI_HOST}" auto
revive_sshd "${TV_IP}" || true
port_open "${TV_IP}" "${SSH_PORT}" || { echo "✘ SSH(${SSH_PORT}) 不可用" >&2; exit 1; }

echo "· 推送 helper 到 ${TV_IP} …"
scp -P "${SSH_PORT}" -o StrictHostKeyChecking=accept-new \
  "${TV_HELPER_DEX}" "${SSH_USER}@${TV_IP}:${REMOTE_DIR}/tvhelper.dex" >/dev/null

echo "· 设置网络 ADB 属性 …"
ssh -p "${SSH_PORT}" -o StrictHostKeyChecking=accept-new "${SSH_USER}@${TV_IP}" "
  CP=${REMOTE_DIR}/tvhelper.dex
  CLASSPATH=\${CP} app_process /system/bin com.neo.adbstarter.Main p persist.adb.tcp.port 5555
  CLASSPATH=\${CP} app_process /system/bin com.neo.adbstarter.Main p service.adb.tcp.port 5555
  CLASSPATH=\${CP} app_process /system/bin com.neo.adbstarter.Main p persist.service.adb.enable 1
  CLASSPATH=\${CP} app_process /system/bin com.neo.adbstarter.Main p ctl.start adbd
" 2>/dev/null | grep -E "set done|ERR" || true

sleep 3
ADB_BIN="$(find_adb)" || { echo "· 属性已设置；本机没有 adb 二进制可验证" ; exit 0; }
"${ADB_BIN}" connect "${TV_IP}:${ADB_PORT}" >/dev/null 2>&1 || true
if [ "$("${ADB_BIN}" -s "${TV_IP}:${ADB_PORT}" get-state 2>/dev/null)" = "device" ]; then
  echo "✔ 网络 ADB 已开启：${TV_IP}:${ADB_PORT}（uid=$("${ADB_BIN}" -s "${TV_IP}:${ADB_PORT}" shell id | head -1)）"
else
  echo "✘ adb 未连上；检查电视是否允许 adbd / 端口占用" >&2
  exit 1
fi
