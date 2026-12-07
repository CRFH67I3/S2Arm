// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
package org.s2arm.android;

import java.io.BufferedReader;
import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.nio.file.StandardOpenOption;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Deque;
import java.util.List;
import java.util.Locale;
import java.util.Map;

import org.s2arm.android.pack.PackPayload;

/**
 * 在手机上出包（Beta）的流程本体：玩家把原件（NSP / XCI，本体 + 更新 + DLC）和 prod.keys 放进
 * getExternalMediaDirs()[0]/放这里出包/，这里跑出与电脑出包同一份格式的两件套（.s2arm + .img），放进「放这里导入」交给
 * {@link TwoFileImport} 装库（出包这边不另写装库逻辑）。设计见共享笔记「手机出包的库页入口设计」（12-06，协调者批）。
 *
 * <p>步骤：① 出包环境（APK 带的戳记与本机不同才做）：用 &lt;media&gt;/payload.pkg（开发期 adb push 的）或下载发版附件
 * （{@link #PAYLOAD_URLS}，先官方域名 R2、不通再 GitHub；断点续传），{@link PackPayload#rebuild} 解包前核整文件 sha256；
 * ② 每次出包用全新的 files/pack-out/run-&lt;时刻&gt;/（先删掉上次留下的：取消 / 被杀的单不会自己清）；③ guest 里跑
 * pack/oneclick/oneclick.sh --target android（改写模块 + IMG 资源包）；④ guest 里跑 tool/tools/two_piece.py（上游
 * adapter.deliver，两件套格式与电脑出包同一份代码）；⑤ 两件套拷进「放这里导入」：先写隐藏的 .part 再改名，.img 先、.s2arm 后
 * （TwoFileImport 只认不以点开头的文件、见到 .s2arm 才配对），半个包不会被扫到。只有成功才放进去，失败 / 取消不留半个包。
 *
 * <p>不做空间、机型、系统版本预检：真跑不下去报真原因（guest 输出里的【红】/ 🔴 行、进程数超上限、sha 不符）。
 * 没有安卓类型，宿主 JDK 单测直接跑（guest 与下载换成桩 / 本机 HTTP）。
 */
final class OnDevicePack {
    /** 原件入口（与「放这里导入」同在媒体目录下；TwoFileImport 只扫它自己那一层，不进这里）。 */
    static final String DROP = "放这里出包";
    /** 开发期推进手机的环境包：&lt;media&gt;/payload.pkg（有就先用它，sha256 照样由 rebuild 核）。 */
    static final String LOCAL_PAYLOAD = "payload.pkg";
    /**
     * 下载地址（按顺序试）：按版本钉死、不用 latest——APK 带的 payload-stamp 只对应它自己那一版的 payload.pkg。
     * %1$s = App 自己的 versionName；版本目录 / 标签同电脑端更新器（pack/jobs/updater.py R2_DOWNLOAD / RELEASE_DOWNLOAD：v&lt;版本&gt;）。
     * 先官方发版域名（R2），不通再 GitHub Release。sha256 照样由 PackPayload.rebuild 按 APK 带的戳记核。
     */
    static final String[] PAYLOAD_URLS = {
        "https://dl.s2arm.com/v%1$s/payload.pkg",
        "https://github.com/jhaizhou-ops/S2Arm/releases/download/v%1$s/payload.pkg",
    };
    /** 原件子目录最多认几层（同 oneclick.sh「子目录深 4 层内都算」）。 */
    static final int KEYS_DEPTH = 4;
    static final String KEYS = "prod.keys";

    /** 出包失败：message 是给玩家看的真实原因。 */
    static final class Failure extends IOException {
        Failure(String message) { super(message); }
        Failure(String message, Throwable cause) { super(message, cause); }
    }

    /** guest 里跑一条命令（生产：PackPayload.command + GlibcProcess；单测：桩）。返回退出码；failure 给执行层判的原因（进程数超上限等）。 */
    interface Guest {
        Run run(String program, List<String> args, Lines lines) throws IOException, InterruptedException;
    }

    /** 一次 guest 运行的结果。 */
    static final class Run {
        final int code;
        final String failure;   // 执行层判的失败原因（GlibcProcess.failure()）；没有为 null
        final boolean cancelled;
        Run(int code, String failure, boolean cancelled) { this.code = code; this.failure = failure; this.cancelled = cancelled; }
    }

    interface Lines { void line(String text); }

    /** 进度：步骤（{@link Step}）、百分比（-1 = 不知道）、逐行输出。 */
    interface Listener {
        void step(Step step, int percent);
        void line(String text);
    }

    enum Step { DOWNLOAD, PREPARE, PACK, ASSEMBLE, DELIVER }

    /** 下载（生产与单测都是真 HTTP；单测连本机 HttpServer）。 */
    interface Fetch {
        void fetch(String url, File part, Listener listener) throws IOException;
    }

    private OnDevicePack() { }

    static File dropDir(File media) { return new File(media, DROP); }

    /** 放这里出包里的 prod.keys（子目录 {@link #KEYS_DEPTH} 层内，按路径排序取第一份）；没有为 null。 */
    static File findKeys(File drop) {
        Deque<File[]> queue = new ArrayDeque<>();
        queue.add(new File[] {drop});
        List<File> found = new ArrayList<>();
        for (int depth = 0; depth <= KEYS_DEPTH && !queue.isEmpty(); depth++) {
            File[] level = queue.poll();
            List<File> next = new ArrayList<>();
            for (File dir : level) {
                File[] all = dir.listFiles();
                if (all == null) continue;
                for (File f : all) {
                    if (f.isFile() && f.getName().equalsIgnoreCase(KEYS)) found.add(f);
                    else if (f.isDirectory() && !f.getName().startsWith(".")) next.add(f);
                }
            }
            if (!found.isEmpty()) break;
            if (!next.isEmpty()) queue.add(next.toArray(new File[0]));
        }
        found.sort(null);
        return found.isEmpty() ? null : found.get(0);
    }

    /** 全新的出包目录：删掉 packOut 下上次留下的全部（取消 / 被杀的单不会自己清），建 run-&lt;now&gt;/。 */
    static File freshOut(File packOut, long now) throws IOException {
        File[] old = packOut.listFiles();
        if (old != null) for (File f : old) GameInstall.deleteTree(f);
        File out = new File(packOut, "run-" + now);
        if (!out.mkdirs()) throw new Failure("建不出出包目录：" + out);
        return out;
    }

    /** guest 里的 bash（rootfs 自带）。 */
    static String bash(PackPayload p) { return new File(p.rootfs(), "usr/bin/bash").getPath(); }

    /** oneclick.sh 的参数（bash 之后）：--target android、字体用环境包带的 s2a-fonts、事件流写 events。 */
    static List<String> oneclickArgs(PackPayload p, File drop, File keys, File out, File events) {
        return List.of(new File(p.s2a(), "pack/oneclick/oneclick.sh").getPath(), drop.getPath(),
            "--keys", keys.getPath(), "--fonts", p.fonts().getPath(), "--target", "android",
            "--out", out.getPath(), "--events", events.getPath());
    }

    /** two_piece.py 的参数（python 之后）：上游 adapter.deliver 打两件套，落到 out。 */
    static List<String> twoPieceArgs(PackPayload p, String program, String pack, File out, String name) {
        return List.of(new File(p.tool(), "tools/two_piece.py").getPath(), "--tool", p.s2a().getPath(),
            "--program", program, "--pack", pack, "--engine", new File(p.s2a(), "Binaries/Android/engine").getPath(),
            "--out", out.getPath(), "--name", name);
    }

    /** 事件流里最后一条 result（oneclick.sh 的 ev result）；没有为 null。 */
    static Map<String, Object> result(File events) throws IOException {
        if (!events.isFile()) return null;
        Map<String, Object> last = null;
        for (String line : Files.readAllLines(events.toPath(), StandardCharsets.UTF_8)) {
            Map<String, Object> ev = jsonLine(line);
            if (ev != null && "result".equals(ev.get("ev"))) last = ev;
        }
        return last;
    }

    /** 一行 JSON 对象；不是就 null。 */
    static Map<String, Object> jsonLine(String line) {
        String s = line.trim();
        if (!s.startsWith("{")) return null;
        try {
            return Json.object(Json.parse(s), "line");
        } catch (RuntimeException notJson) {
            return null;
        }
    }

    /**
     * 游戏名：control.nacp 的 ApplicationTitle，取法同电脑端游戏库（pack/jobs/library.py：语言 0 美式英语 → 14 简中 → 13 繁中，
     * pack/ns2_dump.py nacp_title：每项 0x300 字节、名字是前 0x200 字节 UTF-8 到第一个 0）。读不到用 fallback。
     */
    static String gameName(File nacp, String fallback) {
        try {
            byte[] n = Files.readAllBytes(nacp.toPath());
            if (n.length != 0x4000) return fallback;
            for (int lang : new int[] {0, 14, 13}) {
                int off = lang * 0x300, end = off;
                while (end < off + 0x200 && n[end] != 0) end++;
                if (end > off) return new String(n, off, end - off, StandardCharsets.UTF_8);
            }
        } catch (IOException | RuntimeException unreadable) {
            return fallback;
        }
        return fallback;
    }

    /**
     * 两件套放进「放这里导入」：各自先拷成隐藏的 .&lt;名&gt;.part 再改名（同卷改名是原子的），.img 先、.s2arm 后。
     * 已有同名的照常覆盖（同一款重出）。→ 落下的 {.s2arm, .img}
     */
    static File[] deliver(File s2arm, File img, File importDrop) throws IOException {
        if (!importDrop.isDirectory() && !importDrop.mkdirs()) throw new Failure("建不出导入文件夹：" + importDrop);
        File outImg = new File(importDrop, img.getName()), outPack = new File(importDrop, s2arm.getName());
        place(img, outImg);
        place(s2arm, outPack);
        return new File[] {outPack, outImg};
    }

    private static void place(File from, File to) throws IOException {
        File part = new File(to.getParentFile(), "." + to.getName() + ".part");
        try {
            Files.copy(from.toPath(), part.toPath(), StandardCopyOption.REPLACE_EXISTING);
            Files.move(part.toPath(), to.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
        } finally {
            Files.deleteIfExists(part.toPath());
        }
        Files.delete(from.toPath());
    }

    /** guest 输出里最后一条报红行（oneclick.sh 的 🔴 / 各脚本的【红】）；没有为 null。 */
    static String redLine(List<String> tail) {
        for (int i = tail.size() - 1; i >= 0; i--) {
            String s = tail.get(i);
            if (s.contains("🔴") || s.contains("【红】")) return s.trim();
        }
        return null;
    }

    /** 失败原因：执行层判的 > 报红行 > 退出码 + 最后几行。 */
    static String reason(String what, Run run, List<String> tail) {
        if (run.cancelled && run.failure == null) return what + "已取消";
        if (run.failure != null) return what + "失败：" + run.failure;
        String red = redLine(tail);
        if (red != null) return what + "失败：" + red;
        int from = Math.max(0, tail.size() - 3);
        return what + "失败（退出码 " + run.code + "）" + (tail.isEmpty() ? "" : "：" + String.join(" / ", tail.subList(from, tail.size())));
    }

    /** 留最后 n 行的收集器（报原因用），同时转给 listener。 */
    static final class Tail implements Lines {
        final List<String> lines = new ArrayList<>();
        private final Listener listener;
        private final int keep;
        Tail(Listener listener, int keep) { this.listener = listener; this.keep = keep; }
        @Override public synchronized void line(String text) {
            lines.add(text);
            if (lines.size() > keep) lines.remove(0);
            listener.line(text);
        }
        synchronized List<String> snapshot() { return new ArrayList<>(lines); }
    }

    /** 环境包从哪来：&lt;media&gt;/payload.pkg 在就用它；否则按 {@link #PAYLOAD_URLS} 依次下载到 files/payload.pkg.part。→ (文件, 用完要不要删) */
    static File[] obtainPayload(File media, File files, String version, Fetch fetch, Listener listener) throws IOException {
        File local = new File(media, LOCAL_PAYLOAD);
        if (local.isFile()) return new File[] {local, null};
        File part = new File(files, "payload.pkg.part");
        List<String> errors = new ArrayList<>();
        for (String pattern : PAYLOAD_URLS) {
            String url = String.format(Locale.ROOT, pattern, version);
            try {
                fetch.fetch(url, part, listener);
                return new File[] {part, part};
            } catch (IOException e) {
                errors.add(url + "：" + e.getMessage());
            }
        }
        throw new Failure("下载出包环境失败（" + String.join("；", errors) + "）");
    }

    /**
     * HTTP 下载，断点续传：part 已有字节就带 Range 接着下；服务器不认 Range（回 200）就从头写。进度按 Content-Length 折算。
     */
    static void download(String url, File part, Listener listener) throws IOException {
        long have = part.isFile() ? part.length() : 0;
        HttpURLConnection c = (HttpURLConnection) new URL(url).openConnection();
        c.setConnectTimeout(15000);
        c.setReadTimeout(30000);
        c.setInstanceFollowRedirects(true);
        if (have > 0) c.setRequestProperty("Range", "bytes=" + have + "-");
        int code = c.getResponseCode();
        if (code == 416 && have > 0) { c.disconnect(); return; }   // 已下全（服务器说没有更多字节）：sha 由 rebuild 核
        if (code != 200 && code != 206) { c.disconnect(); throw new IOException("HTTP " + code); }
        boolean append = code == 206;
        long total = c.getContentLengthLong();
        if (total >= 0 && append) total += have;
        long done = append ? have : 0;
        try (InputStream in = c.getInputStream(); OutputStream out = Files.newOutputStream(part.toPath(), StandardOpenOption.CREATE,
                append ? StandardOpenOption.APPEND : StandardOpenOption.TRUNCATE_EXISTING, StandardOpenOption.WRITE)) {
            byte[] b = new byte[1 << 16];
            int lastPct = -2;
            for (int r; (r = in.read(b)) >= 0; ) {
                out.write(b, 0, r);
                done += r;
                int pct = total > 0 ? (int) (done * 100 / total) : -1;
                if (pct != lastPct) { listener.step(Step.DOWNLOAD, pct); lastPct = pct; }
            }
        } finally {
            c.disconnect();
        }
        if (total > 0 && done != total) throw new IOException("只下了 " + done + " / " + total + " 字节");
    }

    /** 读 APK 带的 manifest.json：payload_bytes 与 sha256 表。 */
    static long payloadBytes(Map<String, Object> manifest) {
        Object v = manifest.get("payload_bytes");
        return v instanceof Number ? ((Number) v).longValue() : 0;
    }

    @SuppressWarnings("unchecked")
    static Map<String, String> payloadSha(Map<String, Object> manifest) {
        Object v = manifest.get("sha256");
        Map<String, String> out = new java.util.LinkedHashMap<>();
        if (v instanceof Map) for (Map.Entry<String, Object> e : ((Map<String, Object>) v).entrySet()) out.put(e.getKey(), String.valueOf(e.getValue()));
        return out;
    }

    /**
     * 出一次包（环境已就绪之后）。→ 放进「放这里导入」的 {.s2arm, .img}。
     * @param packOut files/pack-out（每次清空，建 run-&lt;now&gt;）
     */
    static File[] pack(PackPayload p, File media, File packOut, long now, Guest guest, Listener listener)
            throws IOException, InterruptedException {
        File drop = dropDir(media);
        if (!drop.isDirectory() && !drop.mkdirs()) throw new Failure("建不出「" + DROP + "」文件夹：" + drop);
        File keys = findKeys(drop);
        if (keys == null) throw new Failure("「" + DROP + "」里没有 " + KEYS + "（和原件放在一起，子目录 " + KEYS_DEPTH + " 层内都算）");
        File out = freshOut(packOut, now), events = new File(out, "events.jsonl");
        listener.step(Step.PACK, -1);
        Tail tail = new Tail(listener, 40);
        Run run = guest.run(bash(p), oneclickArgs(p, drop, keys, new File(out, "oneclick"), events), tail);
        if (run.code != 0 || run.failure != null || run.cancelled) throw new Failure(reason("出包", run, tail.snapshot()));
        Map<String, Object> result = result(events);
        if (result == null || !Boolean.TRUE.equals(result.get("ok")))
            throw new Failure("出包没有报告交付物" + (result != null && result.get("msg") != null ? "：" + result.get("msg") : ""));
        String program = String.valueOf(result.get("program")), packDir = String.valueOf(result.get("pack"));
        String name = gameName(new File(out, "oneclick/extract/ctl/control.nacp"), "");
        listener.step(Step.ASSEMBLE, -1);
        Tail tail2 = new Tail(listener, 40);
        File delivery = new File(out, "delivery");
        Run assemble = guest.run(p.python().getPath(), twoPieceArgs(p, program, packDir, delivery, name), tail2);
        if (assemble.code != 0 || assemble.failure != null || assemble.cancelled) throw new Failure(reason("打两件套", assemble, tail2.snapshot()));
        Map<String, Object> done = null;
        for (String line : tail2.snapshot()) {
            Map<String, Object> ev = jsonLine(line);
            if (ev != null && "result".equals(ev.get("ev"))) done = ev;
        }
        if (done == null || !Boolean.TRUE.equals(done.get("ok"))) throw new Failure("打两件套没有报告结果：" + String.join(" / ", tail2.snapshot()));
        File s2arm = new File(String.valueOf(done.get("s2arm"))), img = new File(String.valueOf(done.get("img")));
        if (!s2arm.isFile() || !img.isFile()) throw new Failure("两件套不全：" + s2arm + "、" + img);
        listener.step(Step.DELIVER, -1);
        // 两件套的 sha256 记进出包日志（与电脑出包对拍用；导入后 .s2arm 会被删、.img 挪走）
        listener.line("两件套 sha256：" + s2arm.getName() + " " + sha256(s2arm) + "，" + img.getName() + " " + sha256(img));
        File[] placed = deliver(s2arm, img, TwoFileImport.dropDir(media));
        GameInstall.deleteTree(out);   // 交付完就清掉（解包 / 产物根十几 GB）
        return placed;
    }

    static String sha256(File f) throws IOException {
        java.security.MessageDigest md;
        try {
            md = java.security.MessageDigest.getInstance("SHA-256");
        } catch (java.security.NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        }
        try (InputStream in = Files.newInputStream(f.toPath())) {
            byte[] b = new byte[1 << 20];
            for (int r; (r = in.read(b)) >= 0; ) md.update(b, 0, r);
        }
        StringBuilder s = new StringBuilder();
        for (byte x : md.digest()) s.append(String.format(Locale.ROOT, "%02x", x & 0xff));
        return s.toString();
    }

    /** 读全文（小文件）。 */
    static String read(InputStream in) throws IOException {
        StringBuilder s = new StringBuilder();
        try (BufferedReader r = new BufferedReader(new java.io.InputStreamReader(in, StandardCharsets.UTF_8))) {
            char[] b = new char[4096];
            for (int n; (n = r.read(b)) >= 0; ) s.append(b, 0, n);
        }
        return s.toString();
    }
}
