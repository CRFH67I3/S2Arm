package org.s2arm.android;

import com.sun.net.httpserver.HttpServer;

import java.io.File;
import java.io.IOException;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

import org.s2arm.android.pack.PackPayload;

/**
 * 在手机上出包（OnDevicePack，宿主 JDK 真跑；guest 换成桩、下载连本机 HttpServer）。期望都在测试里手写：
 *   ① prod.keys：4 层内找得到、第 5 层找不到、隐藏目录不进、浅的优先
 *   ② 全新出包目录：上次留下的全删（外指符号链接不跟随，外面的文件还在），建 run-&lt;时刻&gt;
 *   ③ oneclick.sh / two_piece.py 的参数逐字等于约定
 *   ④ 事件流取最后一条 result；游戏名按 control.nacp 语言 0 → 14 → 13，大小不对用回退名
 *   ⑤ 整条流程（桩 guest）：两件套进「放这里导入」、没有 .part 残留、出包目录清掉、日志里有两件套的 sha256
 *   ⑥ 负对照：guest 退出码非 0（报红行进原因）/ 执行层判失败 / 没有 prod.keys / result ok=false / 两件套没报结果 —— 都不往「放这里导入」放东西
 *   ⑦ 下载：断点续传（206 接着写）、服务器不认 Range（200 从头写）、404 报错；环境包来源：本地 payload.pkg 优先，否则按常量顺序试、前一个失败换下一个
 *   ⑧ TwoFileImport 不扫「放这里出包」：里面放一对两件套，扫描不调原生一步、文件原样在
 */
public final class OnDevicePackTest {
    private static int failures, checks;

    private static void check(boolean ok, String what) {
        checks++;
        System.out.println((ok ? "✓ " : "✗ ") + what);
        if (!ok) failures++;
    }

    private static void eq(Object got, Object want, String what) {
        check(want.equals(got), what + "：" + got + (want.equals(got) ? "" : "（期望 " + want + "）"));
    }

    private interface Body { void run() throws Exception; }

    private static void throwsWith(Body b, String needle, String what) {
        try {
            b.run();
            check(false, what + "：没有报错");
        } catch (Exception e) {
            check(String.valueOf(e.getMessage()).contains(needle), what + "：" + e.getMessage());
        }
    }

    private static File write(File f, String text) throws IOException {
        f.getParentFile().mkdirs();
        Files.write(f.toPath(), text.getBytes(StandardCharsets.UTF_8));
        return f;
    }

    private static String sha(byte[] b) throws Exception {
        StringBuilder s = new StringBuilder();
        for (byte x : MessageDigest.getInstance("SHA-256").digest(b)) s.append(String.format("%02x", x & 0xff));
        return s.toString();
    }

    private static final class Rec implements OnDevicePack.Listener {
        final List<String> lines = new ArrayList<>();
        final List<OnDevicePack.Step> steps = new ArrayList<>();
        @Override public void step(OnDevicePack.Step s, int p) { if (steps.isEmpty() || steps.get(steps.size() - 1) != s) steps.add(s); }
        @Override public void line(String t) { lines.add(t); }
    }

    public static void main(String[] args) throws Exception {
        File root = Files.createTempDirectory("s2a-odpack").toFile();

        // ① prod.keys
        File d1 = new File(root, "k1");
        write(new File(d1, "a/b/c/d/prod.keys"), "x");
        eq(OnDevicePack.findKeys(d1), new File(d1, "a/b/c/d/prod.keys"), "第 4 层子目录里的 prod.keys 找得到");
        File d2 = new File(root, "k2");
        write(new File(d2, "a/b/c/d/e/prod.keys"), "x");
        eq(String.valueOf(OnDevicePack.findKeys(d2)), "null", "第 5 层找不到");
        File d3 = new File(root, "k3");
        write(new File(d3, ".hidden/prod.keys"), "x");
        eq(String.valueOf(OnDevicePack.findKeys(d3)), "null", "隐藏目录不进");
        File d4 = new File(root, "k4");
        write(new File(d4, "a/prod.keys"), "x");
        write(new File(d4, "PROD.KEYS"), "x");
        eq(OnDevicePack.findKeys(d4), new File(d4, "PROD.KEYS"), "浅的优先、不分大小写");

        // ② 全新出包目录
        File packOut = new File(root, "pack-out"), outside = write(new File(root, "outside/keep.txt"), "keep");
        write(new File(packOut, "run-1/oneclick/extract/big.bin"), "old");
        new File(packOut, "run-1/oneclick").mkdirs();
        Files.createSymbolicLink(new File(packOut, "run-1/link").toPath(), outside.getParentFile().toPath());
        File fresh = OnDevicePack.freshOut(packOut, 7);
        eq(fresh, new File(packOut, "run-7"), "新目录 run-<时刻>");
        String[] left = packOut.list();
        eq(left == null ? -1 : left.length, 1, "上次留下的全删了，只剩新目录");
        check(outside.isFile(), "外指符号链接没被跟随：外面的文件还在");

        // ③ 参数
        PackPayload p = new PackPayload(new File(root, "env"));
        File media = new File(root, "media"), drop = OnDevicePack.dropDir(media);
        File keys = write(new File(drop, "prod.keys"), "k"), out = new File(root, "o"), events = new File(out, "events.jsonl");
        String env = new File(root, "env").getPath();
        eq(OnDevicePack.bash(p), env + "/rootfs/usr/bin/bash", "guest bash");
        eq(OnDevicePack.oneclickArgs(p, drop, keys, out, events), List.of(env + "/tool/s2a/pack/oneclick/oneclick.sh", drop.getPath(),
            "--keys", keys.getPath(), "--fonts", env + "/s2a-fonts", "--target", "android", "--out", out.getPath(), "--events", events.getPath()),
            "oneclick.sh 参数");
        eq(OnDevicePack.twoPieceArgs(p, "/P", "/Q", out, "名字"), List.of(env + "/tool/tools/two_piece.py", "--tool", env + "/tool/s2a",
            "--program", "/P", "--pack", "/Q", "--engine", env + "/tool/s2a/Binaries/Android/engine", "--out", out.getPath(), "--name", "名字"),
            "two_piece.py 参数");

        // ④ 事件流与游戏名
        write(events, "{\"ev\":\"say\",\"t\":1,\"msg\":\"x\"}\nnot json\n{\"ev\":\"result\",\"t\":2,\"ok\":false}\n{\"ev\":\"result\",\"t\":3,\"ok\":true,\"program\":\"/a\",\"pack\":\"/b\"}\n");
        Map<String, Object> r = OnDevicePack.result(events);
        eq(r.get("program"), "/a", "取最后一条 result");
        byte[] nacp = new byte[0x4000];
        byte[] zh = "简中名".getBytes(StandardCharsets.UTF_8);
        System.arraycopy(zh, 0, nacp, 14 * 0x300, zh.length);
        File nf = new File(root, "control.nacp");
        Files.write(nf.toPath(), nacp);
        eq(OnDevicePack.gameName(nf, "回退"), "简中名", "语言 0 空 → 取 14 简中");
        byte[] en = "English".getBytes(StandardCharsets.UTF_8);
        System.arraycopy(en, 0, nacp, 0, en.length);
        Files.write(nf.toPath(), nacp);
        eq(OnDevicePack.gameName(nf, "回退"), "English", "语言 0 有 → 取它");
        Files.write(nf.toPath(), new byte[100]);
        eq(OnDevicePack.gameName(nf, "回退"), "回退", "大小不对 → 回退名");

        // ⑤ 整条流程（桩 guest：oneclick 写事件流和交付目录，two_piece 写两件套并打 result 行）
        byte[] packBytes = "S2ARM-PACK".getBytes(StandardCharsets.UTF_8), imgBytes = "S2AIMG01-IMAGE".getBytes(StandardCharsets.UTF_8);
        Rec rec = new Rec();
        File[] placed = OnDevicePack.pack(p, media, packOut, 9, fakeGuest(packBytes, imgBytes, 0, null, true, true), rec);
        File importDrop = TwoFileImport.dropDir(media);
        eq(placed[0], new File(importDrop, "游戏.s2arm"), ".s2arm 进了「放这里导入」");
        eq(new String(Files.readAllBytes(placed[1].toPath()), StandardCharsets.UTF_8), "S2AIMG01-IMAGE", ".img 内容原样");
        String[] names = importDrop.list();
        java.util.Arrays.sort(names);
        eq(String.join(",", names), "游戏.img,游戏.s2arm", "导入文件夹里只有两件套，没有 .part");
        check(!new File(packOut, "run-9").exists(), "交付后出包目录清掉");
        check(rec.lines.contains("两件套 sha256：游戏.s2arm " + sha(packBytes) + "，游戏.img " + sha(imgBytes)), "日志里有两件套的 sha256");
        eq(rec.steps, List.of(OnDevicePack.Step.PACK, OnDevicePack.Step.ASSEMBLE, OnDevicePack.Step.DELIVER), "步骤顺序");
        for (File f : placed) f.delete();

        // ⑥ 负对照
        throwsWith(() -> OnDevicePack.pack(p, media, packOut, 10, fakeGuest(packBytes, imgBytes, 1, null, true, true), new Rec()),
            "🔴 解包失败：钥匙不对", "oneclick 退出码 1：原因带报红行");
        throwsWith(() -> OnDevicePack.pack(p, media, packOut, 11, fakeGuest(packBytes, imgBytes, 0, "出包进程组同时存活 30 个进程", true, true), new Rec()),
            "出包进程组同时存活 30 个进程", "执行层判失败：原因照传");
        throwsWith(() -> OnDevicePack.pack(p, media, packOut, 12, fakeGuest(packBytes, imgBytes, 0, null, false, true), new Rec()),
            "出包没有报告交付物", "result ok=false");
        throwsWith(() -> OnDevicePack.pack(p, media, packOut, 13, fakeGuest(packBytes, imgBytes, 0, null, true, false), new Rec()),
            "打两件套没有报告结果", "two_piece 没打 result 行");
        keys.delete();
        throwsWith(() -> OnDevicePack.pack(p, media, packOut, 14, fakeGuest(packBytes, imgBytes, 0, null, true, true), new Rec()),
            "没有 prod.keys", "没有 prod.keys");
        String[] after = importDrop.list();
        eq(after == null ? 0 : after.length, 0, "失败的单都没往「放这里导入」放东西");

        // ⑦ 下载
        byte[] body = new byte[300_000];
        for (int i = 0; i < body.length; i++) body[i] = (byte) (i * 31);
        boolean[] honourRange = {true};
        HttpServer server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        server.createContext("/pkg", ex -> {
            String range = ex.getRequestHeaders().getFirst("Range");
            int from = range != null && honourRange[0] ? Integer.parseInt(range.replaceAll("bytes=(\\d+)-", "$1")) : 0;
            ex.sendResponseHeaders(from > 0 ? 206 : 200, body.length - from);
            try (OutputStream o = ex.getResponseBody()) { o.write(body, from, body.length - from); }
        });
        server.start();
        String url = "http://127.0.0.1:" + server.getAddress().getPort() + "/pkg";
        File part = new File(root, "payload.pkg.part");
        Files.write(part.toPath(), java.util.Arrays.copyOf(body, 100_000));
        OnDevicePack.download(url, part, new Rec());
        check(java.util.Arrays.equals(Files.readAllBytes(part.toPath()), body), "断点续传：206 接着写，结果等于整份");
        honourRange[0] = false;
        Files.write(part.toPath(), "garbage".getBytes(StandardCharsets.UTF_8));
        OnDevicePack.download(url, part, new Rec());
        check(java.util.Arrays.equals(Files.readAllBytes(part.toPath()), body), "服务器不认 Range（200）：从头写");
        throwsWith(() -> OnDevicePack.download(url.replace("/pkg", "/none"), part, new Rec()), "HTTP 404", "404 报错");
        server.stop(0);

        File files = new File(root, "files");
        files.mkdirs();
        List<String> tried = new ArrayList<>();
        File[] got = OnDevicePack.obtainPayload(media, files, "0.7.1", (u, f, l) -> {
            tried.add(u);
            if (tried.size() == 1) throw new IOException("连不上");
            Files.write(f.toPath(), body);
        }, new Rec());
        eq(tried, List.of("https://dl.s2arm.com/v0.7.1/payload.pkg",
            "https://github.com/jhaizhou-ops/S2Arm/releases/download/v0.7.1/payload.pkg"), "按版本钉死：先 R2、不通再 GitHub");
        eq(got[0], new File(files, "payload.pkg.part"), "下载的环境包落 files/payload.pkg.part，用完要删");
        throwsWith(() -> OnDevicePack.obtainPayload(media, files, "0.7.1", (u, f, l) -> { throw new IOException("断网"); }, new Rec()),
            "下载出包环境失败", "两个地址都不通：报真原因");
        write(new File(media, "payload.pkg"), "local");
        tried.clear();
        got = OnDevicePack.obtainPayload(media, files, "0.7.1", (u, f, l) -> tried.add(u), new Rec());
        check(got[0].equals(new File(media, "payload.pkg")) && got[1] == null && tried.isEmpty(), "本地 payload.pkg 优先，不下载、不删");

        // ⑧ TwoFileImport 不扫「放这里出包」（.s2arm 内容够 6 字节、不是 zstd 魔数：TwoFileImport.copying 判拷完，放在导入文件夹里就会进原生一步）
        File m2 = new File(root, "media2");
        write(new File(OnDevicePack.dropDir(m2), "半成品.s2arm"), "not-zstd-but-complete");
        write(new File(OnDevicePack.dropDir(m2), "半成品.img"), "y");
        int[] staged = {0};
        List<TwoFileImport.Result> results = new ArrayList<>();
        TwoFileImport.scan(m2, new File(root, "priv2"), (s, i, st) -> { staged[0]++; return new String[] {"ok", "", ""}; }, null,
            (res, inst) -> results.add(res));
        check(staged[0] == 0 && results.isEmpty(), "扫描没碰「放这里出包」里的文件（原生一步调了 " + staged[0] + " 次，结论 " + results.size() + " 条）");
        check(new File(OnDevicePack.dropDir(m2), "半成品.s2arm").isFile() && new File(OnDevicePack.dropDir(m2), "半成品.img").isFile(), "两个文件原样在");
        // 负对照：同样一对放进「放这里导入」，扫描就会去调原生一步
        write(new File(TwoFileImport.dropDir(m2), "半成品.s2arm"), "not-zstd-but-complete");
        TwoFileImport.scan(m2, new File(root, "priv2"), (s, i, st) -> { staged[0]++; return new String[] {"bad_file", "", "test"}; }, null,
            (res, inst) -> results.add(res));
        check(staged[0] > 0, "负对照：放进「放这里导入」的会被扫到（原生一步调了 " + staged[0] + " 次）");

        GameInstall.deleteTree(root);
        System.out.println((failures == 0 ? "PASS" : "FAIL") + " OnDevicePackTest: " + checks + " checks, " + failures + " failed");
        if (failures > 0) System.exit(1);
    }

    /** 桩 guest：第一次调用当 oneclick（写事件流与交付目录），第二次当 two_piece（写两件套，按需打 result 行）。 */
    private static OnDevicePack.Guest fakeGuest(byte[] packBytes, byte[] imgBytes, int rc, String failure, boolean ok, boolean report) {
        int[] n = {0};
        return (program, args, lines) -> {
            if (n[0]++ == 0) {
                File out = new File(args.get(args.indexOf("--out") + 1)), ev = new File(args.get(args.indexOf("--events") + 1));
                File prog = new File(out, "android-delivery/program"), pk = new File(out, "android-delivery/pack");
                prog.mkdirs(); pk.mkdirs();
                byte[] nacp = new byte[0x4000];
                byte[] name = "游戏".getBytes(StandardCharsets.UTF_8);
                System.arraycopy(name, 0, nacp, 0, name.length);
                new File(out, "extract/ctl").mkdirs();
                Files.write(new File(out, "extract/ctl/control.nacp").toPath(), nacp);
                lines.line("[12:00:00] ▶ 解包开始");
                if (rc != 0) lines.line("[12:00:01] 🔴 解包失败：钥匙不对");
                Files.write(ev.toPath(), ("{\"ev\":\"result\",\"t\":1,\"ok\":" + ok + ",\"program\":\"" + prog + "\",\"pack\":\"" + pk + "\"}\n")
                    .getBytes(StandardCharsets.UTF_8));
                return new OnDevicePack.Run(rc, failure, failure != null);
            }
            File out = new File(args.get(args.indexOf("--out") + 1));
            String name = args.get(args.indexOf("--name") + 1);
            out.mkdirs();
            File s2arm = new File(out, name + ".s2arm"), img = new File(out, name + ".img");
            Files.write(s2arm.toPath(), packBytes);
            Files.write(img.toPath(), imgBytes);
            if (report) lines.line("{\"ev\":\"result\",\"ok\":true,\"s2arm\":\"" + s2arm + "\",\"img\":\"" + img + "\"}");
            return new OnDevicePack.Run(0, null, false);
        };
    }
}
