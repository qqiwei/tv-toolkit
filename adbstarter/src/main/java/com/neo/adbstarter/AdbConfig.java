package com.neo.adbstarter;

/**
 * 静态配置：编译期就确定、不随设备当前状态变化的值。
 *
 * 想改产品行为（换端口、换属性名、改等待时长）只改这里；
 * 运行时读到的监听状态、init 记录等动态信息一律不放在本类。
 */
final class AdbConfig {

    private AdbConfig() {
    }

    /** 网络 adb 端口。改这里即可，探测用的十六进制形式由代码换算（5555 -> 15B3）。 */
    static final int TCP_PORT = 5555;

    // ---- 属性名：与系统打交道的"协议"，属于静态配置 ----
    /** 本次生效的 adb TCP 端口。 */
    static final String PROP_SERVICE_TCP_PORT = "service.adb.tcp.port";
    /** 重启后仍生效的 adb TCP 端口。 */
    static final String PROP_PERSIST_TCP_PORT = "persist.adb.tcp.port";
    /** 开机自动启用 adbd。 */
    static final String PROP_PERSIST_ENABLE = "persist.service.adb.enable";
    /** init 的服务状态备忘录：只显示，永远不作为判据。 */
    static final String PROP_INIT_STATE = "init.svc.adbd";

    // ---- init 控制消息 ----
    static final String CTL_START = "ctl.start";
    static final String CTL_RESTART = "ctl.restart";
    static final String SERVICE_ADBD = "adbd";

    /**
     * adbd 起来后会 setuid 到 shell，监听 socket 的 uid 就是它。
     * 用它区分"5555 被 adbd 占着"和"5555 被别的进程占着"。
     */
    static final int UID_SHELL = 2000;

    /** 下发 ctl.start / ctl.restart 后，等 init 起停完成的时间。 */
    static final long APPLY_WAIT_MS = 1500L;

    /** init 记录显示 stopping/restarting 时，先等这段过渡时间，再决定是否补一次 start。 */
    static final long TRANSITION_WAIT_MS = 2000L;
}
