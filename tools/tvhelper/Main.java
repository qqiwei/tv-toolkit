package com.neo.adbstarter;

import android.content.Context;
import android.content.ContentResolver;
import android.database.Cursor;
import android.net.Uri;
import android.os.Looper;

/**
 * 以 app_process 方式运行的电视诊断/操作工具。
 * 用法（经 SSH，以 SimpleSSHD 应用 uid 运行）：
 *   CLASSPATH=...agent.dex app_process /system/bin com.neo.adbstarter.Main q <authority> [table]
 *   CLASSPATH=...agent.dex app_process /system/bin com.neo.adbstarter.Main w <authority> <key> <value>
 */
public class Main {

    private static Context ctx;

    private static Context getSystemContext() throws Exception {
        try {
            Class<?> at = Class.forName("android.app.ActivityThread");
            Object ati = at.getMethod("systemMain").invoke(null);
            Object c = at.getMethod("getSystemContext").invoke(ati);
            return (Context) c;
        } catch (Throwable t) {
            System.out.println("systemMain failed: " + t);
            return null;
        }
    }

    private static void query(String authority, String table) {
        ContentResolver cr = ctx.getContentResolver();
        String uriStr = "content://" + authority + (table == null || table.isEmpty() ? "" : "/" + table);
        System.out.println("=== " + uriStr);
        Cursor c = null;
        try {
            c = cr.query(Uri.parse(uriStr), null, null, null, null);
            if (c == null) {
                System.out.println("(null cursor)");
                return;
            }
            String[] cols = c.getColumnNames();
            StringBuilder sb = new StringBuilder();
            for (String col : cols) sb.append(col).append(" | ");
            System.out.println("cols: " + sb);
            int n = 0;
            while (c.moveToNext() && n < 200) {
                StringBuilder row = new StringBuilder();
                for (int i = 0; i < cols.length; i++) {
                    String v = "";
                    try {
                        v = c.getString(i);
                    } catch (Exception e) {
                        v = "?";
                    }
                    if (v == null) v = "";
                    if (v.length() > 120) v = v.substring(0, 120) + "...";
                    row.append(cols[i]).append("=").append(v).append(" | ");
                }
                System.out.println(row.toString());
                n++;
            }
            System.out.println("(" + n + " rows)");
        } catch (Throwable t) {
            System.out.println("ERR " + t);
        } finally {
            if (c != null) try { c.close(); } catch (Throwable ignored) {}
        }
    }

    private static void write(String authority, String key, String value) {
        ContentResolver cr = ctx.getContentResolver();
        String[] tables = { "", "system", "setting", "settings", "global" };
        for (String t : tables) {
            String uriStr = "content://" + authority + (t.isEmpty() ? "" : "/" + t);
            try {
                android.content.ContentValues cv = new android.content.ContentValues();
                cv.put("key", key);
                cv.put("value", value);
                cr.update(Uri.parse(uriStr), cv, "key=?", new String[]{key});
                cv.clear();
                cv.put("name", key);
                cv.put("value", value);
                cr.update(Uri.parse(uriStr), cv, "name=?", new String[]{key});
                System.out.println("tried " + uriStr);
            } catch (Throwable t2) {
                System.out.println("ERR " + uriStr + " : " + t2);
            }
        }
    }

    public static void main(String[] args) throws Exception {
        Looper.prepareMainLooper();
        ctx = getSystemContext();
        if (ctx == null) {
            System.out.println("FATAL: no context");
            System.exit(1);
        }
        System.out.println("context ok: " + ctx.getPackageName());
        if (args.length >= 3 && args[0].equals("p")) {
            try {
                Class<?> sp = Class.forName("android.os.SystemProperties");
                sp.getMethod("set", String.class, String.class).invoke(null, args[1], args[2]);
                System.out.println("set done: " + args[1] + " = " + args[2]);
            } catch (Throwable t) {
                System.out.println("set ERR " + t);
            }
            System.exit(0);
        }
        if (args.length >= 2 && args[0].equals("g")) {
            try {
                Class<?> sp = Class.forName("android.os.SystemProperties");
                System.out.println("get " + args[1] + " = [" + sp.getMethod("get", String.class).invoke(null, args[1]) + "]");
            } catch (Throwable t) {
                System.out.println("get ERR " + t);
            }
            System.exit(0);
        }
        if (args.length >= 2 && args[0].equals("q")) {
            query(args[1], args.length >= 3 ? args[2] : null);
        } else if (args.length >= 4 && args[0].equals("w")) {
            write(args[1], args[2], args[3]);
        } else {
            System.out.println("usage: Main q <authority> [table] | Main w <authority> <key> <value>");
            query("com.pptv.setting", null);
            query("com.pptv.framework.tvservice", null);
            query("snis.provider.config", null);
            query("com.pptv.setting.hotelmode", null);
        }
        System.exit(0);
    }
}
