package com.neo.tvkey;

import android.os.SystemClock;
import android.view.InputEvent;
import android.view.KeyEvent;

import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.lang.reflect.Method;

/**
 * 常驻按键注入器：通过 adb shell 以 shell 身份 app_process 启动，
 * 从 stdin 一行读一个 Android keycode，注入 DOWN + UP。
 *
 * 为什么不直接 `input keyevent`：这台电视上 input 每次都要起一个 JVM（约 0.6s），
 * 做遥控器根本按不动；常驻进程里每次注入只要几毫秒。
 */
public class Main {

    public static void main(String[] args) throws Exception {
        // InputManager#injectInputEvent 是 @hide API，用反射调用
        Class<?> managerClass = Class.forName("android.hardware.input.InputManager");
        Object manager = managerClass.getMethod("getInstance").invoke(null);
        Method inject = managerClass.getMethod(
                "injectInputEvent", InputEvent.class, int.class);
        // 1 = INJECT_INPUT_EVENT_MODE_WAIT_FOR_FINISH，和 `input` 命令一致
        final int mode = 1;

        BufferedReader reader = new BufferedReader(new InputStreamReader(System.in));
        String line;
        while ((line = reader.readLine()) != null) {
            line = line.trim();
            if (line.isEmpty()) continue;
            if (line.equals("q") || line.equals("quit")) break;
            int code;
            try {
                code = Integer.parseInt(line);
            } catch (NumberFormatException e) {
                System.out.println("ERR");
                continue;
            }
            long now = SystemClock.uptimeMillis();
            inject.invoke(manager,
                    new KeyEvent(now, now, KeyEvent.ACTION_DOWN, code, 0), mode);
            inject.invoke(manager,
                    new KeyEvent(now, now + 1, KeyEvent.ACTION_UP, code, 0), mode);
            System.out.println("ok");
        }
    }
}
