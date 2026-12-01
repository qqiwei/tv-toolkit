#!/usr/bin/env bash
# restore-ssh-key.sh —— 用 SimpleSSHD 的一次性密码恢复公钥免密登录
#
# 原理：SimpleSSHD 只支持公钥认证；找不到 authorized_keys 时，会为**每一次连接**
# 随机生成一个一次性密码并显示在电视屏幕上。所以必须先发起连接并保持住，
# 再读屏幕上的密码输入，本脚本会把本机公钥写回 authorized_keys。
#
# 用法:
#   tools/restore-ssh-key.sh
#   tools/restore-ssh-key.sh -h <电视IP> -p 2222 -k ~/.ssh/id_ed25519.pub
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../bin/lib.sh
. "$DIR/../bin/lib.sh"

HOST=""
KEY="${HOME}/.ssh/id_ed25519.pub"
while [ $# -gt 0 ]; do
  case "$1" in
    -h) HOST="$2"; shift 2 ;;
    -p) SSH_PORT="$2"; shift 2 ;;
    -k) KEY="$2"; shift 2 ;;
    --help|-?) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "未知参数: $1" >&2; exit 1 ;;
  esac
done

[ -f "$KEY" ] || { echo "公钥不存在: $KEY"; exit 1; }
command -v expect >/dev/null || { echo "需要 expect（macOS 自带）"; exit 1; }

if [ -n "$HOST" ]; then
  TV_IP="$HOST"
else
  tv_resolve "" auto
fi

echo "· 连接 ${TV_IP}:${SSH_PORT}，随后请在电视屏幕上读取一次性密码…"
TV_SSH_KEY="$(cat "$KEY")" \
expect -f /dev/stdin "$TV_IP" "$SSH_PORT" "${SSH_USER}" <<'EXPECT'
set host [lindex $argv 0]
set port [lindex $argv 1]
set user [lindex $argv 2]
set timeout 240
spawn ssh -p $port -o StrictHostKeyChecking=accept-new $user@$host \
  "echo '$env(TV_SSH_KEY)' >> authorized_keys; chmod 600 authorized_keys; echo KEY_INSTALLED"
expect {
  -re "(?i)password" {
    if {[info exists env(TV_SSH_PW_FILE)] && $env(TV_SSH_PW_FILE) ne ""} {
      send_user "\n把电视屏幕上的密码写入 $env(TV_SSH_PW_FILE)（最长等 4 分钟）…\n"
      set pw ""
      for {set i 0} {$i < 120} {incr i} {
        if {[file exists $env(TV_SSH_PW_FILE)]} {
          set fh [open $env(TV_SSH_PW_FILE) r]
          set pw [string trim [read $fh]]
          close $fh
          if {$pw ne ""} break
        }
        after 2000
      }
      if {$pw eq ""} { puts "\n没有收到密码"; exit 4 }
      send -- "$pw\r"
    } else {
      send_user "\n电视屏幕上显示的一次性密码（直接输入）: "
      expect_user -re "(.*)\r?\n"
      send -- "$expect_out(1,string)\r"
    }
    exp_continue
  }
  "KEY_INSTALLED" { exp_continue }
  eof {}
  timeout { puts "\n超时：电视屏幕上没有生成密码？（SimpleSSHD 是否在运行）"; exit 3 }
}
EXPECT

echo "· 验证免密登录…"
if ssh -p "${SSH_PORT}" -o BatchMode=yes -o ConnectTimeout=5 \
     -o StrictHostKeyChecking=accept-new "${SSH_USER}@${TV_IP}" 'echo KEY_OK' 2>/dev/null | grep -q KEY_OK; then
  echo "✔ 公钥已生效，以后 ${TV_IP} 免密登录"
else
  echo "✘ 免密验证失败（检查密码是否正确、authorized_keys 权限）" >&2
  exit 1
fi
