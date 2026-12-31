package com.hyperboot.dev;

import android.app.Activity;
import android.app.AlertDialog;
import android.graphics.Typeface;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.view.View;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** Pulls the newest scripts and helpers from GitHub, runs them as root, shows logs. */
public class MainActivity extends Activity {
    private static final String RELEASE =
            "https://github.com/angelokimhui/HyperLineage/releases/download/dev/";
    private static final String DIR = "/data/local/tmp/hyperboot";
    private static final String[] FILES = {
            "hb_env.sh", "hb_switch.sh", "hb_return.sh",
            "hb_bridge", "zygote_exec", "propd", "7zz",
            "hb_hang_kick", "hb_return_chord", "hb_bpfuid"
    };
    private static final String[][] LOGS = {
            {"Session", "cat " + DIR + "/hyperboot.log"},
            {"Bridge", "cat " + DIR + "/bridge.log"},
            {"Props", "cat " + DIR + "/propd.log"},
            {"Crashes", "cat " + DIR + "/full_logcat.txt.2 " + DIR + "/full_logcat.txt.1 "
                    + DIR + "/full_logcat.txt | grep -E 'FATAL|Fatal signal|ANR in|has died'"},
    };

    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private final ExecutorService reader = Executors.newSingleThreadExecutor();
    private final Handler ui = new Handler(Looper.getMainLooper());
    private final List<Button> actions = new ArrayList<>();
    private TextView status, log;
    private ScrollView scroll;
    private int source = 0;
    private boolean reading;

    private final Runnable refresh = new Runnable() {
        @Override public void run() {
            if (!reading) {
                reading = true;
                final int shown = source;
                reader.execute(() -> {
                    String text = su(LOGS[shown][1] + " 2>/dev/null | tail -n 300").output;
                    ui.post(() -> {
                        reading = false;
                        if (shown == source) show(text.isEmpty() ? "(no log yet)" : text);
                    });
                });
            }
            ui.postDelayed(this, 1500);
        }
    };

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        LinearLayout root = column(LinearLayout.VERTICAL);
        int pad = (int) (12 * getResources().getDisplayMetrics().density);
        root.setPadding(pad, pad, pad, pad);
        root.setFitsSystemWindows(true);

        root.addView(button("Update Source", v -> update(), true));
        LinearLayout row = column(LinearLayout.HORIZONTAL);
        add(row, button("Run", v -> confirmRun(), true));
        add(row, button("Dry run", v -> script("dry"), true));
        add(row, button("Return", v -> script("return"), true));
        root.addView(row);

        status = new TextView(this);
        status.setText("Grant root to this app in KernelSU first.");
        root.addView(status);

        LinearLayout tabs = column(LinearLayout.HORIZONTAL);
        for (int i = 0; i < LOGS.length; i++) {
            final int n = i;
            add(tabs, button(LOGS[i][0], v -> { source = n; show("Loading..."); }, false));
        }
        root.addView(tabs);

        log = new TextView(this);
        log.setTypeface(Typeface.MONOSPACE);
        log.setTextSize(10);
        log.setTextIsSelectable(true);
        scroll = new ScrollView(this);
        scroll.addView(log);
        root.addView(scroll, new LinearLayout.LayoutParams(-1, 0, 1));
        setContentView(root);
    }

    @Override protected void onResume() { super.onResume(); ui.post(refresh); }
    @Override protected void onPause() { super.onPause(); ui.removeCallbacks(refresh); }

    private LinearLayout column(int orientation) {
        LinearLayout l = new LinearLayout(this);
        l.setOrientation(orientation);
        return l;
    }

    private void add(LinearLayout row, View v) {
        row.addView(v, new LinearLayout.LayoutParams(0, -2, 1));
    }

    private Button button(String text, View.OnClickListener click, boolean action) {
        Button b = new Button(this);
        b.setText(text);
        b.setAllCaps(false);
        b.setOnClickListener(click);
        if (action) actions.add(b);
        return b;
    }

    private void show(String text) {
        if (text.contentEquals(log.getText())) return;
        boolean atEnd = scroll.getScrollY() + scroll.getHeight() >= log.getHeight() - 100;
        log.setText(text);
        if (atEnd) scroll.post(() -> scroll.fullScroll(View.FOCUS_DOWN));
    }

    private void say(String text) { ui.post(() -> status.setText(text)); }

    private void task(Runnable work) {
        for (Button b : actions) b.setEnabled(false);
        worker.execute(() -> {
            try {
                work.run();
            } finally {
                ui.post(() -> { for (Button b : actions) b.setEnabled(true); });
            }
        });
    }

    private void confirmRun() {
        new AlertDialog.Builder(this)
                .setTitle("Start LineageOS?")
                .setMessage("HyperOS's screen is handed over. Press Volume Up + Down to come back.")
                .setPositiveButton("Start", (d, w) -> script("go"))
                .setNegativeButton("Cancel", null)
                .show();
    }

    private void script(String mode) {
        source = 0;
        task(() -> {
            say("Running " + mode + "...");
            Result r = su("sh " + DIR + "/hb_switch.sh " + mode);
            say(r.code == 0 ? mode + ": done\n" + r.output.trim()
                    : mode + " failed (" + r.code + ")\n" + r.output.trim());
        });
    }

    /** Download everything first, verify it, and only then replace the staged files. */
    private void update() {
        task(() -> {
            try {
                if (su("id -u").code != 0) throw new IOException("no root: allow it in KernelSU");
                if (su("[ ! -f " + DIR + "/session_active ]").code != 0)
                    throw new IOException("a session is active; return to HyperOS first");
                File tmp = new File(getCacheDir(), "update");
                tmp.mkdirs();
                File sums = new File(tmp, "SHA256SUMS");
                fetch("SHA256SUMS", sums);
                Map<String, String> expected = new HashMap<>();
                try (BufferedReader in = new BufferedReader(new InputStreamReader(
                        new java.io.FileInputStream(sums), StandardCharsets.UTF_8))) {
                    for (String line; (line = in.readLine()) != null; ) {
                        String[] p = line.trim().split("\\s+");
                        if (p.length == 2) expected.put(p[1], p[0]);
                    }
                }
                StringBuilder install = new StringBuilder("mkdir -p " + DIR);
                for (String name : FILES) {
                    say("Downloading " + name + "...");
                    File f = new File(tmp, name);
                    String hash = fetch(name, f);
                    if (!hash.equals(expected.get(name)))
                        throw new IOException(name + ": checksum mismatch, try again");
                    String dst = DIR + "/" + name;
                    install.append(" && cp '").append(f.getAbsolutePath()).append("' ").append(dst)
                            .append(".new && chmod 755 ").append(dst).append(".new");
                }
                for (String name : FILES)
                    install.append(" && mv -f ").append(DIR).append('/').append(name).append(".new ")
                            .append(DIR).append('/').append(name);
                Result r = su(install.toString());
                if (r.code != 0) throw new IOException(r.output.trim());
                File version = new File(tmp, "VERSION");
                fetch("VERSION", version);
                String v = su("cat '" + version.getAbsolutePath() + "'").output.trim();
                say("Updated to " + v);
            } catch (Exception e) {
                say("Update failed: " + e.getMessage());
            }
        });
    }

    private String fetch(String name, File to) throws Exception {
        HttpURLConnection c = (HttpURLConnection) new URL(RELEASE + name).openConnection();
        c.setConnectTimeout(15000);
        c.setReadTimeout(30000);
        c.setUseCaches(false);
        MessageDigest md = MessageDigest.getInstance("SHA-256");
        try {
            if (c.getResponseCode() != 200)
                throw new IOException(name + ": HTTP " + c.getResponseCode());
            try (InputStream in = c.getInputStream(); OutputStream out = new FileOutputStream(to)) {
                byte[] buf = new byte[65536];
                for (int n; (n = in.read(buf)) > 0; ) {
                    out.write(buf, 0, n);
                    md.update(buf, 0, n);
                }
            }
        } finally {
            c.disconnect();
        }
        StringBuilder hex = new StringBuilder();
        for (byte b : md.digest()) hex.append(String.format("%02x", b & 0xff));
        return hex.toString();
    }

    private static final class Result {
        final int code;
        final String output;
        Result(int code, String output) { this.code = code; this.output = output; }
    }

    private static Result su(String command) {
        try {
            Process p = new ProcessBuilder("su", "-c", command).redirectErrorStream(true).start();
            p.getOutputStream().close();
            StringBuilder out = new StringBuilder();
            try (BufferedReader in = new BufferedReader(
                    new InputStreamReader(p.getInputStream(), StandardCharsets.UTF_8))) {
                for (String line; (line = in.readLine()) != null; ) out.append(line).append('\n');
            }
            return new Result(p.waitFor(), out.toString());
        } catch (Exception e) {
            return new Result(-1, "su: " + e.getMessage());
        }
    }
}
