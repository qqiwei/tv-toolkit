# tv-toolkit

Android TV / 机顶盒的局域网工具箱。本文按 **从一台没动过的电视开始** 的顺序组织：
初始化拿通道 → 开启网络 ADB → 装常驻助手 → 日常使用。

> 针对机型 **PPTV p34a4p（Amlogic T952 / Android 5.1.1）** 的完整实测记录见
> [`docs/pptv-p34a4p.md`](docs/pptv-p34a4p.md)；换机型时原理可复用，结论需重新验证。

## 流程总览

```
① 装 SimpleSSHD ── 拿到第一个落脚点（应用身份，2222）
        │
② 开网络 ADB ───── 升级到 shell 身份（5555，一次配置长期有效）
        │
③ 装 ADB Starter ─── 一键开 ADB（手动）
        │
④ 日常使用 ─────── 装应用 / 推文件 / 执行命令 / 精简 / 维护
```

---

## 0. 准备工作

**电脑侧**（macOS / Linux）：

- `adb`、`ssh`、`rsync`（macOS 自带后三个；adb 可用 Android SDK platform-tools）
- `expect`（macOS 自带；用于一次性密码引导）
- 可选但推荐：[`lan-scan`](../../lan-scan)（局域网指纹扫描；没装时 tv-sh 退回内置 `nc`
  扫描）。安装：`cd ../../lan-scan && make install`。**强烈建议在通道正常时做一次
  `lan-scan devices learn <电视IP> --name tv`**：记下 MAC 后，即使 adb/ssh 端口全关，
  tv-sh 也能按 MAC 把电视找出来。

**电视侧**：

- 与电脑在同一局域网
- 一个能安装 APK 的途径（仅首次装 SimpleSSHD 时用到）：
  - 当贝市场「远程推送」：电脑浏览器打开电视上的 `IP:5001` 上传 APK，电视上点「打开」
  - U 盘 + 电视的文件管理器
  - 电视自带的应用市场（若有）

**电脑端配置**（可选，先跑通也可以不配）：

```bash
mkdir -p ~/.config/tv-toolkit
cp bin/config.example ~/.config/tv-toolkit/config
```

默认自动发现电视；也可以编辑成固定 IP（见「主机解析」）。

---

## 1. 初始化：建立第一个通道（SimpleSSHD）

这是一切操作的起点：电视上跑一个 sshd，电脑拿到**应用身份**的 shell。

1. **装 SimpleSSHD** 到电视（F-Droid，约 3 MB），打开后点 **Start**
   - 建议在它的设置里把 **Start on Boot** 打开（被系统杀掉后能自启）
2. **恢复公钥免密**（第一次会看到一次性密码）：

   ```bash
   tools/restore-ssh-key.sh
   ```

   脚本会先发起连接并挂住，然后提示你输入 **电视屏幕上显示的一次性密码**；
   输入后它把本机公钥写进 `authorized_keys`，并做一次免密验证。

3. **验证**：

   ```bash
   tv-sh 'id'
   # 此时 adb 还没开，会走 SSH：uid=10050(u0_a50) —— 应用身份
   ```

   此时 `tv-push` 已经有了 ssh 通道，可以推文件了。

> 关于那个密码：SimpleSSHD 只支持公钥认证；当它找不到 `authorized_keys` 时，
> 会**为每一次连接**随机生成一个一次性密码（显示在屏幕上、用一次失效）。
> 没有"固定密码"设置，也没有 root 密码。

---

## 2. 开启网络 ADB（单独一步，有脚本）

网络 ADB 把权限从**应用身份**升级到 **shell 身份（uid 2000）**：
从此可以静默安装、`pm hide`、改系统设置，而且不受"电视杀后台"影响。

```bash
tools/adb-bringup.sh
```

它会：构建 `tvhelper.dex` → scp 到电视 → 以应用身份跑 `app_process` 设置

```
service.adb.tcp.port = 5555
persist.adb.tcp.port = 5555
persist.service.adb.enable = 1
ctl.start adbd
```

→ 然后 `adb connect` 并验证 `adb shell id`（应为 uid=2000）。

**为什么能成**：该 ROM SELinux 关闭、属性 ACL 极宽松，任意应用 uid 都能执行上述
`SystemProperties.set`；且 `ro.adb.secure` 未设置 → adb 无鉴权。

**持久化**：两次 `persist.*` 属性写入后，重启时由 ADB Starter（步骤 3）在服务启动时再次
`ctl.start adbd`。前提是它没有被系统 force-stop；若没装或已被 stop，重启后手动重跑一次
`adb-bringup.sh` 即可。

**安全提醒**：5555 端口无鉴权，仅限可信家庭局域网；不要在公网/公共 Wi-Fi 暴露。

---

## 3. 安装 ADB Starter（推荐）

ADB Starter 是电视上的**一键工具**，不是系统 daemon，也**没有常驻服务**。打开它或点按钮
就执行：写 `service.adb.tcp.port` / `persist.adb.tcp.port` / `persist.service.adb.enable`，
再 `ctl.start adbd`（已在跑但没监听 5555 时用 `ctl.restart`），界面会显示 `adbd` 与
5555 的状态，然后进程就可以退出。

```bash
tv-push dist/adbstarter-release.apk     # 或 adb install -r dist/adbstarter-release.apk
```

- **一键开启网络 ADB**：打开主界面即执行，失败/成功都显示状态。
- **没有开机自启、没有常驻服务**：重启或 adb 再次掉线后，需要手动打开一次应用；
  这是为了彻底去掉 daemon/常驻行为，进程做完事就退出。
- **没有 HTTP/令牌/命令桥**：不再监听 8765，也不申请 `INTERNET` 等权限；需要远程操作时
  走 adb(5555) 或 SSH(2222)。
- 从电脑拉起（**显式启动 Activity 会清掉 `stopped=true`**）：

  ```bash
  adb shell am start --user 0 -n com.neo.adbstarter/.MainActivity
  tv-sh --recover        # 本仓库的交互式封装
  ```

**判据（1.1 起）**：界面把两类信息分开显示，别再拿 `init.svc.adbd` 当状态用。

- **静态配置**（编译期固定、应用负责下发）：端口 `5555` + 三个 adb 属性。
  当前值已是目标值时**不重写**，避免每次点按钮都触发 init 的 `restart adbd`。
- **动态信息**（每次打开现读）：`/proc/net/tcp` 里 5555 是否处于 `LISTEN`、监听 socket
  的 uid、`init.svc.adbd` 原文、探测时间。

只有「5555 真的在 LISTEN」才算可用；`init.svc.adbd` 是 init 自己的备忘录，**仅参考**
（本机实测长期停在 `stopping` 而 adbd 一直正常服务）。端口可用时应用**不碰 adbd**；
不可用时才按记录选 `ctl.start` / `ctl.restart`，是否奏效仍只看重新探测的结果。

手动验证（与界面同一判据）：

```bash
tv-sh --status             # 看「5555 监听 是/否」这一行
tv-sh --through=adb 'id'   # 端到端：输出 uid=2000(shell) 即真通
```

---

## 4. 日常使用：什么时候用哪个工具

| 我想…… | 用什么 | 说明 |
| --- | --- | --- |
| 装/更新应用 | `tv-push app.apk` | adb 通道直接静默安装，电视端零操作 |
| 推文件/目录 | `tv-push file.zip` | adb push；ssh 下远端有 rsync 才用，否则 scp |
| 执行命令 | `tv-sh 'pm list packages'` | adb 优先；adb 不在会自动走 SSH |
| 进交互 shell | `tv-sh` | 同上，通道信息会打印在 stderr |
| 强制某条通道 | `tv-sh --through=adb` / `--through=ssh` | 指定通道不可用时报错，不静默降级 |
| 看两条通道 + 两个应用 | `tv-sh --status` | 端口、ADB Starter / SimpleSSHD 进程、adbd 状态；不执行命令 |
| 一键恢复通道 | `tv-sh --recover` | 先打印要执行的命令，按回车才执行；非交互环境只打印 |
| 精简内置应用 | `tv-sh 'pm hide <pkg>'` | 需要 adb 通道（应用身份做不了）|
| 修系统时间 | 见下 | 断电后时间丢失 |
| 看状态 | `tv-sh --status` | 通道 + 两个应用进程 + adbd |
| ADB 掉了 | 打开电视上的 ADB Starter、`tools/adb-bringup.sh` 或 `tv-sh --recover` | 没有自动恢复，需要手动触发 |

`--through` 的语义：`auto`（默认）adb→ssh 依次尝试；`adb`/`ssh` 强制，
不可用时直接报错并给修复建议——需要全权限（`pm install` 等）时用它确认自己走的是 adb。

```bash
# 修时间（断电后常见：时间回到 2015，TLS 全挂）
adb shell "settings put global auto_time 0; sleep 2; settings put global auto_time 1; sleep 8; date"
```

---

## 5. 主机解析与配置（工具如何找到电视）

`tv-push` / `tv-sh` 共用 `bin/lib.sh` 的同一套解析顺序：

1. `-h <IP>` 参数 / `TV_HOST` 环境变量（设为 `auto` 强制发现）
2. 配置文件 `~/.config/tv-toolkit/config`
3. 缓存 `~/.cache/tv-toolkit/host`
4. 局域网发现：优先调用 `lan-scan`（附带 `bin/lan-scan-tv.conf` 规则，按 JSONL
   读结果；老版本 lan-scan 自动退回 `--json`），否则退回内置 `nc` 扫描。lan-scan
   的结果里优先用 **`"known": "tv"`**（= 用户 `devices learn` 确认过的 MAC，哪怕
   端口全关也能定位），其次是开着 `5555`（adb）的主机。

缓存/配置里的地址会先做**身份校验**（电视上有 ADB Starter，或公钥能免密登入），
所以 DHCP 把某个 IP 换给别的设备后，不会连错机器。

> 注意：内置 `nc` 扫描只探测 `5555` / `2222`。**两条通道同时关闭时，未 learn 过的
> 电视在局域网里是"隐形"的**，扫描必然空手而归，缓存地址也会因身份校验失败而被丢弃。
> 用 `lan-scan devices learn <IP> --name tv` 记下 MAC 后才能自动定位；否则必须自己
> 找 IP 并显式指定（`-h <IP>` / `TV_HOST=<IP>`），见第 8 节"双通道全断"。

| 变量 | 默认 | 说明 |
| --- | --- | --- |
| `TV_HOST` | auto | 电视 IP；`auto` = 自动发现 |
| `TV_ADB_PORT` | 5555 | ADB 端口 |
| `TV_SSH_PORT` | 2222 | SimpleSSHD 端口 |
| `TV_SSH_USER` | root | SSH 用户名（SimpleSSHD 忽略用户名，映射到应用身份） |
| `TV_PUSH_DIR` | /sdcard/Download | ssh 通道目标目录 |
| `TV_SUBNET` | 本机 /24 | 限定扫描网段 |

建议在路由器上给电视做 **DHCP 静态绑定**（MAC ↔ IP），省得地址漂移。

---

## 6. 工具详解（`tools/`）

| 工具 | 用途 | 状态 |
| --- | --- | --- |
| `restore-ssh-key.sh` | 用电视屏幕的一次性密码恢复公钥免密 | ✅ |
| `adb-bringup.sh` | 只有 SSH 时一键开启网络 ADB | ✅ |
| `tvhelper/` | app_process 跑 Java：属性读写、Provider 查询 | ✅ |
| `odex2dex.py` | 从 ART odex 提取内嵌 dex（分析系统应用用） | ✅ |

### restore-ssh-key.sh

先用 `read -r -s` 读密码（或 `TV_SSH_PW_FILE` 供自动化），再用 expect 挂住连接，
在密码提示处发送密码，远程执行：

```sh
echo '<你的公钥>' >> authorized_keys; chmod 600 authorized_keys
```

### adb-bringup.sh

流程：解析主机 → `revive_sshd` → 构建并推送 `tvhelper.dex` → 应用身份
`app_process` 设属性 + `ctl.start adbd` → `adb get-state` 验证。

### tvhelper/Main.java

一个**一次性命令行工具**，不是应用、不是 daemon：编译成 `tvhelper.dex` 后由
`adb-bringup.sh` 推到电视的 SimpleSSHD 目录，用 `app_process` 以**应用身份**运行一次。

- `p key value` / `g key`：读写系统属性（`android.os.SystemProperties`），
  这是 `adb-bringup.sh` 在只有 SSH 时设置 `service.adb.tcp.port`、`ctl.start adbd` 的手段；
- `q authority [table]` / `w authority key value`：用 `ActivityThread.systemMain()`
  拿 Context，查询/写入系统导出的 ContentProvider。

它只在命令执行期间存在，跑完就退出。

### odex2dex.py

厂商 ROM 常把系统应用 dex 编译进 `/system/app/<pkg>/arm/<pkg>.odex`（ELF 包装的 OAT）。
脚本扫描 `dex\n035` magic、校验 `file_size/header_size`、重算 checksum/SHA1；
`--raw` 保留原样供 baksmali（dexdump 会拒绝 OAT 改写过的头部）。

> 早先的 `fake_pptv_server.py`（DNS 劫持假升级服务）和 `dirtycow/`（内核提权）
> 都是失败路线，已从工作区移除；需要考古可看 git 历史。

---

## 7. 权限与现实

| 层级 | 状态 | 能做 |
| --- | --- | --- |
| root (uid 0) | ❌ | 改 `/system`、删系统应用本体都需要它；本机内核已回补 dirtycow |
| adb shell (uid 2000) | ✅ | `install`、`pm hide`、`setprop`、`settings`、`am` |
| 应用 uid | ✅ | SSH（SimpleSSHD）+ ADB Starter |

---

## 8. 常见问题

- **`tv-sh` 走的是哪条通道**：默认 `auto` 先试 adb（uid 2000，权限最大），不可用才退 SSH（应用身份
  uid 10050，读为主）。每次都会在 stderr 打印 `· adb(5555) · uid=shell` 或
  `· ssh(2222) · 应用身份`，一眼可见。应用身份做不了 `pm install` / `pm hide` /
  `settings put` / `am --user 0`——这些要 adb。
- **`tv-sh` 提示要密码**：说明退到了 SSH，且 ① 电视 IP 可能被 DHCP 换给了别的设备
  （有身份校验，会自动重扫）；② `authorized_keys` 丢了 → SimpleSSHD 为**每次连接**
  随机生成一次性密码（屏幕可见、用一次失效）。处理：`tools/restore-ssh-key.sh`。
- **双通道全断：`tv-sh` 报「局域网里没有发现开着 5555(adb) 或 2222(ssh) 的设备」，
  连 IP 都不打印**（全新冷启动、恢复出厂、ADB Starter 被杀后都可能这样）：
  发现只探 `5555`/`2222`，两端口都关时扫不到任何东西，所以**没有 IP 输出是预期行为**，
  不代表电视不在线。按下面顺序手动恢复：

  1. **先找 IP**（别信缓存）：优先 `lan-scan`；如果之前 learn 过，它直接就能报出电视：

     ```bash
     lan-scan devices learn <电视IP> --name tv      # 通道正常时做一次，记住 MAC
     lan-scan --jsonl | grep '"known": "tv"'        # 之后即使端口全关也能找到
     ```

     `lan-scan` 的规则只按**端口**识别，没 learn 过、端口又全关时同样看不见；这时用
     路由器 DHCP 客户端列表 / `arp -a` / ping 网段兜底——ping 得通、MAC 对得上就说明
     电视还在网上。工具不会接受一个身份校验不过的旧地址。
  2. **电视上打开 SimpleSSHD 点 Start**（设置里把 `Start on Boot` 打开）。
  3. **电脑上恢复公钥**（第一次会用到电视屏幕的一次性密码）：

     ```bash
     tools/restore-ssh-key.sh
     ```

  4. **确认 SSH 通道**（应用身份）：

     ```bash
     tv-sh -h <IP> --through=ssh 'id'    # 期望 uid=10050(u0_a50)
     ```

  5. **再开网络 ADB**（此时会用到 `tools/tvhelper` 的 app_process 方式）：

     ```bash
     tools/adb-bringup.sh -h <IP>
     adb -s <IP>:5555 shell id           # 期望 uid=2000(shell)
     ```

  6. **把 ADB Starter 拉回来**（否则下次重启 adb 不会再自动恢复）：

     ```bash
     adb -s <IP>:5555 shell am start --user 0 -n com.neo.adbstarter/.MainActivity
     # 或直接：tv-sh --recover
     # 若提示包不存在：tv-push -h <IP> dist/adbstarter-release.apk
     ```

  顺序不能颠倒：没有 SSH 就无法用应用身份写属性，也就开不了 adb。若 SimpleSSHD 本身
  被删/被禁，只能走首次安装（当贝「远程推送」`IP:5001` 上传 APK 或 U 盘），装好再从第 2 步开始。
- **重启后 adb 没回来**：ADB Starter 现在是**纯手动一键工具**，没有 `BootReceiver`、
  没有常驻服务，重启后不会自己执行。处理：打开电视上的 ADB Starter，或
  `am start --user 0 -n com.neo.adbstarter/.MainActivity`（会清掉 `stopped`）。
  另外 `adbd` 若已以 USB 模式 `running` 但没监听 5555，需要
  `setprop ctl.restart adbd`（应用里会自动判断并重启）。
- **应用被电视管家 `force-stop`（本机实测根因）**：PPTV 的
  `com.pptv.tvhousekeeper` / `com.pptv.systemcleanservice` 会按白名单
  (`/system/etc/allowbackgroundapp.list`) 清理后台，并把不在名单里的应用设成
  `stopped=true`；同时它会碰 `persist.service.adb.enable`。后果：
  - 应用进程被杀，手动打开前不会再运行；
  - 只能显式启动一次：`tv-sh --recover` / `am start --user 0 -n ...`。
  长期对策：宿主侧定时 `tv-sh --recover`，或把应用加进电视的清理白名单。
- **`tv-sh` 刚开机就扫不到电视**：如果在电视还没连上 Wi-Fi 时扫描，ARP 里没有它，
  MAC 缓存也无从下手；等电视联网后再跑 `tv-sh --status`。
- **rsync 报 `mkstemp: Operation not permitted`**：`/sdcard` 是 FUSE，必须带
  `--inplace --no-perms --no-owner --no-group --no-times --omit-dir-times`（脚本已内置）。
  这台电视本身没有 rsync，`tv-push` 会先 `command -v rsync` 探测，探不到就直接走 scp
  （SimpleSSHD 自带 sftp-server，scp 可用）。
- **macOS 上脚本报 `unbound variable`**：自带 bash 3.2 会把 `$VAR` 后紧跟的中文标点
  当成变量名，写脚本统一 `${VAR}`。
- **电视卡在「播控认证」/应用打不开**：检查 Wi-Fi DNS 是否被改成指向某台电脑；改回「自动」。
- **`pm disable-user` 失败**：Android 5.x 用 `pm hide`（重启保留、可 `pm unhide`）。

---

## 9. 构建与相关项目

```bash
export ANDROID_SDK_ROOT=/opt/homebrew/share/android-commandlinetools
./gradlew :adbstarter:assembleRelease
# 普通环境产物：adbstarter/build/outputs/apk/release/adbstarter-release.apk
```

> 若装了用户级 Gradle init 脚本（例如把 build 目录重定向到本地磁盘），
> 产物可能在 `~/.cache/gradle-builds/<项目名>-adbstarter/outputs/apk/release/`。
> 本机就是这种情况；`dist/` 只是本机的**产物暂存目录**（已在 `.gitignore` 里，不会进 git），
> 把 `~/.cache` 里的 APK 复制过去，方便 `tv-push dist/...` 使用。

`local.properties` 按本机 SDK 路径配置（已 gitignore）。

- [lan-scan](../../lan-scan) —— 局域网设备指纹扫描（tv-sh/tv-push 优先调用它做发现）。
  执行 `lan-scan rules install bin/lan-scan-tv.conf` 后，裸 `lan-scan` 也会把电视
  标成 `tv`（规则只是数据：端口 + 证据）。
- 实测设备档案：[`docs/pptv-p34a4p.md`](docs/pptv-p34a4p.md)

---

## 音频转发（用 Mac / 蓝牙耳机听电视）

`bbll-tv` 可以把播放中的音频推到 Mac，Mac 再输出到当前声音设备（可以是蓝牙耳机）。
音画同步由电视端自动测量：接收端回报“正在出声的采样位置”，电视把画面推迟同样的时间。

```bash
tv-audio                 # 已软链到 /opt/homebrew/bin，等同 bin/tv-audio
tv-audio --buffer-ms 60  # 网络好时可以再低一点；-v 看缓冲/引擎状态

# 换机器时手动建软链：
# ln -s "$PWD/bin/tv-audio" /opt/homebrew/bin/tv-audio
```

电视端：右上角用户按钮 →「音频转发（蓝牙耳机）」→ 选择接收端（或手动填 Mac 的 IP）。
协议的细节、发现机制、延迟/微调说明见 [`audio-relay/README.md`](audio-relay/README.md)。

| 文件 | 作用 |
|---|---|
| `bin/tv-audio` | 启动脚本（首次 `swift build`，之后直接跑） |
| `audio-relay/` | SwiftPM 工程：UDP 收流 + 环形缓冲 + AVAudioEngine 输出 + PONG 回报播放头 |

> 只有 macOS 接收端；iPhone 需要独立 App。需要 Xcode Command Line Tools（`swiftc`）。

---

## 终端遥控器（tv-remote）

在 Mac 上直接当电视遥控器，方向键和遥控器一致，OK / 返回 / 菜单 / 电源都有：

```bash
tv-remote              # 交互模式（已软链到 /opt/homebrew/bin）
tv-remote up down ok   # 一次性发几个键，脚本里用
tv-remote -h 192.168.1.10 up
```

| 按键 | 作用 |
|---|---|
| ↑ ↓ ← → | 方向（和遥控器一致） |
| Enter | OK |
| Backspace / Esc | 返回 |
| `m` | 菜单（MENU） |
| `p` | 电源（关机/开机） |
| `h` | 主页 |
| 空格 | 播放/暂停 |
| `+` / `-` | 音量加/减 |
| `0`-`9` | 数字键 |
| `q` / Ctrl-C | 退出 |

实现上不是每次 `adb shell input keyevent`（这台电视上每次要 0.6 秒）：
- 交互模式先推一个 2.5KB 的 `tools/tvkey/tvkey.dex`，用 adb shell 以 shell 身份
  `app_process` 常驻，按键只往它的 stdin 写一行 keycode，注入只要几毫秒；
- 一次性模式（`tv-remote up ok`）直接用 `input keyevent`，稳定、无启动竞态。

> 需要 adb（5555）通；不通时先 `tv-sh --recover`。电源键会真的关/开电视。
