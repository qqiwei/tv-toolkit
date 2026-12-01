# PPTV p34a4p 实测档案

苏宁 PPTV 智能电视，Amlogic T952 / Android 5.1.1，固件 LMY47V.20251117。

> **关于 IP**：电视地址由路由器 **DHCP 动态分配**，会变（实测会在 `192.168.1.x` 的
> 不同地址之间变化）。本文出现的 `192.168.1.x` 一律只是**示例**，不要照抄；
> 现用地址用 `tv-sh --status` 查，或先 `lan-scan devices learn <电视IP> --name tv`
> 按 MAC 记住。工具默认 `TV_HOST=auto` 自动发现 + 身份校验，不依赖固定 IP。

## 一句话状态

**无 root，但已拿到 adb shell（uid 2000）并做成开机自恢复**：能静默装应用、
隐藏内置应用、改系统属性/设置；不能改 `/system` 或真正删除系统应用。

## 能力矩阵

| 能力 | 状态 | 手段 | 备注 |
| --- | --- | --- | --- |
| 网络 ADB（5555，免授权） | ✅ | `service.adb.tcp.port=5555` + `ctl.start adbd` | ADB Starter 活着时恢复；被 force-stop 则失效 |
| 静默安装 APK | ✅ | `adb install -r` | 电视端零交互 |
| 推文件 | ✅ | adb push / scp（远端有 rsync 才用 rsync） | 本机无 rsync，实际走 scp |
| 隐藏内置应用 | ✅ | `pm hide`（重启保留、可 `pm unhide`） | 已 hide：newtvad、snisupdate |
| 关闭开机广告 | ⚠️ 已设置待重启验证 | `persist.sys.videoadvert` 等 5 个属性 | 社区同机型验证有效 |
| 修正系统时间 | ✅ | 切换 `auto_time` 0→1 触发 NTP | 断电后每次需重做 |
| SSH（应用身份） | ✅ | SimpleSSHD（2222，公钥免密） | 被杀后 `tv-sh` 会用 adb 自动拉起 |
| root（uid 0） | ❌ | dirtycow 已被内核回补 | 改 `/system`、删系统应用本体都做不到 |
| 替换系统桌面 | ⚠️ 可行但未做 | 装自带 HOME 的应用 → `pm hide com.pptv.launcher` | 一次 hide 多个会让 launcher 崩溃循环，需逐个验证 |
| 网络层广告屏蔽 | ⚠️ 需路由器/DNS 侧处理 | 屏蔽 `hifuntv.com`、`huan.tv`、`ad.hpplay.cn` | 保留 `cibntv.net`、`sdkauth.hpplay.cn`、`vipauth.hpplay.cn`，否则点播/投屏挂 |

## 已部署的组件

| 组件 | 位置 / 入口 | 说明 |
| --- | --- | --- |
| ADB Starter | `com.neo.adbstarter` | 一键工具：确保 3 个 adb 属性 + 必要时 `ctl.start/restart adbd`；判据是 5555 是否 LISTEN，`init.svc.adbd` 仅参考 |
| SimpleSSHD | `org.galexander.sshd`，SSH `:2222` | 应用沙箱 uid `u0_a50`，公钥免密，`onboot=true` 已写 |
| 网络 adb 持久化 | `persist.adb.tcp.port=5555`、`persist.service.adb.enable=1` | 重启后由 ADB Starter 再次 `ctl.start adbd` |
| 已隐藏包 | `com.pptv.newtvad`、`com.pptv.snisupdate` | 广告 / 升级推送 |
| 开机广告属性 | `persist.sys.videoadvert` 等 5 项 = 0 | 待重启验证 |

## 日常操作速查

```bash
# 推文件 / 装应用（通道自动选择）
tv-push x.apk
tv-push file.zip

# 执行命令 / 进 shell（adb 优先，SSH 兜底）
tv-sh 'id'
tv-sh
tv-sh --through=ssh 'id'    # 强制 SSH（应用身份）
tv-sh --through=adb 'pm hide x'  # 强制 adb（需要全权限时）

# SSH 公钥丢失时：用电视屏幕的一次性密码恢复
tools/restore-ssh-key.sh


# 网络 adb 一旦失效（比如恢复出厂后）
tools/adb-bringup.sh

# 一键版 ADB Starter：打开电视上的应用，或从 adb/ssh 显式启动
# adb shell am start --user 0 -n com.neo.adbstarter/.MainActivity
# tv-sh --recover

# 记下电视 MAC（之后 adb/ssh 全关也能按 MAC 定位 IP）
# IP 是 DHCP 动态的，下面的 192.168.1.10 只是示例，换成现查到的地址
lan-scan devices learn <电视IP> --name tv

# 时间不对（断电后常见）
adb shell "settings put global auto_time 0; sleep 2; settings put global auto_time 1; sleep 8; date"

# 精简（逐个 hide，重启验证）
adb shell pm hide <pkg>
```

## 连接问题排查

- **开机后 adb/ssh 都不在，`dumpsys package` 里 `stopped=true`（本机实测根因）**：
  PPTV 电视管家（`com.pptv.tvhousekeeper` / `com.pptv.systemcleanservice`）会按
  `/system/etc/allowbackgroundapp.list` 清理后台，把名单外的应用 force-stop。被 stop 的
  应用收不到 `BOOT_COMPLETED`，但本应用已经没有开机自启；它还碰
  `persist.service.adb.enable`。手动打开前不会恢复。恢复：`tv-sh --recover`
  （显式 Activity + 广播），或 `adb shell am start --user 0 -n com.neo.adbstarter/.MainActivity`。
- **开机后先 `tv-sh --status`**：一条命令看 5555/2222、ADB Starter / SimpleSSHD
  进程、5555 是否监听、adbd 的 init 记录；省得先猜再查。
- **`init.svc.adbd` 显示 `stopping`/`stopped`，但 adb 明明能用**：这是 init 的服务备忘录
  陈旧，不是 adbd 的状态。本机实测：adbd（pid 5903）自分机 27 秒起一直在监听 5555，
  属性却长时间停在 `stopping`，手动 `setprop init.svc.adbd ...` 也没人覆盖它
  （init 只在 start / stop / 回收子进程时写这个值）。判据只看端口：
  `netstat -ln | grep ':5555 .*LISTEN'`，或 `tv-sh --status` 的「5555 监听」一行；
  ADB Starter 1.1 起界面把该属性标成「仅参考」，且端口可用时不会去碰 adbd。
- **`tv-sh` 连 IP 都不打印，直接报"没有发现开着 5555/2222 的设备"**：说明 adb 和
  SimpleSSHD 同时没跑。如果之前执行过 `lan-scan devices learn <IP> --name tv`，
  TV 的 MAC 已缓存，`tv-sh` 仍能按 MAC 定位 IP（见 README 第 8 节「双通道全断」）；
  没 learn 过就用路由器 DHCP / `arp -a` 找 IP，再开 SimpleSSHD。
- **`tv-sh` 退到 SSH 并提示输密码**：不是 root 密码。两种情况：
  1. 电视 IP 被 DHCP 换给了别的设备（本机已遇到：电视从 .9 漂到 .5，.9 是别的机器）
     → 现在 lib.sh 会对缓存/配置地址做身份校验（ADB Starter 在 / 公钥可登），自动重扫
  2. SimpleSSHD 的 `authorized_keys` 丢了 → 它为**每次连接**随机生成一个一次性密码
     （显示在电视屏幕上，用一次失效；无固定密码设置）。恢复：
     `tools/restore-ssh-key.sh`（保持连接的同时输入屏幕密码，自动写回公钥）
- 主通道是 **adb(5555)**，`tv-push` / `tv-sh` 都会优先使用它
- **tv-sh 通道提示**：`· adb(5555) · uid=shell` = 全权限；`· ssh(2222) · 应用身份`
  = 只读为主（`pm install/hide`、`settings`、`am --user 0` 需要 adb）

## 待验证 / 未完成

- [ ] 重启后确认：开机广告消失、`pm hide` 保留、5555 自动恢复
- [ ] 用户自有应用/桌面的静默安装与 HOME 替换（等 APK）
- [ ] 网络层广告：路由器侧屏蔽清单
- [ ] 真正 root：本机内核已回补 dirtycow；仅剩降级刷机 / 线刷路线（高风险）

## 失败路线（留档）

| 路线 | 结果 | 原因 |
| --- | --- | --- |
| dirtycow（CVE-2016-5195） | ❌ | `/proc/self/mem` 写入只落进程私有页，内核已回补；工具已移除（git 历史保留） |
| terminalmanager 配置劫持 | ❌ | deviceType = 序列号第 2 字符 = "1" → 走 HTTPS，默认 TrustManager 拒绝自签证书 |
| RC 远程控制协议（7001/7002） | ❌ | 服务未启动；且只做遥控事件，无命令执行 |
| 一键 root（KingRoot 等） | 未采用 | 闭源，放弃 |
| PPTV 降级刷机 / 线刷 | 未尝试 | 需要旧固件包、有变砖风险，是最后手段 |

## 关键设备指纹

| 项 | 值 |
| --- | --- |
| SoC | Amlogic T952（`amlogicT952`，gxbaby 平台，S905 系） |
| 系统 | Android 5.1.1（SDK 22），内核 3.14.29 aarch64 / 用户态 armeabi-v7a |
| SELinux | Disabled（属性 ACL 极宽松，是本次控制链的前提） |
| ro.secure / ro.debuggable / ro.adb.secure | 1 / 0 / 未设置（adb 无鉴权） |
| 序列号 | P10000000000000000（deviceType 取第 2 字符） |
| 分区 | eMMC 7.28 GB；/system 1.4G(ro)、/data 2.9G、/cache 1.1G |
| 标准 Settings | 已裁掉（com.android.settings 不存在，设置为 PPTV 自研） |

## 参考

- cleanyourtv 同机型报告：`github.com/Gathin23/cleanyourtv` → `docs/devices/pptv-p34a4p.md`
  - 开机广告：`/system/media/settings_video.mp4` + `persist.sys.videoadvert` 等属性
  - 重装看门狗：`com.pptv.search` / `usercenter` / `launcher` 内嵌 MyInstallReceiver
  - 网络层广告域名清单（见上）
- PPTV root 思路：`dnew.cc/index.php/archives/100.html`
- PPTV 官方刷机指导：`ossapp.suning.com/pcoss/dl/ottpkg/pptvrom/shuajizhidao.pdf`
