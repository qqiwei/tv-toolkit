package com.neo.adbstarter;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;
import android.view.View;
import android.widget.Button;
import android.widget.TextView;

/** One screen: show the real adb state (probed now) and, if it is down, try to fix it. */
public class MainActivity extends Activity {
    private TextView tv;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        setContentView(R.layout.activity_main);
        tv = (TextView) findViewById(R.id.tvStatus);
        Button b = (Button) findViewById(R.id.btnRestart);
        b.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                run();
            }
        });
        run();
    }

    private void run() {
        tv.setText("ADB Starter\n\n" + AdbControl.ensureNetworkAdb());
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        run();
    }
}
