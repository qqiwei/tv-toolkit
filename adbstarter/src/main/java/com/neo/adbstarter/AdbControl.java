package com.neo.adbstarter;

import java.lang.reflect.Method;

/**
 * 执行与报告。
 *
 * 静态 / 动态刻意分开：
 *   静态配置 = {@link AdbConfig}：端口、属性名、等待时长；本类把它写进系统属性，幂等。
 *   动态信息 = {@link AdbProbe}：端口监听状态、监听 socket 的 uid、init 记录；每次执行现场读。
 *
 * 判据只有一条：/proc/net/tcp[*] 里本端口处于 LISTEN 才算"网络 ADB 可用"。
 * init.svc.adbd 只随报告打印，可能是陈旧值（实测在这台 ROM 上长期停在 stopping），
 * 永远不参与"可用/不可用"的判断，也不参与"要不要重启 adbd"的判断——后者看的是探测结果。
 */
final class AdbControl {

    private AdbControl() {
    }

    static String ensureNetworkAdb() {
        StringBuilder out = new StringBuilder();
        try {
            String config = applyConfig();

            AdbProbe.Snapshot s = AdbProbe.probe(AdbConfig.TCP_PORT, get(AdbConfig.PROP_INIT_STATE));
            String action = "未执行（端口已可用，不碰 adbd）";
            if (!s.listening) {
                action = recover(s);
                // 动作是否生效只看重新探测，不看 init 记录
                s = AdbProbe.probe(AdbConfig.TCP_PORT, get(AdbConfig.PROP_INIT_STATE));
            }

            out.append(verdict(s)).append('\n');
            out.append('\n').append(config);
            out.append('\n').append(runtime(s, action));
        } catch (Throwable t) {
            out.append("执行失败: ").append(t).append('\n');
        }
        return out.toString();
    }

    // ---------------------------------------------------------------- 静态配置

    /** 把目标值写进属性；只在当前值与目标不同时才写，避免每次都触发 init 的 restart adbd。 */
    private static String applyConfig() {
        StringBuilder sb = new StringBuilder("── 静态配置（目标值）──\n");
        sb.append(ensure(AdbConfig.PROP_SERVICE_TCP_PORT, String.valueOf(AdbConfig.TCP_PORT)));
        sb.append(ensure(AdbConfig.PROP_PERSIST_TCP_PORT, String.valueOf(AdbConfig.TCP_PORT)));
        sb.append(ensure(AdbConfig.PROP_PERSIST_ENABLE, "1"));
        return sb.toString();
    }

    private static String ensure(String key, String want) {
        String now = get(key);
        if (want.equals(now)) {
            return key + " = " + want + "（已是目标值，未重写）\n";
        }
        boolean ok = set(key, want);
        if (ok) {
            return key + " = " + want + "（已写入，原值 " + display(now) + "）\n";
        }
        return key + " = " + want + "（写入失败）\n";
    }

    // ---------------------------------------------------------------- 动态信息

    private static String verdict(AdbProbe.Snapshot s) {
        StringBuilder sb = new StringBuilder();
        if (!s.listening) {
            sb.append("结果  ✘ 5555 未监听，网络 ADB 不可用\n");
            sb.append("依据  /proc/net/tcp 中没有该端口的 LISTEN 项");
        } else if (s.socketUid == AdbConfig.UID_SHELL) {
            sb.append("结果  ✔ 网络 ADB 可用\n");
            sb.append("依据  5555 处于 LISTEN，socket uid=2000（shell/adbd）");
        } else {
            sb.append("结果  ⚠ 5555 在监听，但不一定是 adbd\n");
            sb.append("依据  socket uid=").append(s.socketUid).append("（预期 ").append(AdbConfig.UID_SHELL)
              .append("），可能被别的进程占用");
        }
        return sb.toString();
    }

    private static String runtime(AdbProbe.Snapshot s, String action) {
        StringBuilder sb = new StringBuilder("── 动态信息（本次现读）──\n");
        sb.append("探测时间   ").append(s.probedAtText()).append('\n');
        sb.append("5555 监听  ").append(s.listening ? "是" : "否").append('\n');
        sb.append("socket uid ").append(s.listening ? String.valueOf(s.socketUid) : "-").append('\n');
        sb.append("init 记录  ").append(display(s.initState)).append("（仅参考，不作判据）\n");
        if (s.initRecordLooksStale()) {
            sb.append("记录判定   ").append("陈旧：端口在监听，init 却不认为 adbd 在运行\n");
        }
        sb.append("本次动作   ").append(action).append('\n');
        if (!s.listening) {
            sb.append("建议       重启电视后重跑一次，或走 tools/adb-bringup.sh\n");
        }
        return sb.toString();
    }

    /**
     * 端口没在监听时才动作。选 start 还是 restart 参考 init 记录，但"是否奏效"只看重探结果；
     * 记录处于 stopping/restarting 时先等过渡完成，避免在 init 半停半起时乱发命令。
     */
    private static String recover(AdbProbe.Snapshot s) {
        if (s.initIsTransitional()) {
            sleep(AdbConfig.TRANSITION_WAIT_MS);
            if (AdbProbe.probe(AdbConfig.TCP_PORT, null).listening) {
                return "init 记录 " + display(s.initState) + " → 等待过渡完成后端口已监听，未下发命令";
            }
        }
        if (s.initSaysRunning()) {
            // 经典情形：adbd 以 USB 模式在跑，没绑 TCP 端口
            set(AdbConfig.CTL_RESTART, AdbConfig.SERVICE_ADBD);
            sleep(AdbConfig.APPLY_WAIT_MS);
            return "init 记录 running 但端口未监听 → ctl.restart adbd";
        }
        set(AdbConfig.CTL_START, AdbConfig.SERVICE_ADBD);
        sleep(AdbConfig.APPLY_WAIT_MS);
        return "init 记录 " + display(s.initState) + " → ctl.start adbd";
    }

    // ---------------------------------------------------------------- helpers

    private static String display(String value) {
        return value == null || value.length() == 0 ? "(空)" : value;
    }

    private static String get(String key) {
        try {
            Class<?> sp = Class.forName("android.os.SystemProperties");
            Object v = sp.getMethod("get", String.class).invoke(null, key);
            return v == null ? null : v.toString();
        } catch (Throwable t) {
            return null;
        }
    }

    private static boolean set(String key, String value) {
        try {
            Class<?> sp = Class.forName("android.os.SystemProperties");
            Method m = sp.getMethod("set", String.class, String.class);
            m.invoke(null, key, value);
            return true;
        } catch (Throwable t) {
            return false;
        }
    }

    private static void sleep(long millis) {
        try {
            Thread.sleep(millis);
        } catch (InterruptedException ignored) {
        }
    }
}
