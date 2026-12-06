package org.s2arm.android.pack;

import java.io.BufferedReader;
import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * 在 App 进程里起一个 rootfs 里的 glibc 程序（设备端出包的执行层）。
 *
 * <p>argv（vivo 12-06 T9–T14 证过的约定，与垫片改写子进程的形态相同）：
 * <pre>/system/bin/linker64 &lt;sourceDir&gt;!/lib/arm64-v8a/libs2a_gldboot.so &lt;rootfs ld.so&gt; --argv0 &lt;argv0&gt; &lt;程序&gt; &lt;参数…&gt;</pre>
 * 环境：继承来的 LD_*（属于 App 自己的 bionic 进程，linker64 也会照用）与旧的 S2A_LDSO* / S2A_GLD_* / S2A_SELF_EXE 全清，
 * 再放 PackEnv.variables() 与 S2A_SELF_EXE=&lt;程序&gt;（/proc/self/exe 指的是装载器，垫片据此答程序本身）。
 *
 * <p>取消：java.lang.Process 在安卓上没有进程号，起进程后按 /proc 认出顶层（父进程是本进程、cmdline 等于 argv）；取消时
 * 先对顶层和全部子孙发 SIGSTOP（停住就不会再 fork），反复扫到没有新进程，再统一 SIGKILL，最后 destroyForcibly。
 * 已经脱离这棵树的进程（父进程先退出、被 init 收养的孙进程）找不到——跳板起的顶层若先 setsid，可以改成按进程组杀。
 */
public final class GlibcProcess {
    /** 逐行输出；stderr=true 表示来自标准错误（合并输出时总是 false）。 */
    public interface LineSink {
        void line(boolean stderr, String text);
    }

    /** 发信号（生产用 AndroidSignals，单测用记录桩）。 */
    public interface Signals {
        void stop(int pid);

        void kill(int pid);
    }

    /** 顶层退出后等输出读完的上限：还有进程占着管道（脱离了树的后台进程）就不再等。 */
    static final long DRAIN_MS = 5000;
    private static final Object START_LOCK = new Object();
    private static final Set<Integer> CLAIMED = new HashSet<>();
    private static final Set<String> RESERVED = Set.of("S2A_LDSO", "S2A_LDSO_BOOT", "S2A_GLD_PRELOAD", "S2A_GLD_LIBPATH", "S2A_SELF_EXE");

    public static Command command(PackEnv env, String program, String... args) {
        return new Command(env, program, List.of(args));
    }

    public static final class Command {
        private final PackEnv env;
        private final String program;
        private final List<String> args;
        private String argv0;
        private File cwd;
        private boolean merge = true;
        private final Map<String, String> extra = new LinkedHashMap<>();
        Map<String, String> inherited = System.getenv();
        File proc = new File("/proc");

        private Command(PackEnv env, String program, List<String> args) {
            if (!new File(program).isAbsolute()) throw new IllegalArgumentException("程序要给绝对路径：" + program);
            this.env = env;
            this.program = program;
            this.args = args;
            this.argv0 = program;
        }

        /** 程序看到的 argv[0]（缺省 = 程序路径）。 */
        public Command argv0(String v) { argv0 = v; return this; }

        /** 工作目录（缺省 = HOME）。 */
        public Command cwd(File dir) { cwd = dir; return this; }

        /** 额外变量；LD_* 与跳板约定的 S2A_* 由 PackEnv 给，这里不收。 */
        public Command env(String key, String value) {
            if (key.startsWith("LD_") || RESERVED.contains(key))
                throw new IllegalArgumentException(key + " 由 PackEnv 给（跳板模式下 LD_PRELOAD / LD_LIBRARY_PATH 走 S2A_GLD_PRELOAD / S2A_GLD_LIBPATH）");
            extra.put(key, value);
            return this;
        }

        /** 标准错误分开读（缺省合并进标准输出）。 */
        public Command separateStderr() { merge = false; return this; }

        public List<String> argv() {
            List<String> a = new ArrayList<>(List.of(env.linker(), env.boot(), env.ldso(), "--argv0", argv0, program));
            a.addAll(args);
            return Collections.unmodifiableList(a);
        }

        public Map<String, String> environment() {
            Map<String, String> e = new LinkedHashMap<>();
            for (Map.Entry<String, String> kv : inherited.entrySet()) {
                String k = kv.getKey();
                if (k.startsWith("LD_") || RESERVED.contains(k)) continue;
                e.put(k, kv.getValue());
            }
            e.putAll(env.variables());
            e.put("S2A_SELF_EXE", program);
            e.putAll(extra);
            return e;
        }

        public GlibcProcess start(LineSink sink, Signals signals) throws IOException {
            List<String> argv = argv();
            ProcessBuilder pb = new ProcessBuilder(argv).directory(cwd != null ? cwd : env.home()).redirectErrorStream(merge);
            pb.environment().clear();
            pb.environment().putAll(environment());
            ProcTree tree = new ProcTree(proc);
            Process p;
            int pid = -1;
            synchronized (START_LOCK) {
                p = pb.start();
                int self = tree.self();
                if (self > 0) pid = tree.findChild(self, argv, CLAIMED);
                if (pid > 0) CLAIMED.add(pid);
            }
            p.getOutputStream().close();   // 没有标准输入：guest 读 stdin 立刻 EOF，不会挂住
            GlibcProcess g = new GlibcProcess(p, pid, tree, signals, sink);
            if (pid <= 0) g.emit("[GlibcProcess] 没认出顶层进程号（/proc 不可读或进程已退出），取消只能结束顶层进程");
            g.read(p.getInputStream(), false);
            if (!merge) g.read(p.getErrorStream(), true);
            return g;
        }
    }

    private final Process process;
    private final int pid;
    private final ProcTree tree;
    private final Signals signals;
    private final LineSink sink;
    private final List<Thread> readers = new ArrayList<>();
    private volatile boolean cancelled;

    private GlibcProcess(Process process, int pid, ProcTree tree, Signals signals, LineSink sink) {
        this.process = process;
        this.pid = pid;
        this.tree = tree;
        this.signals = signals;
        this.sink = sink;
    }

    /** 顶层进程号；没认出来是 -1。 */
    public int pid() { return pid; }

    public boolean cancelled() { return cancelled; }

    private void emit(String text) {
        try {
            sink.line(true, text);
        } catch (RuntimeException ignored) {
            // 回调出错不影响进程
        }
    }

    private void read(InputStream in, boolean stderr) {
        Thread t = new Thread(() -> {
            try (BufferedReader r = new BufferedReader(new InputStreamReader(in, StandardCharsets.UTF_8))) {
                for (String l; (l = r.readLine()) != null; ) {
                    try {
                        sink.line(stderr, l);
                    } catch (RuntimeException ignored) {
                        // 回调出错也要把管道读空，否则 guest 写满管道会挂住
                    }
                }
            } catch (IOException ignored) {
                // 管道被关
            }
        }, "glibc-" + (stderr ? "err" : "out"));
        t.setDaemon(true);
        readers.add(t);
        t.start();
    }

    /** 等顶层退出并读完输出，返回退出码（被信号杀为 128+信号）。 */
    public int waitFor() throws InterruptedException {
        int rc = process.waitFor();
        for (Thread t : readers) t.join(DRAIN_MS);
        for (Thread t : readers) {
            if (t.isAlive()) { emit("[GlibcProcess] 顶层已退出，仍有进程占着输出管道，不再等它的输出"); break; }
        }
        synchronized (START_LOCK) { CLAIMED.remove(pid); }
        return rc;
    }

    /** 取消：停住整棵进程树再全部杀掉；可重复调用。 */
    public void cancel() {
        synchronized (this) {
            if (cancelled) return;
            cancelled = true;
        }
        if (pid > 0 && process.isAlive()) {
            Set<Integer> stopped = new LinkedHashSet<>();
            for (int round = 0; round < 16; round++) {
                Set<Integer> now = new LinkedHashSet<>();
                now.add(pid);
                now.addAll(ProcTree.descendants(tree.parents(), pid));
                now.removeAll(stopped);
                if (now.isEmpty()) break;
                for (int p : now) { signals.stop(p); stopped.add(p); }
            }
            for (int p : stopped) signals.kill(p);
        }
        process.destroyForcibly();
    }
}
