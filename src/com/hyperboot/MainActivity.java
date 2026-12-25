package com.hyperboot;

import android.app.Activity;
import android.app.AlertDialog;
import android.app.Dialog;
import android.app.LocaleManager;
import android.content.res.ColorStateList;
import android.content.res.Configuration;
import android.graphics.Color;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.RippleDrawable;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.LocaleList;
import android.os.Looper;
import android.view.Gravity;
import android.view.View;
import android.view.Window;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.RadioButton;
import android.widget.ScrollView;
import android.widget.TextView;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.util.Locale;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

public class MainActivity extends Activity {

    public enum Flavor {
        VANILLA,
        GAPPS
    }

    private TextView tvTargetStatus;
    private TextView tvRootStatus;
    private TextView tvOsStatus;
    private TextView tvImageStatus;
    private TextView tvHeaderSubtitle;
    private TextView tvDownloadDesc;
    private TextView tvDownloadProgress;
    private ProgressBar pbDownload;
    private TextView tvConsoleLog;
    private TextView tvLogStatus;
    private ScrollView logScrollView;

    private LinearLayout cardFlavorVanilla;
    private LinearLayout cardFlavorGapps;
    private RadioButton rbVanilla;
    private RadioButton rbGapps;

    private Button btnDownloadLineage;
    private Button btnDeleteLineage;
    private Button btnBootLineage;
    private Button btnReturnHyperOS;
    private Button btnInstallLocal;
    private Button btnMenu;

    private final ExecutorService executor = Executors.newSingleThreadExecutor();
    private final Handler mainHandler = new Handler(Looper.getMainLooper());
    private final Object downloadPauseLock = new Object();
    private volatile boolean downloadRunning = false;
    private volatile boolean downloadPauseEnabled = false;
    private volatile boolean downloadPaused = false;
    private String downloadButtonIdleText;
    private int selectedTheme;
    private Palette currentPalette;
    private boolean isRootGranted = false;
    private String suBinary = "su";
    private Flavor selectedFlavor = Flavor.VANILLA;

    @Override
    protected void attachBaseContext(android.content.Context newBase) {
        super.attachBaseContext(applySavedLocale(newBase));
    }

    private static android.content.Context applySavedLocale(android.content.Context context) {
        if (Build.VERSION.SDK_INT >= 33) return context;
        String languageTag = context.getSharedPreferences("hyperboot", MODE_PRIVATE)
                .getString("app_language", "");
        if (languageTag.isEmpty()) return context;
        Locale locale = Locale.forLanguageTag(languageTag);
        Locale.setDefault(locale);
        Configuration configuration = new Configuration(context.getResources().getConfiguration());
        configuration.setLocale(locale);
        return context.createConfigurationContext(configuration);
    }

    private static final String STAGE_DIR = "/data/local/tmp/hyperboot";
    private static final String SYSTEM_IMG = STAGE_DIR + "/system.img";
    private static final String GUEST_DATA = STAGE_DIR + "/guestdata";

    // Verified fallback download: LineageOS 23.2 (Android 16) from MisterZtr GSI.
    // LineageOS 24.0 images are installed locally from /sdcard/Download.
    private static final String URL_VANILLA = "https://downloads.sourceforge.net/project/misterztr-gsi/LineageOS/Android%2016/LineageOS-23.2-20260524-VANILLA-EXT4-GSI.7z?use_mirror=autoselect";
    private static final String URL_GAPPS = "https://downloads.sourceforge.net/project/misterztr-gsi/LineageOS/Android%2016/LineageOS-23.2-20260524-GAPPS-EXT4-GSI.7z?use_mirror=autoselect";
    private static final long ESTIMATED_VANILLA_BYTES = 922022276L;
    private static final long ESTIMATED_GAPPS_BYTES = 1167859370L;

    private static final String[] STAGE_ASSETS = {
        "hb_env.sh", "hb_switch.sh", "hb_return.sh",
        "hb_bridge", "zygote_exec", "propd", "7zz"
    };

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        setContentView(R.layout.activity_main);

        tvTargetStatus = findViewById(R.id.tv_target_status);
        tvRootStatus = findViewById(R.id.tv_root_status);
        tvOsStatus = findViewById(R.id.tv_os_status);
        tvImageStatus = findViewById(R.id.tv_image_status);
        tvHeaderSubtitle = findViewById(R.id.tv_header_subtitle);
        tvDownloadDesc = findViewById(R.id.tv_download_desc);
        tvDownloadProgress = findViewById(R.id.tv_download_progress);
        pbDownload = findViewById(R.id.pb_download);
        tvConsoleLog = findViewById(R.id.tv_console_log);
        logScrollView = findViewById(R.id.log_scroll_view);
        logScrollView.setOnTouchListener((view, event) -> {
            view.getParent().requestDisallowInterceptTouchEvent(true);
            return false;
        });
        tvLogStatus = findViewById(R.id.tv_log_status);

        cardFlavorVanilla = findViewById(R.id.card_flavor_vanilla);
        cardFlavorGapps = findViewById(R.id.card_flavor_gapps);
        rbVanilla = findViewById(R.id.rb_vanilla);
        rbGapps = findViewById(R.id.rb_gapps);

        btnDownloadLineage = findViewById(R.id.btn_download_lineage);
        btnDeleteLineage = findViewById(R.id.btn_delete_lineage);
        btnBootLineage = findViewById(R.id.btn_boot_lineage);
        btnReturnHyperOS = findViewById(R.id.btn_return_hyperos);
        btnInstallLocal = findViewById(R.id.btn_install_local);
        btnMenu = findViewById(R.id.btn_menu);
        downloadButtonIdleText = getString(R.string.btn_download_lineage);

        setupFlavorSelection();
        selectedTheme = getSharedPreferences("hyperboot", MODE_PRIVATE).getInt("color_theme", 0);
        if (selectedTheme < 0 || selectedTheme > 3) selectedTheme = 0;
        applyTheme();
        extractAssets();
        checkRootAndSystem();

        btnDownloadLineage.setOnClickListener(v -> downloadLineage());
        btnDeleteLineage.setOnClickListener(v -> confirmDeleteLineage());
        btnBootLineage.setOnClickListener(v -> bootLineage());
        btnReturnHyperOS.setOnClickListener(v -> returnToHyperOS());
        btnInstallLocal.setOnClickListener(v -> installLocalImage());
        btnMenu.setOnClickListener(v -> showPreferencesDrawer());
    }

    @Override
    protected void onResume() {
        super.onResume();
        checkRootAndSystem();
    }

    private void setupFlavorSelection() {
        View.OnClickListener clickVanilla = v -> selectFlavor(Flavor.VANILLA);
        View.OnClickListener clickGapps = v -> selectFlavor(Flavor.GAPPS);

        cardFlavorVanilla.setOnClickListener(clickVanilla);
        cardFlavorGapps.setOnClickListener(clickGapps);

        selectFlavor(Flavor.GAPPS);
    }

    private void selectFlavor(Flavor flavor) {
        selectedFlavor = flavor;
        rbVanilla.setChecked(flavor == Flavor.VANILLA);
        rbGapps.setChecked(flavor == Flavor.GAPPS);

        cardFlavorVanilla.setBackgroundResource(flavor == Flavor.VANILLA ? R.drawable.radio_item_selected : R.drawable.radio_item_unselected);
        cardFlavorGapps.setBackgroundResource(flavor == Flavor.GAPPS ? R.drawable.radio_item_selected : R.drawable.radio_item_unselected);

        switch (flavor) {
            case VANILLA:
                tvDownloadDesc.setText(R.string.flavor_desc_vanilla);
                break;
            case GAPPS:
                tvDownloadDesc.setText(R.string.flavor_desc_gapps);
                break;
        }
        if (currentPalette != null) applyFlavorCardTheme();
    }

    private void showPreferencesDrawer() {
        Palette palette = currentPalette;
        Dialog dialog = new Dialog(this);
        LinearLayout panel = new LinearLayout(this);
        panel.setOrientation(LinearLayout.VERTICAL);
        panel.setPadding(dp(24), dp(32), dp(20), dp(20));
        panel.setBackground(roundDrawerBackground(palette));

        TextView title = drawerText(getString(R.string.settings_title), 24, palette.textPrimary, true);
        panel.addView(title, drawerParams(-1, -2));
        TextView subtitle = drawerText(getString(R.string.settings_subtitle), 14, palette.textSecondary, false);
        LinearLayout.LayoutParams subtitleParams = drawerParams(-1, -2);
        subtitleParams.topMargin = dp(4);
        panel.addView(subtitle, subtitleParams);

        ScrollView content = new ScrollView(this);
        content.setFillViewport(false);
        LinearLayout choices = new LinearLayout(this);
        choices.setOrientation(LinearLayout.VERTICAL);
        TextView languageLabel = drawerSectionTitle(getString(R.string.language_title), palette);
        choices.addView(languageLabel, drawerParams(-1, -2));
        int selectedLanguage = currentLanguageIndex();
        addDrawerChoice(choices, getString(R.string.language_english), selectedLanguage == 0,
                null, palette, () -> changeLanguage("en", dialog));
        addDrawerChoice(choices, getString(R.string.language_portuguese_brazil), selectedLanguage == 1,
                null, palette, () -> changeLanguage("pt-BR", dialog));
        addDrawerChoice(choices, getString(R.string.language_chinese), selectedLanguage == 2,
                null, palette, () -> changeLanguage("zh-CN", dialog));

        TextView themeLabel = drawerSectionTitle(getString(R.string.theme_title), palette);
        LinearLayout.LayoutParams themeLabelParams = drawerParams(-1, -2);
        themeLabelParams.topMargin = dp(22);
        choices.addView(themeLabel, themeLabelParams);
        String[] themeNames = getResources().getStringArray(R.array.theme_names);
        for (int i = 0; i < themeNames.length; i++) {
            final int themeIndex = i;
            addDrawerChoice(choices, themeNames[i], selectedTheme == i,
                    Palette.forTheme(i).accent, palette, () -> {
                        selectedTheme = themeIndex;
                        getSharedPreferences("hyperboot", MODE_PRIVATE).edit()
                                .putInt("color_theme", selectedTheme).apply();
                        applyTheme();
                        dialog.dismiss();
                        showPreferencesDrawer();
                    });
        }
        content.addView(choices);
        LinearLayout.LayoutParams contentParams = drawerParams(-1, 0);
        contentParams.weight = 1;
        contentParams.topMargin = dp(16);
        panel.addView(content, contentParams);

        TextView close = drawerText(getString(R.string.dialog_cancel), 14, palette.accent, true);
        close.setGravity(Gravity.CENTER);
        close.setBackground(rippleDrawable(palette.raisedSurface, palette.accentRipple, 24));
        close.setOnClickListener(v -> dialog.dismiss());
        LinearLayout.LayoutParams closeParams = drawerParams(-1, dp(48));
        closeParams.topMargin = dp(12);
        panel.addView(close, closeParams);

        dialog.setContentView(panel);
        Window window = dialog.getWindow();
        if (window != null) {
            window.setBackgroundDrawableResource(android.R.color.transparent);
            window.addFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND);
            WindowManager.LayoutParams attributes = window.getAttributes();
            attributes.gravity = Gravity.START | Gravity.TOP;
            attributes.width = Math.min(dp(360), getResources().getDisplayMetrics().widthPixels - dp(40));
            attributes.height = WindowManager.LayoutParams.MATCH_PARENT;
            attributes.dimAmount = 0.38f;
            window.setAttributes(attributes);
        }
        dialog.show();
        if (window != null) {
            window.setLayout(Math.min(dp(360), getResources().getDisplayMetrics().widthPixels - dp(40)),
                    WindowManager.LayoutParams.MATCH_PARENT);
        }
    }

    private void addDrawerChoice(LinearLayout parent, String label, boolean selected, Integer swatch,
                                 Palette palette, Runnable action) {
        LinearLayout row = new LinearLayout(this);
        row.setGravity(Gravity.CENTER_VERTICAL);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setPadding(dp(14), 0, dp(14), 0);
        row.setBackground(rippleDrawable(selected ? palette.primarySurface : palette.raisedSurface,
                palette.accentRipple, 18));
        row.setClickable(true);
        row.setFocusable(true);
        if (swatch != null) {
            View colorDot = new View(this);
            GradientDrawable dot = new GradientDrawable();
            dot.setShape(GradientDrawable.OVAL);
            dot.setColor(swatch);
            colorDot.setBackground(dot);
            LinearLayout.LayoutParams dotParams = drawerParams(dp(16), dp(16));
            dotParams.setMarginEnd(dp(12));
            row.addView(colorDot, dotParams);
        }
        TextView text = drawerText(label, 15, palette.textPrimary, selected);
        row.addView(text, new LinearLayout.LayoutParams(0, -2, 1));
        TextView check = drawerText(selected ? "✓" : "", 18, palette.accent, true);
        check.setGravity(Gravity.CENTER);
        row.addView(check, drawerParams(dp(28), dp(28)));
        row.setOnClickListener(v -> action.run());
        LinearLayout.LayoutParams params = drawerParams(-1, dp(52));
        params.topMargin = dp(6);
        parent.addView(row, params);
    }

    private void changeLanguage(String languageTag, Dialog dialog) {
        getSharedPreferences("hyperboot", MODE_PRIVATE).edit()
                .putString("app_language", languageTag).apply();
        dialog.dismiss();
        if (Build.VERSION.SDK_INT >= 33) {
            LocaleManager localeManager = getSystemService(LocaleManager.class);
            if (localeManager != null) {
                localeManager.setApplicationLocales(LocaleList.forLanguageTags(languageTag));
            }
        } else {
            recreate();
        }
    }

    private int currentLanguageIndex() {
        Locale current = getResources().getConfiguration().getLocales().get(0);
        String language = current.getLanguage();
        if ("pt".equalsIgnoreCase(language)) return 1;
        if ("zh".equalsIgnoreCase(language)) return 2;
        return 0;
    }

    private TextView drawerSectionTitle(String text, Palette palette) {
        TextView view = drawerText(text, 13, palette.accent, true);
        view.setPadding(dp(4), 0, 0, 0);
        return view;
    }

    private TextView drawerText(String text, int sizeSp, int color, boolean medium) {
        TextView view = new TextView(this);
        view.setText(text);
        view.setTextSize(sizeSp);
        view.setTextColor(color);
        view.setTypeface(android.graphics.Typeface.create(
                medium ? "sans-serif-medium" : "sans-serif",
                android.graphics.Typeface.NORMAL));
        return view;
    }

    private LinearLayout.LayoutParams drawerParams(int width, int height) {
        return new LinearLayout.LayoutParams(width, height);
    }

    private int dp(int value) {
        return (int) (value * getResources().getDisplayMetrics().density + 0.5f);
    }

    private GradientDrawable roundDrawerBackground(Palette palette) {
        GradientDrawable background = new GradientDrawable();
        background.setColor(palette.surface);
        background.setCornerRadii(new float[]{0, 0, dp(28), dp(28), dp(28), dp(28), 0, 0});
        return background;
    }

    private RippleDrawable rippleDrawable(int fill, int ripple, int radiusDp) {
        return new RippleDrawable(ColorStateList.valueOf(ripple),
                roundDrawable(fill, Color.TRANSPARENT, radiusDp), null);
    }

    private void applyTheme() {
        currentPalette = Palette.forTheme(selectedTheme);
        Palette palette = currentPalette;

        findViewById(R.id.root_scroll_view).setBackgroundColor(palette.background);
        getWindow().setStatusBarColor(palette.background);
        getWindow().setNavigationBarColor(palette.background);

        int[] cardIds = {
                R.id.card_system_status, R.id.card_switch_actions,
                R.id.card_image_management, R.id.card_operation_log
        };
        for (int id : cardIds) {
            View card = findViewById(id);
            if (card != null) card.setBackground(roundDrawable(palette.surface, palette.outline, 24));
        }

        setThemedButton(btnBootLineage, palette.primary, palette.onPrimary, palette.primary);
        setThemedButton(btnReturnHyperOS, palette.raisedSurface, palette.textPrimary, palette.accentRipple);
        setThemedButton(btnInstallLocal, palette.raisedSurface, palette.textPrimary, palette.accentRipple);
        setThemedButton(btnDownloadLineage, palette.raisedSurface, palette.accent, palette.accentRipple);
        setThemedButton(btnDeleteLineage, palette.errorSurface, palette.error, palette.error);
        setThemedButton(btnMenu, palette.raisedSurface, palette.textPrimary, palette.accentRipple);

        logScrollView.setBackground(roundDrawable(palette.logBackground, palette.outline, 16));
        pbDownload.setProgressTintList(ColorStateList.valueOf(palette.accent));
        pbDownload.setIndeterminateTintList(ColorStateList.valueOf(palette.accent));
        applyTextPalette(findViewById(R.id.root_scroll_view), palette);
        applyFlavorCardTheme();
    }

    private void applyTextPalette(View view, Palette palette) {
        if (view instanceof TextView && !(view instanceof Button)) {
            TextView textView = (TextView) view;
            Object role = textView.getTag();
            if (role == null) {
                int color = textView.getCurrentTextColor();
                if (color == getColor(R.color.m3_primary)) role = "accent";
                else if (color == getColor(R.color.m3_text_primary)) role = "primary";
                else if (color == getColor(R.color.m3_text_secondary)) role = "secondary";
                else if (color == getColor(R.color.m3_text_tertiary)) role = "tertiary";
                else if (color == getColor(R.color.m3_error)) role = "error";
                else if (color == getColor(R.color.m3_log_text)) role = "log";
                else if (color == getColor(R.color.m3_on_primary)) role = "onPrimary";
                if (role != null) textView.setTag(role);
            }

            if ("accent".equals(role)) textView.setTextColor(palette.accent);
            else if ("primary".equals(role)) textView.setTextColor(palette.textPrimary);
            else if ("secondary".equals(role)) textView.setTextColor(palette.textSecondary);
            else if ("tertiary".equals(role)) textView.setTextColor(palette.textTertiary);
            else if ("error".equals(role)) textView.setTextColor(palette.error);
            else if ("log".equals(role)) textView.setTextColor(palette.logText);
            else if ("onPrimary".equals(role)) textView.setTextColor(palette.onPrimary);
        }

        if (view instanceof android.view.ViewGroup) {
            android.view.ViewGroup group = (android.view.ViewGroup) view;
            for (int i = 0; i < group.getChildCount(); i++) {
                applyTextPalette(group.getChildAt(i), palette);
            }
        }
    }

    private void setSemanticTextColor(TextView view, int color) {
        view.setTag("semantic");
        view.setTextColor(color);
    }

    private void applyFlavorCardTheme() {
        if (currentPalette == null) return;
        setFlavorCardTheme(cardFlavorVanilla, selectedFlavor == Flavor.VANILLA);
        setFlavorCardTheme(cardFlavorGapps, selectedFlavor == Flavor.GAPPS);
        ColorStateList tint = ColorStateList.valueOf(currentPalette.accent);
        rbVanilla.setButtonTintList(tint);
        rbGapps.setButtonTintList(tint);
    }

    private void setFlavorCardTheme(View card, boolean selected) {
        int fill = selected ? currentPalette.primarySurface : currentPalette.raisedSurface;
        int stroke = selected ? currentPalette.accent : currentPalette.outline;
        card.setBackground(roundDrawable(fill, stroke, 16));
    }

    private void setThemedButton(Button button, int fill, int text, int ripple) {
        GradientDrawable shape = roundDrawable(fill, Color.TRANSPARENT, 28);
        button.setBackground(new RippleDrawable(ColorStateList.valueOf(ripple), shape, null));
        button.setTextColor(text);
    }

    private GradientDrawable roundDrawable(int fill, int stroke, int radiusDp) {
        GradientDrawable drawable = new GradientDrawable();
        drawable.setColor(fill);
        drawable.setCornerRadius(radiusDp * getResources().getDisplayMetrics().density);
        if (stroke != Color.TRANSPARENT) {
            drawable.setStroke(Math.max(1, (int) getResources().getDisplayMetrics().density), stroke);
        }
        return drawable;
    }

    private static class Palette {
        final int background, surface, raisedSurface, primary, onPrimary, primarySurface;
        final int accent, accentRipple, textPrimary, textSecondary, textTertiary;
        final int error, errorSurface, outline, logBackground, logText;

        Palette(String background, String surface, String raisedSurface, String primary,
                String onPrimary, String primarySurface, String accent, String accentRipple,
                String textPrimary, String textSecondary, String textTertiary,
                String error, String errorSurface, String outline, String logBackground, String logText) {
            this.background = Color.parseColor(background);
            this.surface = Color.parseColor(surface);
            this.raisedSurface = Color.parseColor(raisedSurface);
            this.primary = Color.parseColor(primary);
            this.onPrimary = Color.parseColor(onPrimary);
            this.primarySurface = Color.parseColor(primarySurface);
            this.accent = Color.parseColor(accent);
            this.accentRipple = Color.parseColor(accentRipple);
            this.textPrimary = Color.parseColor(textPrimary);
            this.textSecondary = Color.parseColor(textSecondary);
            this.textTertiary = Color.parseColor(textTertiary);
            this.error = Color.parseColor(error);
            this.errorSurface = Color.parseColor(errorSurface);
            this.outline = Color.parseColor(outline);
            this.logBackground = Color.parseColor(logBackground);
            this.logText = Color.parseColor(logText);
        }

        static Palette forTheme(int theme) {
            switch (theme) {
                case 1:
                    return new Palette("#071820", "#0D2630", "#143641", "#83E7E8",
                            "#00363B", "#0B4850", "#83E7E8", "#386D72", "#E1F7F7",
                            "#A3CACE", "#6F969A", "#FFB4AB", "#4A2528", "#31525A",
                            "#06141A", "#C4E2E4");
                case 2:
                    return new Palette("#17131F", "#251D30", "#30263E", "#D0BCFF",
                            "#381E72", "#4A326C", "#D0BCFF", "#735A99", "#F1EAF7",
                            "#C9BFD4", "#90869B", "#FFB4AB", "#4A2537", "#51445D",
                            "#120F18", "#D8CEE3");
                case 3:
                    return new Palette("#000000", "#0A0A0A", "#151515", "#80DEEA",
                            "#00363F", "#063B42", "#80DEEA", "#28585F", "#F5F5F5",
                            "#B0BEC5", "#777777", "#FFB4AB", "#351719", "#333333",
                            "#000000", "#E0E0E0");
                default:
                    return new Palette("#111318", "#212329", "#2B2E35", "#A8C7FA",
                            "#062E6F", "#1A437E", "#A8C7FA", "#425B7F", "#E2E2E6",
                            "#9DA3AE", "#73777F", "#FFB4AB", "#411215", "#44474F",
                            "#141519", "#C4C7C5");
            }
        }
    }

    private void appendLog(final String text) {
        mainHandler.post(() -> {
            if (tvConsoleLog != null) {
                boolean wasAtBottom = logScrollView == null ||
                        logScrollView.getChildAt(0).getBottom() - logScrollView.getScrollY()
                                <= logScrollView.getHeight() + 16;
                tvConsoleLog.append(text + "\n");
                if (wasAtBottom && logScrollView != null) {
                    logScrollView.post(() -> logScrollView.fullScroll(View.FOCUS_DOWN));
                }
            }
        });
    }

    // Runs a root shell command with stdout+stderr merged and continuously drained.
    private int runRootCmdDrained(String cmd) {
        try {
            ProcessBuilder pb = new ProcessBuilder(suBinary, "-c", cmd);
            pb.redirectErrorStream(true);
            Process p = pb.start();
            BufferedReader reader = new BufferedReader(new InputStreamReader(p.getInputStream()));
            while (reader.readLine() != null) {
                // drain only; callers that need the output use their own reader.
            }
            return p.waitFor();
        } catch (Exception e) {
            return -1;
        }
    }

    private void setLogStatus(final String status) {
        mainHandler.post(() -> {
            if (tvLogStatus != null) {
                tvLogStatus.setText(status);
            }
        });
    }

    private void checkRootAndSystem() {
        executor.execute(() -> {
            // Attempt auto-activation of ksud if present
            try {
                File dfKsud = new File("/data/user_de/0/df.root/ksud");
                if (dfKsud.exists() && dfKsud.canExecute()) {
                    Runtime.getRuntime().exec(new String[]{dfKsud.getAbsolutePath(), "install"}).waitFor();
                }
            } catch (Exception ignored) {}

            String[] candidatePaths = {"/system/bin/su", "/data/adb/ksu/bin/su", "/system/xbin/su", "su"};
            boolean foundRoot = false;

            for (String path : candidatePaths) {
                try {
                    Process p = Runtime.getRuntime().exec(new String[]{path, "-c", "id"});
                    BufferedReader reader = new BufferedReader(new InputStreamReader(p.getInputStream()));
                    String line = reader.readLine();
                    int exitCode = p.waitFor();

                    if (exitCode == 0 && line != null && line.contains("uid=0")) {
                        foundRoot = true;
                        suBinary = path;
                        break;
                    }
                } catch (Exception ignored) {}
            }

            isRootGranted = foundRoot;
            if (isRootGranted) {
                extractAssets();
            }
            mainHandler.post(() -> {
                if (isRootGranted) {
                    tvRootStatus.setText(R.string.status_root_active_detail);
                    setSemanticTextColor(tvRootStatus, Color.parseColor("#A5D6A7"));
                } else {
                    tvRootStatus.setText(R.string.status_root_denied_detail);
                    setSemanticTextColor(tvRootStatus, Color.parseColor("#FFB4AB"));
                }
            });

            String device = "";
            String hyper = "";
            String lineage = "";
            try {
                Process pProps = Runtime.getRuntime().exec(new String[]{"sh", "-c",
                        "getprop ro.product.device; getprop ro.mi.os.version.name; " +
                        "getprop ro.miui.ui.version.name; getprop ro.lineage.version"});
                BufferedReader propsReader = new BufferedReader(new InputStreamReader(pProps.getInputStream()));
                device = nonNull(propsReader.readLine());
                hyper = nonNull(propsReader.readLine());
                String hyperAlt = nonNull(propsReader.readLine());
                lineage = nonNull(propsReader.readLine());
                if (hyper.isEmpty()) hyper = hyperAlt;
                pProps.waitFor();
            } catch (Exception ignored) {}

            final String fDevice = device.isEmpty() ? "unknown" : device;
            final String fHyper = hyper.isEmpty() ? "unknown" : hyper;
            final String fLineage = lineage;
            mainHandler.post(() -> {
                if ("dada".equals(fDevice) && !"unknown".equals(fHyper)) {
                    tvTargetStatus.setText(getString(R.string.status_target_ok, fHyper));
                    setSemanticTextColor(tvTargetStatus, Color.parseColor("#A5D6A7"));
                } else {
                    tvTargetStatus.setText(getString(R.string.status_target_other, fDevice, fHyper));
                    setSemanticTextColor(tvTargetStatus, Color.parseColor("#FFB4AB"));
                }
                if (!fLineage.isEmpty()) {
                    tvOsStatus.setText(getString(R.string.status_userspace_lineage, fLineage));
                    setSemanticTextColor(tvOsStatus, Color.parseColor("#78D9EC"));
                    if (tvHeaderSubtitle != null) {
                        tvHeaderSubtitle.setText(R.string.header_subtitle_lineage);
                    }
                } else {
                    tvOsStatus.setText(getString(R.string.status_userspace_hyperos, fHyper));
                    setSemanticTextColor(tvOsStatus, Color.parseColor("#FFD54F"));
                    if (tvHeaderSubtitle != null) {
                        tvHeaderSubtitle.setText(R.string.header_subtitle_hyperos);
                    }
                }
            });

            checkImageStatus();
        });
    }

    private static String nonNull(String value) {
        return value == null ? "" : value.trim();
    }

    private void checkImageStatus() {
        executor.execute(() -> {
            try {
                Process p = Runtime.getRuntime().exec(new String[]{suBinary, "-c",
                        "[ -f " + SYSTEM_IMG + " ] && ls -lh " + SYSTEM_IMG + " || echo 'MISSING'"});
                BufferedReader reader = new BufferedReader(new InputStreamReader(p.getInputStream()));
                String out = reader.readLine();
                p.waitFor();

                mainHandler.post(() -> {
                    if (out != null && !out.contains("MISSING") && !out.trim().isEmpty()) {
                        tvImageStatus.setText(getString(R.string.status_image_installed,
                                out.trim().replaceAll("\\s+", " ")));
                        setSemanticTextColor(tvImageStatus, Color.parseColor("#A5D6A7"));
                        downloadButtonIdleText = getString(R.string.btn_download_reinstall);
                        if (!downloadRunning) btnDownloadLineage.setText(downloadButtonIdleText);
                        btnBootLineage.setEnabled(true);
                        btnBootLineage.setAlpha(1.0f);
                    } else {
                        tvImageStatus.setText(R.string.status_image_missing);
                        setSemanticTextColor(tvImageStatus, Color.parseColor("#FFB4AB"));
                        downloadButtonIdleText = getString(R.string.btn_download_lineage);
                        if (!downloadRunning) btnDownloadLineage.setText(downloadButtonIdleText);
                        btnBootLineage.setEnabled(false);
                        btnBootLineage.setAlpha(0.5f);
                    }
                });
            } catch (Exception e) {
                mainHandler.post(() -> {
                    tvImageStatus.setText(getString(R.string.status_image_error, e.getMessage()));
                    setSemanticTextColor(tvImageStatus, Color.parseColor("#FFB4AB"));
                });
            }
        });
    }

    private void extractAssets() {
        executor.execute(() -> {
            File filesDir = getFilesDir();
            for (String asset : STAGE_ASSETS) {
                File target = new File(filesDir, asset);
                try (InputStream in = getAssets().open(asset);
                     OutputStream out = new FileOutputStream(target)) {
                    byte[] buffer = new byte[32768];
                    int read;
                    while ((read = in.read(buffer)) != -1) {
                        out.write(buffer, 0, read);
                    }
                    target.setExecutable(true, false);
                    target.setReadable(true, false);
                } catch (Exception e) {
                    appendLog(getString(R.string.log_root_error_unpacking, asset, e.getMessage()));
                }
            }
            if (isRootGranted) {
                try {
                    StringBuilder sync = new StringBuilder();
                    sync.append("mkdir -p ").append(STAGE_DIR).append(" && chmod 755 ").append(STAGE_DIR);
                    for (String asset : STAGE_ASSETS) {
                        File src = new File(filesDir, asset);
                        sync.append(" && cp -f '").append(src.getAbsolutePath()).append("' '")
                                .append(STAGE_DIR).append("/").append(asset).append("'");
                    }
                    sync.append(" && chmod 755 '").append(STAGE_DIR).append("/hb_switch.sh' '")
                            .append(STAGE_DIR).append("/hb_return.sh' '")
                            .append(STAGE_DIR).append("/hb_env.sh' '")
                            .append(STAGE_DIR).append("/hb_bridge' '")
                            .append(STAGE_DIR).append("/zygote_exec' '")
                            .append(STAGE_DIR).append("/propd' '")
                            .append(STAGE_DIR).append("/7zz'");
                    Runtime.getRuntime().exec(new String[]{suBinary, "-c", sync.toString()}).waitFor();
                } catch (Exception ignored) {}
            }
            appendLog(getString(R.string.log_assets_ready));
        });
    }

    private void downloadLineage() {
        if (downloadRunning) {
            if (downloadPauseEnabled) toggleDownloadPause();
            return;
        }
        if (!isRootGranted) {
            appendLog(getString(R.string.log_root_required_setup));
            return;
        }
        startNetworkDownload(selectedFlavor);
    }

    private void toggleDownloadPause() {
        synchronized (downloadPauseLock) {
            downloadPaused = !downloadPaused;
            if (!downloadPaused) downloadPauseLock.notifyAll();
        }

        final boolean paused = downloadPaused;
        mainHandler.post(() -> {
            btnDownloadLineage.setText(paused ? R.string.btn_resume_download : R.string.btn_pause_download);
            tvDownloadProgress.setText(paused
            ? getString(R.string.progress_download_paused)
                    : getString(R.string.progress_download_resuming));
        });
        setLogStatus(getString(paused ? R.string.status_paused : R.string.status_downloading));
        appendLog(getString(paused ? R.string.log_download_paused : R.string.log_download_resumed));
    }

    private void waitWhileDownloadPaused() throws Exception {
        synchronized (downloadPauseLock) {
            while (downloadPaused) {
                try {
                    downloadPauseLock.wait();
                } catch (InterruptedException e) {
                    Thread.currentThread().interrupt();
                    throw new Exception("Download interrupted while paused", e);
                }
            }
        }
    }

    private void downloadFileWithRedirects(String initialUrl, File targetFile, long expectedBytes) throws Exception {
        String currentUrl = initialUrl;
        HttpURLConnection conn = null;
        int redirectCount = 0;
        final int MAX_REDIRECTS = 10;

        while (redirectCount < MAX_REDIRECTS) {
            URL url = new URL(currentUrl);
            conn = (HttpURLConnection) url.openConnection();
            conn.setRequestProperty("User-Agent", "Wget/1.21.3");
            conn.setRequestProperty("Accept", "*/*");
            conn.setConnectTimeout(25000);
            conn.setReadTimeout(30000);
            conn.setInstanceFollowRedirects(false);

            int code = conn.getResponseCode();
            if (code == HttpURLConnection.HTTP_MOVED_PERM ||
                code == HttpURLConnection.HTTP_MOVED_TEMP ||
                code == HttpURLConnection.HTTP_SEE_OTHER ||
                code == 307 || code == 308) {

                String loc = conn.getHeaderField("Location");
                if (loc == null || loc.trim().isEmpty()) {
                    throw new Exception("Redirect code " + code + " without Location header");
                }
                currentUrl = loc.trim();
                conn.disconnect();
                redirectCount++;
                appendLog(getString(R.string.log_redirect, redirectCount));
                continue;
            }

            if (code != HttpURLConnection.HTTP_OK) {
                throw new Exception("HTTP server error code: " + code);
            }

            break;
        }

        if (redirectCount >= MAX_REDIRECTS || conn == null) {
            throw new Exception("Too many redirects: " + redirectCount);
        }

        long contentLength = -1;
        try {
            contentLength = Long.parseLong(conn.getHeaderField("Content-Length"));
        } catch (Exception ignored) {}
        final long totalBytes = (contentLength > 0) ? contentLength : expectedBytes;

        mainHandler.post(() -> {
            pbDownload.setMax(100);
            pbDownload.setProgress(0);
        });

        long startMs = System.currentTimeMillis();
        long lastUpdateMs = 0;
        long currentBytes = 0;

        try (InputStream in = conn.getInputStream();
             OutputStream out = new FileOutputStream(targetFile)) {

            byte[] buffer = new byte[65536];
            int read;
            while (true) {
                waitWhileDownloadPaused();
                read = in.read(buffer);
                if (read == -1) break;
                out.write(buffer, 0, read);
                currentBytes += read;

                long now = System.currentTimeMillis();
                if (now - lastUpdateMs > 250) {
                    lastUpdateMs = now;
                    final int pct = (totalBytes > 0) ? (int) Math.min(100, (currentBytes * 100) / totalBytes) : 0;
                    final long elapsedSec = Math.max(1, (now - startMs) / 1000);
                    final double speedMb = (currentBytes / 1048576.0) / elapsedSec;
                    final String progStr = getString(R.string.progress_downloading,
                            currentBytes / 1048576, totalBytes / 1048576, pct, speedMb);
                    if (!downloadPaused) {
                        mainHandler.post(() -> {
                            pbDownload.setProgress(pct);
                            tvDownloadProgress.setText(progStr);
                        });
                    }
                }
            }
            out.flush();
        } finally {
            conn.disconnect();
        }

        if (targetFile.length() < 1000000) {
            throw new Exception("Downloaded file is too small (" + targetFile.length() + " bytes).");
        }
    }

    private void startNetworkDownload(final Flavor flavor) {
        if (downloadRunning) return;
        downloadRunning = true;
        downloadPaused = false;
        downloadPauseEnabled = false;
        executor.execute(() -> {
            setLogStatus(getString(R.string.status_preparing));
            mainHandler.post(() -> {
                pbDownload.setVisibility(View.VISIBLE);
                pbDownload.setIndeterminate(false);
                pbDownload.setProgress(0);
                tvDownloadProgress.setVisibility(View.VISIBLE);
                tvDownloadProgress.setText(R.string.progress_connecting);
                btnDownloadLineage.setText(R.string.btn_preparing);
                btnDownloadLineage.setEnabled(false);
            });

            appendLog(getString(R.string.log_setup_start, STAGE_DIR));
            try {
                runRootCmdDrained("mkdir -p " + STAGE_DIR + " && chmod 755 " + STAGE_DIR);
                appendLog(getString(R.string.log_wiping_userdata));
                runRootCmdDrained(wipeGuestDataCmd());

                String downloadUrl = (flavor == Flavor.GAPPS) ? URL_GAPPS : URL_VANILLA;
                final long totalBytes = (flavor == Flavor.GAPPS) ? ESTIMATED_GAPPS_BYTES : ESTIMATED_VANILLA_BYTES;
                // Download into the app's own cache dir, NOT STAGE_DIR directly:
                // /data/local/tmp paths created by root are labeled shell_data_file,
                // which SELinux blocks untrusted_app from writing to.
                final File targetArchive = new File(getCacheDir(), "lineage_dl.7z");

                appendLog(getString(R.string.log_network_fetch, flavor.name()));
                appendLog(getString(R.string.log_url, downloadUrl));
                setLogStatus(getString(R.string.status_downloading));
                downloadPauseEnabled = true;
                mainHandler.post(() -> {
                    btnDownloadLineage.setText(R.string.btn_pause_download);
                    btnDownloadLineage.setEnabled(true);
                });

                downloadFileWithRedirects(downloadUrl, targetArchive, totalBytes);
                downloadPauseEnabled = false;
                synchronized (downloadPauseLock) {
                    downloadPaused = false;
                    downloadPauseLock.notifyAll();
                }

                appendLog(getString(R.string.log_download_complete, targetArchive.length() / 1048576));
                setLogStatus(getString(R.string.status_extracting));
                mainHandler.post(() -> {
                    pbDownload.setIndeterminate(true);
                    tvDownloadProgress.setText(R.string.progress_extracting);
                    btnDownloadLineage.setText(R.string.btn_installing);
                    btnDownloadLineage.setEnabled(false);
                });

                appendLog(getString(R.string.log_extracting_archive, targetArchive.getAbsolutePath()));
                String tmp = STAGE_DIR + "/.install";
                String extractCmd =
                        "rm -rf '" + tmp + "' && mkdir -p '" + tmp + "' && " +
                        "'" + STAGE_DIR + "/7zz' x -y -o'" + tmp + "' '" + targetArchive.getAbsolutePath() + "' && " +
                        "IMG=$(ls -S '" + tmp + "'/*.img 2>/dev/null | head -n 1) && " +
                        "[ -n \"$IMG\" ] && rm -f '" + SYSTEM_IMG + "' && mv -f \"$IMG\" '" + SYSTEM_IMG + "' && " +
                        "rm -rf '" + tmp + "' '" + GUEST_DATA + "' && rm -f '" + targetArchive.getAbsolutePath() + "' && " +
                        "chmod 644 '" + SYSTEM_IMG + "'";
                int extRet = runRootCmdDrained(extractCmd);
                if (extRet != 0 || !new File(SYSTEM_IMG).exists()) {
                    throw new Exception(getString(R.string.log_extract_failed, extRet));
                }

                appendLog(getString(R.string.log_extract_complete));

                mainHandler.post(() -> {
                    pbDownload.setVisibility(View.GONE);
                    tvDownloadProgress.setText(getString(R.string.progress_installed, flavor.name()));
                });
                setLogStatus(getString(R.string.status_ready));
                checkImageStatus();

            } catch (Exception e) {
                appendLog(getString(R.string.log_setup_failed, e.getMessage()));
                setLogStatus(getString(R.string.status_error));
                mainHandler.post(() -> {
                    pbDownload.setVisibility(View.GONE);
                    tvDownloadProgress.setText(getString(R.string.progress_setup_failed, e.getMessage()));
                });
            } finally {
                downloadPauseEnabled = false;
                synchronized (downloadPauseLock) {
                    downloadPaused = false;
                    downloadPauseLock.notifyAll();
                }
                downloadRunning = false;
                mainHandler.post(() -> {
                    btnDownloadLineage.setText(downloadButtonIdleText);
                    btnDownloadLineage.setEnabled(true);
                });
            }
        });
    }

    private void installLocalImage() {
        if (!isRootGranted) {
            appendLog(getString(R.string.log_root_required_setup));
            return;
        }
        appendLog(getString(R.string.log_local_install_start));
        setLogStatus(getString(R.string.status_installing));
        executor.execute(() -> {
            try {
                String tmp = STAGE_DIR + "/.install";
                String cmd =
                        "W=" + STAGE_DIR + "; " +
                        "if [ -f \"$W/session_active\" ]; then echo 'ERROR: HyperBoot session is active'; exit 5; fi; " +
                        containerUnmountCmd() + "; " +
                        "SRC=$(ls -t /sdcard/Download/*lineage*.img /sdcard/Download/*lineage*.img.xz /sdcard/Download/*lineage*.7z 2>/dev/null | grep -v '\\.sha256$' | head -n 1); " +
                        "[ -n \"$SRC\" ] || { echo 'NOIMAGE'; exit 2; }; " +
                        "echo \"source=$SRC\"; " +
                        "TMP='" + tmp + "'; rm -rf \"$TMP\"; mkdir -p \"$TMP\"; " +
                        "case \"$SRC\" in " +
                        "  *.img) cp -f \"$SRC\" \"$TMP/system.img\" || exit 3 ;; " +
                        "  *) \"$W/7zz\" x -y -o\"$TMP\" \"$SRC\" >/dev/null || { echo 'EXTRACTFAIL'; exit 3; } ;; " +
                        "esac; " +
                        "IMG=$(ls -S \"$TMP\"/*.img 2>/dev/null | head -n 1); " +
                        "[ -n \"$IMG\" ] || { echo 'NOIMAGE'; exit 4; }; " +
                        "rm -f \"$W/system.img\"; mv -f \"$IMG\" \"$W/system.img\" && " +
                        "rm -rf \"$TMP\" \"$W/guestdata\" && chmod 644 \"$W/system.img\" && " +
                        "echo \"installed=$W/system.img\" && ls -lh \"$W/system.img\"";
                Process p = new ProcessBuilder(suBinary, "-c", cmd).redirectErrorStream(true).start();
                BufferedReader reader = new BufferedReader(new InputStreamReader(p.getInputStream()));
                StringBuilder output = new StringBuilder();
                String line;
                while ((line = reader.readLine()) != null) {
                    appendLog("  " + line);
                    output.append(line).append('\n');
                }
                int exit = p.waitFor();
                if (exit == 0) {
                    appendLog(getString(R.string.log_local_install_done));
                    setLogStatus(getString(R.string.status_ready));
                    checkImageStatus();
                } else if (output.indexOf("NOIMAGE") >= 0) {
                    appendLog(getString(R.string.log_local_install_none));
                    setLogStatus(getString(R.string.status_idle));
                } else {
                    appendLog(getString(R.string.log_local_install_failed, "exit " + exit));
                    setLogStatus(getString(R.string.status_error));
                }
            } catch (Exception e) {
                appendLog(getString(R.string.log_local_install_failed, e.getMessage()));
                setLogStatus(getString(R.string.status_error));
            }
        });
    }

    // Unmounts the container rootfs and detaches any loop device backed by a file
    // under STAGE_DIR.
    private String containerUnmountCmd() {
        String rootfs = STAGE_DIR + "/rootfs";
        return "BB=$(which busybox 2>/dev/null || echo /data/adb/ksu/bin/busybox); " +
               "[ -x \"$BB\" ] || BB=$(find /data/adb /system /data -name busybox 2>/dev/null | head -n 1); " +
               "umount -l " + rootfs + "/data 2>/dev/null || true; " +
               "umount -l " + rootfs + "/apex/* 2>/dev/null || true; " +
               "umount -l " + rootfs + "/metadata 2>/dev/null || true; " +
               "umount -l " + rootfs + "/* 2>/dev/null || true; " +
               "umount -l " + rootfs + " 2>/dev/null || true; " +
               "n=0; while [ $n -lt 50 ] && mount | grep -q '" + rootfs + "'; do " +
               "  umount -l " + rootfs + " 2>/dev/null || true; " +
               "  n=$((n+1)); sleep 0.1; " +
               "done; " +
               "if [ -x \"$BB\" ]; then " +
               "  for l in $($BB losetup -a | grep -F '" + STAGE_DIR + "' | cut -d: -f1); do " +
               "    $BB losetup -d \"$l\" 2>/dev/null || { sleep 0.3; $BB losetup -d \"$l\" 2>/dev/null || true; }; " +
               "  done; " +
               "fi";
    }

    private String wipeGuestDataCmd() {
        return containerUnmountCmd() + "; " +
               "rm -rf " + GUEST_DATA + " " + STAGE_DIR + "/rootfs " + STAGE_DIR + "/.install; " +
               "mkdir -p " + STAGE_DIR + "/rootfs";
    }

    private void confirmDeleteLineage() {
        new AlertDialog.Builder(this)
            .setTitle(R.string.dialog_delete_title)
            .setMessage(R.string.dialog_delete_message)
            .setPositiveButton(R.string.dialog_delete_confirm, (dialog, which) -> deleteLineage())
            .setNegativeButton(R.string.dialog_cancel, null)
            .show();
    }

    private void deleteLineage() {
        executor.execute(() -> {
            setLogStatus(getString(R.string.status_cleaning));
            appendLog(getString(R.string.log_cleanup_start));
            try {
                String cleanupCmd =
                    "W=" + STAGE_DIR + "; " +
                    "if [ -f \"$W/session_active\" ]; then echo 'ERROR: HyperBoot session is active - return to HyperOS first.'; exit 1; fi; " +
                    "if mount | grep -q '$W/rootfs '; then " +
                    "  pkill -9 -f 'zygote_exec' 2>/dev/null || true; " +
                    "  pkill -9 -f 'hb_bridge' 2>/dev/null || true; " +
                    "  pkill -9 -x zygote64 2>/dev/null || true; " +
                    "  kill -9 $(pidof surfaceflinger) 2>/dev/null || true; " +
                    "  kill -9 $(pidof bootanimation) 2>/dev/null || true; " +
                    "  sleep 0.3; " +
                    "fi; " +
                    containerUnmountCmd() + "; " +
                    "truncate -s 0 " + SYSTEM_IMG + " 2>/dev/null || true; " +
                    "rm -f " + SYSTEM_IMG + " " + STAGE_DIR + "/*.img " + STAGE_DIR + "/*.7z " + STAGE_DIR + "/*.img.tmp; " +
                    "rm -rf " + GUEST_DATA + " " + STAGE_DIR + "/rootfs " + STAGE_DIR + "/.install; " +
                    "mkdir -p " + STAGE_DIR + "/rootfs; " +
                    "if [ -f " + SYSTEM_IMG + " ]; then echo 'WARNING: system.img still present!'; else echo 'Image unmounted, guest data wiped, and storage freed.'; fi";

                Process p = new ProcessBuilder(suBinary, "-c", cleanupCmd).redirectErrorStream(true).start();
                BufferedReader reader = new BufferedReader(new InputStreamReader(p.getInputStream()));
                String line;
                boolean stillPresent = false;
                while ((line = reader.readLine()) != null) {
                    appendLog("  " + line);
                    if (line.contains("WARNING: system.img still present")) {
                        stillPresent = true;
                    }
                }
                int exit = p.waitFor();
                if (stillPresent || exit != 0) {
                    appendLog(getString(R.string.log_cleanup_warning));
                    setLogStatus(getString(R.string.status_error));
                } else {
                    appendLog(getString(R.string.log_cleanup_done));
                    setLogStatus(getString(R.string.status_idle));
                }
                checkImageStatus();
            } catch (Exception e) {
                appendLog(getString(R.string.log_delete_failed, e.getMessage()));
                setLogStatus(getString(R.string.status_error));
            }
        });
    }

    private void bootLineage() {
        if (!isRootGranted) {
            appendLog(getString(R.string.log_root_required_boot));
            return;
        }
        appendLog(getString(R.string.log_boot_start));
        setLogStatus(getString(R.string.status_switching));
        executor.execute(() -> {
            try {
                String cmd = "sh " + STAGE_DIR + "/hb_switch.sh go";
                Process p = new ProcessBuilder(suBinary, "-c", cmd).redirectErrorStream(true).start();
                BufferedReader reader = new BufferedReader(new InputStreamReader(p.getInputStream()));
                String line;
                while ((line = reader.readLine()) != null) {
                    appendLog("  " + line);
                }
                int exit = p.waitFor();
                if (exit == 0) {
                    appendLog(getString(R.string.log_takeover_spawned));
                } else {
                    appendLog(getString(R.string.log_launch_failed, "exit " + exit));
                    setLogStatus(getString(R.string.status_error));
                }
            } catch (Exception e) {
                appendLog(getString(R.string.log_launch_failed, e.getMessage()));
                setLogStatus(getString(R.string.status_error));
            }
        });
    }

    private void returnToHyperOS() {
        if (!isRootGranted) {
            appendLog(getString(R.string.log_root_required_restore));
            return;
        }
        appendLog(getString(R.string.log_return_start));
        setLogStatus(getString(R.string.status_restoring));
        executor.execute(() -> {
            try {
                String cmd = "sh " + STAGE_DIR + "/hb_switch.sh return";
                Process p = new ProcessBuilder(suBinary, "-c", cmd).redirectErrorStream(true).start();
                BufferedReader reader = new BufferedReader(new InputStreamReader(p.getInputStream()));
                String line;
                while ((line = reader.readLine()) != null) {
                    appendLog("  " + line);
                }
                int exit = p.waitFor();
                if (exit == 0) {
                    appendLog(getString(R.string.log_restore_triggered));
                    setLogStatus(getString(R.string.status_idle));
                } else {
                    appendLog(getString(R.string.log_restore_failed, "exit " + exit));
                    setLogStatus(getString(R.string.status_error));
                }
            } catch (Exception e) {
                appendLog(getString(R.string.log_restore_failed, e.getMessage()));
                setLogStatus(getString(R.string.status_error));
            }
        });
    }
}
