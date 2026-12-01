package com.neo.adbstarter;

import java.io.BufferedReader;
import java.io.FileReader;
import java.text.SimpleDateFormat;
import java.util.Date;
import java.util.Locale;

/**
 * 动态信息：每次调用都现场读内核 socket 表，不缓存、不落盘。
 *
 * 唯一权威判据是"端口处于 LISTEN"，即 /proc/net/tcp[*] 里 st=0A（世界可读）。
 * init.svc.adbd 只随快照带出来给人看，随时可能是陈旧值，永远不参与判断。
 */
final class AdbProbe {

    private AdbProbe() {
    }

    private static final String TCP4 = "/proc/net/tcp";
    private static final String TCP6 = "/proc/net/tcp6";
    /** "没有监听项"的哨兵值（真实 uid 不可能是它）。 */
    private static final int NOT_LISTENING = Integer.MIN_VALUE;

    /** 一次探测的不可变快照。 */
    static final class Snapshot {
        /** 端口是否处于 LISTEN —— 唯一判据。 */
        final boolean listening;
        /** 监听 socket 的 uid；没有监听时为 -1。 */
        final int socketUid;
        /** init.svc.adbd 的原值，可能为 null。 */
        final String initState;
        /** 探测时刻（epoch ms），用来证明这是"现读"的。 */
        final long probedAt;

        Snapshot(boolean listening, int socketUid, String initState, long probedAt) {
            this.listening = listening;
            this.socketUid = socketUid;
            this.initState = initState;
            this.probedAt = probedAt;
        }

        boolean initSaysRunning() {
            return "running".equals(initState);
        }

        boolean initIsTransitional() {
            return "stopping".equals(initState) || "restarting".equals(initState);
        }

        /** 端口明明在监听，init 记录却不是 running —— 记录陈旧，不能当状态用。 */
        boolean initRecordLooksStale() {
            return listening && !initSaysRunning();
        }

        String probedAtText() {
            return new SimpleDateFormat("HH:mm:ss", Locale.US).format(new Date(probedAt));
        }
    }

    /** 现读一次。initState 只是搭车展示，不参与本类的任何判断。 */
    static Snapshot probe(int port, String initState) {
        int uid = findListenerUid(TCP4, port);
        if (uid == NOT_LISTENING) {
            uid = findListenerUid(TCP6, port);
        }
        boolean listening = uid != NOT_LISTENING;
        return new Snapshot(listening, listening ? uid : -1, initState, System.currentTimeMillis());
    }

    /**
     * 在 /proc/net/tcp 里找该端口的 LISTEN 项，返回其 uid。
     * 行格式： {@code sl local_address rem_address st tx_queue:rx_queue tr:tm->when retrnsmt uid ...}
     */
    private static int findListenerUid(String path, int port) {
        String want = String.format(Locale.US, ":%04X", port); // 5555 -> ":15B3"
        BufferedReader reader = null;
        try {
            reader = new BufferedReader(new FileReader(path));
            reader.readLine(); // 表头
            String line;
            while ((line = reader.readLine()) != null) {
                String[] f = line.trim().split("\\s+");
                if (f.length < 8 || !"0A".equals(f[3]) || !f[1].endsWith(want)) {
                    continue;
                }
                try {
                    return Integer.parseInt(f[7]);
                } catch (NumberFormatException e) {
                    return -1; // 有监听，但 uid 解析不出来
                }
            }
        } catch (Throwable ignored) {
        } finally {
            if (reader != null) {
                try {
                    reader.close();
                } catch (Throwable ignored) {
                }
            }
        }
        return NOT_LISTENING;
    }
}
