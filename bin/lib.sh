#!/usr/bin/env bash
# tv-toolkit 共享库：配置、局域网发现（adb:5555 / ssh:2222）、主机缓存。
# 由 bin/tv-push 和 bin/tv-sh source，不单独执行。

TV_TOOLKIT_DIR="${XDG_CONFIG_HOME:-${HOME}/.config}/tv-toolkit"
TV_CACHE_DIR="${XDG_CACHE_HOME:-${HOME}/.cache}/tv-toolkit"
TV_TOOLKIT_BIN="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Fingerprint rule for lan-scan >= 0.2; data only, never executed.
TV_LAN_SCAN_RULE="${TV_TOOLKIT_BIN}/lan-scan-tv.conf"

load_tv_config() {
  local conf="${TV_TOOLKIT_CONFIG:-${TV_TOOLKIT_DIR}/config}"
  [ -f "${conf}" ] || return 0
  # 先记下环境变量，配置文件里同名变量不得覆盖它们（env > config）
  local env_host="${TV_HOST-}" env_port="${TV_SSH_PORT-}" env_user="${TV_SSH_USER-}" \
        env_dir="${TV_PUSH_DIR-}" env_adb="${TV_ADB_PORT-}" env_subnet="${TV_SUBNET-}"
  # shellcheck source=/dev/null
  . "${conf}"
  [ -n "${env_host}" ]   && TV_HOST="${env_host}"
  [ -n "${env_port}" ]   && TV_SSH_PORT="${env_port}"
  [ -n "${env_user}" ]   && TV_SSH_USER="${env_user}"
  [ -n "${env_dir}" ]    && TV_PUSH_DIR="${env_dir}"
  [ -n "${env_adb}" ]    && TV_ADB_PORT="${env_adb}"
  [ -n "${env_subnet}" ] && TV_SUBNET="${env_subnet}"
  return 0
}

load_tv_config

# TV_HOST 设为 auto/discover/scan 表示强制局域网发现
TV_HOST_CFG="${TV_HOST:-}"
case "${TV_HOST_CFG}" in
  auto|discover|scan|AUTO|"") TV_HOST_CFG="" ;;
esac

SSH_PORT="${TV_SSH_PORT:-2222}"
SSH_USER="${TV_SSH_USER:-root}"
REMOTE_DIR="${TV_PUSH_DIR:-/sdcard/Download}"
ADB_PORT="${TV_ADB_PORT:-5555}"

port_open() {  # port_open HOST PORT
  if command -v nc >/dev/null 2>&1; then
    nc -z -G 2 "$1" "$2" >/dev/null 2>&1
  else
    (exec 3<>"/dev/tcp/$1/$2") 2>/dev/null
  fi
}

find_adb() {
  if [ -n "${TV_ADB:-}" ] && [ -x "${TV_ADB}" ]; then echo "${TV_ADB}"; return 0; fi
  local cand
  for cand in "$(command -v adb 2>/dev/null)" \
              /opt/homebrew/share/android-commandlinetools/platform-tools/adb \
              "${HOME}/Library/Android/sdk/platform-tools/adb" \
              "${HOME}/.local/bin/adb" /usr/local/bin/adb; do
    [ -n "${cand}" ] && [ -x "${cand}" ] && { echo "${cand}"; return 0; }
  done
  return 1
}

is_apk() {
  case "$1" in
    *.apk|*.APK|*.Apk) return 0 ;;
    *) return 1 ;;
  esac
}

adb_ready() {  # adb_ready HOST → 设置 ADB_BIN/ADB_SERIAL，连接成功返回 0
  [ -n "${ADB_BIN}" ] || return 1
  port_open "$1" "${ADB_PORT}" || return 1
  "${ADB_BIN}" connect "$1:${ADB_PORT}" >/dev/null 2>&1 || return 1
  [ "$("${ADB_BIN}" -s "$1:${ADB_PORT}" get-state 2>/dev/null)" = "device" ]
}

revive_sshd() {  # revive_sshd HOST → 用 adb 远程拉起 SimpleSSHD（若在运行）
  port_open "$1" "${SSH_PORT}" && return 0
  ADB_BIN="$(find_adb)" || return 1
  port_open "$1" "${ADB_PORT}" || return 1
  "${ADB_BIN}" connect "$1:${ADB_PORT}" >/dev/null 2>&1 || return 1
  "${ADB_BIN}" -s "$1:${ADB_PORT}" shell \
    'am broadcast --user 0 -n org.galexander.sshd/.StartReceiver -a org.galexander.sshd.START' \
    >/dev/null 2>&1
  local i
  for i in 1 2 3 4 5 6 7 8 9 10; do
    sleep 0.6
    port_open "$1" "${SSH_PORT}" && return 0
  done
  return 1
}

tv_local_prefixes() {  # 本机所在 IPv4 /24
  ifconfig 2>/dev/null | awk '/inet / {print $2}' \
    | awk -F. '
        $1==192 && $2==168 {print $1"."$2"."$3}
        $1==10             {print $1"."$2"."$3}
        $1==172 && ($2+0)>=16 && ($2+0)<=31 {print $1"."$2"."$3}' \
    | sort -u
}

tv_discover() {  # 打印局域网里开着 adb/ssh 端口的主机（每行一个 IP，adb 主机优先）
  local tmp p ip
  tmp="$(mktemp)"
  if command -v lan-scan >/dev/null 2>&1; then
    local args=(--ports="${ADB_PORT},${SSH_PORT}")
    [ -n "${TV_SUBNET:-}" ] && args+=(--subnet "${TV_SUBNET}")
    if [ -f "${TV_LAN_SCAN_RULE}" ]; then
      # lan-scan >= 0.2：带规则 + JSONL（每行一个对象）。老版本不认识这两个
      # 参数，退回原来的 --json。
      lan-scan --rules "${TV_LAN_SCAN_RULE}" --jsonl "${args[@]}" > "${tmp}" 2>/dev/null \
        || lan-scan --json "${args[@]}" > "${tmp}" 2>/dev/null \
        || true
    else
      lan-scan --json "${args[@]}" > "${tmp}" 2>/dev/null || true
    fi
    # `devices learn` 过的设备按 MAC 命中：即使 adb/ssh 端口都关着，
    # 只要它还在二层网段（ARP 可见）就能定位到 IP。
    local known="${tmp}.known"
    sed -n 's/.*"ip": "\([^"]*\)".*"known": "tv".*/\1/p' "${tmp}" | sort -u > "${known}"
    # 优先只保留 adb 端口上的主机；都没有时再退到任意命中端口。
    sed -n 's/.*"ip": "\([^"]*\)".*"port": '"${ADB_PORT}"'.*/\1/p' "${tmp}" \
      | sort -u > "${tmp}.adb"
    if [ -s "${known}" ]; then
      # MAC 确认过的电视优先，后面再补 adb 主机；重复地址只留一个。
      { cat "${known}"; if [ -s "${tmp}.adb" ]; then cat "${tmp}.adb"; fi; } \
        | awk '!seen[$0]++' > "${tmp}.pick"
    elif [ -s "${tmp}.adb" ]; then
      mv "${tmp}.adb" "${tmp}.pick"
    else
      sed -n 's/.*"ip": "\([^"]*\)".*/\1/p' "${tmp}" | sort -u > "${tmp}.pick"
    fi
    mv "${tmp}.pick" "${tmp}"
    rm -f "${tmp}.adb" "${known}"
    sed '/^$/d' "${tmp}"
    rm -f "${tmp}"
    return 0
  fi
  for p in $(tv_local_prefixes); do
    seq 1 254 | PREFIX="${p}" ADB_PORT="${ADB_PORT}" SSH_PORT="${SSH_PORT}" \
      xargs -P 64 -I@ bash -c '
        h="${PREFIX}.@"
        if nc -z -G 1 "${h}" "${ADB_PORT}" >/dev/null 2>&1 || nc -z -G 1 "${h}" "${SSH_PORT}" >/dev/null 2>&1; then
          echo "${h}"
        fi
      ' >> "${tmp}"
  done
  sort -u "${tmp}"
  rm -f "${tmp}"
}

tv_identity_state() {  # 输出 ours / foreign / unknown
  local h="$1" bin
  bin="$(find_adb)" || { echo unknown; return; }
  port_open "$h" "${ADB_PORT}" || { echo unknown; return; }
  "$bin" connect "$h:${ADB_PORT}" >/dev/null 2>&1 || { echo unknown; return; }
  [ "$("$bin" -s "$h:${ADB_PORT}" get-state 2>/dev/null)" = "device" ] || { echo unknown; return; }
  if "$bin" -s "$h:${ADB_PORT}" shell pm list packages 2>/dev/null | grep -q "com.neo.adbstarter"; then
    echo ours
  else
    echo foreign
  fi
}

tv_ssh_key_ok() {  # 公钥能免密登入 → 基本可以确认是我们的电视
  command -v ssh >/dev/null 2>&1 || return 1
  ssh -p "${SSH_PORT}" -o BatchMode=yes -o ConnectTimeout=3 \
      -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
      "${SSH_USER}@$1" true 2>/dev/null
}

tv_known_tv() {  # 主机是否确认为我们的电视
  local st
  st="$(tv_identity_state "$1")"
  [ "$st" = "ours" ] && return 0
  [ "$st" = "foreign" ] && return 1
  tv_ssh_key_ok "$1"
}

tv_cached_host() {
  local f="${TV_CACHE_DIR}/host" h
  [ -f "${f}" ] || return 0
  h="$(head -n1 "${f}" 2>/dev/null | tr -d '[:space:]')"
  [ -n "${h}" ] && echo "${h}"
  return 0
}

tv_remember_host() {
  mkdir -p "${TV_CACHE_DIR}" 2>/dev/null || return 0
  printf '%s\n' "$1" > "${TV_CACHE_DIR}/host" 2>/dev/null || true
}

# tv_resolve [explicit_host] [verify_port]
# verify_port 可为具体端口或 "auto"（5555 或 2222 任一开放即可）
# 结果：TV_IP + TV_SRC（来源：参数/配置/缓存/扫描）
tv_resolve() {
  local explicit="${1:-}" verify_port="${2:-auto}" found n c

  tv_host_alive() {  # 内部函数：主机是否可达
    if [ "${verify_port}" = "auto" ]; then
      port_open "${TV_IP}" "${ADB_PORT}" || port_open "${TV_IP}" "${SSH_PORT}"
    else
      port_open "${TV_IP}" "${verify_port}"
    fi
  }

  TV_IP=""
  TV_SRC=""

  if [ -n "${explicit}" ]; then
    TV_IP="${explicit}"; TV_SRC="参数"
  elif [ -n "${TV_HOST_CFG}" ]; then
    TV_IP="${TV_HOST_CFG}"; TV_SRC="配置"
  fi

  if [ -n "${TV_IP}" ]; then
    if tv_host_alive; then
      # -h 由用户指定时直接信任；配置/缓存需要身份校验，避免 DHCP 换 IP 后连错设备
      if [ "${TV_SRC}" = "参数" ] || tv_known_tv "${TV_IP}"; then
        tv_remember_host "${TV_IP}"
        return 0
      fi
      echo "· ${TV_SRC} 里的 ${TV_IP} 不像目标电视（IP 可能被 DHCP 换给别人了），重新扫描…" >&2
      TV_IP=""
    else
      echo "· ${TV_SRC} 指定的电视 ${TV_IP} 不可达，尝试局域网发现…" >&2
      TV_IP=""
    fi
  fi

  c="$(tv_cached_host)"
  if [ -n "${c}" ]; then
    TV_IP="${c}"
    if tv_host_alive && tv_known_tv "${TV_IP}"; then
      TV_SRC="缓存"
      return 0
    fi
    TV_IP=""
  fi

  echo "· 正在扫描局域网（adb:${ADB_PORT} / ssh:${SSH_PORT}）…" >&2
  found="$(tv_discover)"
  # 优先只保留身份确认过的设备（ADB Starter 在 / 公钥可登）
  if [ -n "${found}" ]; then
    local verified="" h
    for h in ${found}; do
      tv_known_tv "$h" && verified="${verified}${h}
"
    done
    [ -n "${verified}" ] && found="$(printf '%s' "${verified}" | sed '/^$/d')"
  fi
  n="$(printf '%s' "${found}" | grep -c . || true)"
  if [ "${n}" -eq 1 ]; then
    TV_IP="$(printf '%s' "${found}" | head -n1)"
    TV_SRC="扫描"
    tv_remember_host "${TV_IP}"
    return 0
  elif [ "${n}" -gt 1 ]; then
    echo "发现多台设备，请用 -h <IP> 指定其中一台：" >&2
    printf '  %s\n' "${found}" >&2
    exit 2
  fi

  echo "" >&2
  echo "✘ 局域网里没有发现开着 ${ADB_PORT}(adb) 或 ${SSH_PORT}(ssh) 的设备。" >&2
  echo "  先在电视上开启任一通道（网络 adb / SimpleSSHD），或用 -h <IP> 手动指定。" >&2
  exit 2
}
