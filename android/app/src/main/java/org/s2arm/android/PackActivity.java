// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
package org.s2arm.android;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;
import android.view.View;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.ScrollView;
import android.widget.TextView;

import java.io.File;

/**
 * 在手机上出包（Beta）的页面：说明原件放哪（&lt;media&gt;/放这里出包/）、「开始出包」、进度条 + 当前步骤 + 最新一行输出、「取消」；
 * 失败显示真实原因，附「导出诊断」（DiagnosticExportFlow，诊断包带出包日志）；成功说「正在导入」，回游戏库由
 * TwoFileImport 接手装库并转到这款。出包本身在 {@link PackService}（前台服务），离开本页照常跑，回来接着看。
 */
public final class PackActivity extends Activity {
    private static final int SAVE_DIAGNOSTICS = 41, ASK_NOTIFICATIONS = 42;
    private TextView stepText, lineText, resultText;
    private ProgressBar bar;
    private Button start, cancel, export, back;
    private String pendingSave;
    private static final String WAITING_ANSWER = "notifyAskWaiting", PREFS = "pack", ASKED = "notifyAsked";
    /** 通知权限只问一次、等回答再开始、重建后接上（判定在 NotifyAsk，宿主单测 android/tests/notify_ask_test.py）。 */
    private final NotifyAsk ask = new NotifyAsk(new NotifyAsk.Host() {
        @Override public boolean granted() {
            return checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) == android.content.pm.PackageManager.PERMISSION_GRANTED;
        }
        @Override public boolean deniedBefore() {
            return shouldShowRequestPermissionRationale(android.Manifest.permission.POST_NOTIFICATIONS);
        }
        @Override public boolean asked() { return getSharedPreferences(PREFS, MODE_PRIVATE).getBoolean(ASKED, false); }
        @Override public void markAsked() { getSharedPreferences(PREFS, MODE_PRIVATE).edit().putBoolean(ASKED, true).apply(); }
        @Override public void request() {
            requestPermissions(new String[] {android.Manifest.permission.POST_NOTIFICATIONS}, ASK_NOTIFICATIONS);
        }
        @Override public void startPack() { PackService.start(PackActivity.this); }
    });

    @Override protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        if (saved != null) ask.restore(saved.getBoolean(WAITING_ANSWER, false));
        float density = getResources().getDisplayMetrics().density;
        int pad = Math.round(24 * density);
        LinearLayout col = new LinearLayout(this);
        col.setOrientation(LinearLayout.VERTICAL);
        col.setPadding(pad, pad, pad, pad);
        col.setBackgroundColor(0xFF1A1A1C);
        TextView title = new TextView(this);
        title.setText(R.string.odpack_entry);
        title.setTextColor(0xFFFFFFFF);
        title.setTextSize(22);
        col.addView(title);
        TextView beta = new TextView(this);
        beta.setText(R.string.odpack_beta_note);
        beta.setTextColor(0xFFB0B0B0);
        beta.setTextSize(13);
        beta.setPadding(0, 0, 0, pad / 2);
        col.addView(beta);
        TextView how = new TextView(this);
        how.setText(getString(R.string.odpack_how, folderShown()));
        how.setTextColor(0xFFFFFFFF);
        how.setTextSize(15);
        col.addView(how);
        start = new Button(this);
        start.setText(R.string.odpack_start);
        // 通知栏看进度（切到别的 App 时）要运行时授权：只问一次，等回答再开始，答不答都照常开始（出包页本身就显示进度）
        start.setOnClickListener(v -> ask.startClicked());
        col.addView(start);
        stepText = new TextView(this);
        stepText.setTextColor(0xFFFFFFFF);
        stepText.setTextSize(16);
        stepText.setPadding(0, pad / 2, 0, 0);
        col.addView(stepText);
        bar = new ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal);
        bar.setMax(100);
        col.addView(bar, new LinearLayout.LayoutParams(-1, -2));
        lineText = new TextView(this);
        lineText.setTextColor(0xFF909090);
        lineText.setTextSize(12);
        lineText.setMaxLines(2);
        col.addView(lineText);
        resultText = new TextView(this);
        resultText.setTextColor(0xFFFFFFFF);
        resultText.setTextSize(15);
        resultText.setTextIsSelectable(true);
        resultText.setPadding(0, pad / 2, 0, 0);
        col.addView(resultText);
        LinearLayout actions = new LinearLayout(this);
        cancel = new Button(this);
        cancel.setText(R.string.odpack_cancel);
        cancel.setOnClickListener(v -> PackService.cancel());
        actions.addView(cancel);
        export = new Button(this);
        export.setText(R.string.export_diagnostics);
        export.setOnClickListener(v -> ReportDialog.show(this, () -> exportDiagnostics(false), () -> exportDiagnostics(true)));
        actions.addView(export);
        back = new Button(this);
        back.setText(R.string.odpack_back);
        back.setOnClickListener(v -> finish());
        actions.addView(back);
        col.addView(actions);
        ScrollView scroll = new ScrollView(this);
        scroll.addView(col);
        setContentView(scroll);
    }

    @Override protected void onSaveInstanceState(Bundle out) {
        super.onSaveInstanceState(out);
        out.putBoolean(WAITING_ANSWER, ask.waiting());
    }

    @Override public void onRequestPermissionsResult(int request, String[] permissions, int[] results) {
        super.onRequestPermissionsResult(request, permissions, results);
        if (request == ASK_NOTIFICATIONS) ask.answered();   // 允许 / 禁止 / 被取消（results 为空）都开始
    }

    @Override protected void onResume() {
        super.onResume();
        PackService.watch(s -> runOnUiThread(() -> show(s)));
        show(PackService.state());
    }

    @Override protected void onPause() {
        super.onPause();
        PackService.watch(null);
    }

    private void show(PackService.State s) {
        if (isDestroyed()) return;
        start.setVisibility(s.running ? View.GONE : View.VISIBLE);
        cancel.setVisibility(s.running ? View.VISIBLE : View.GONE);
        export.setVisibility(!s.running && s.error != null ? View.VISIBLE : View.GONE);
        bar.setVisibility(s.running ? View.VISIBLE : View.GONE);
        bar.setIndeterminate(s.percent < 0);
        if (s.percent >= 0) bar.setProgress(s.percent);
        stepText.setText(s.running ? stepText(s.step) : "");
        lineText.setText(s.running ? s.line : "");
        if (s.error != null) resultText.setText(getString(R.string.odpack_failed, s.error));
        else if (s.done != null) resultText.setText(getString(R.string.odpack_done, s.done));
        else resultText.setText("");
    }

    private String stepText(OnDevicePack.Step step) {
        if (step == null) return getString(R.string.odpack_step_prepare);
        switch (step) {
            case DOWNLOAD: return getString(R.string.odpack_step_download);
            case PREPARE: return getString(R.string.odpack_step_prepare);
            case PACK: return getString(R.string.odpack_step_pack);
            case ASSEMBLE: return getString(R.string.odpack_step_assemble);
            default: return getString(R.string.odpack_step_deliver);
        }
    }

    /** 给玩家看的位置（同 ImportFolder.shown 的写法：在手机存储根下就写相对路径）。 */
    private String folderShown() {
        File[] media = getExternalMediaDirs();
        String pkg = getPackageName();
        if (media == null || media.length == 0 || media[0] == null) return "Android/media/" + pkg + "/" + OnDevicePack.DROP;
        File drop = OnDevicePack.dropDir(media[0]);
        drop.mkdirs();   // 玩家要在文件管理器里看得到
        String path = drop.getPath(), root = android.os.Environment.getExternalStorageDirectory().getPath() + "/";
        return path.startsWith(root) ? path.substring(root.length()) : path;
    }

    private void exportDiagnostics(boolean saveToFile) {
        DiagnosticExportFlow.export(this, saveToFile, SAVE_DIAGNOSTICS, new DiagnosticExportFlow.Host() {
            @Override public void busy(boolean busy) { export.setEnabled(!busy); }
            @Override public void say(String text) { lineText.setText(text); }
            @Override public void pendingSave(String name) { pendingSave = name; }
        });
    }

    @Override protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        if (request == SAVE_DIAGNOSTICS && result == RESULT_OK && data != null && data.getData() != null && pendingSave != null) {
            DiagnosticExportFlow.save(this, data.getData(), pendingSave, text -> lineText.setText(text));
            pendingSave = null;
        }
    }
}
