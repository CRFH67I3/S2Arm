// 驱动建管线必崩的安全阀（android/native/nvn/nvn_vk_fatal_mark.h）单测。每一局 = 一个子进程（真 fork，崩的那局真吃 SIGSEGV、
//   在信号处理里调 nvk_fm_crash），下一局在父进程里重新打开同一个标记文件看名单。期望值全由用例自己定的程序键推出，不跑被测实现算。
// ① 建 A 时原生崩溃 → 下一局 A 在名单、B 不在；A 的两把键各取回一次、第二次不取
// ② 负对照：换驱动版本 → 名单作废，A 不跳
// ③ 上一局在建 A 时被杀 / 正常退出（标记残留、但没原生崩溃）→ 不记名单
// ④ 崩溃被恢复、建管线照常做完（end 撤回崩溃槽），之后这条线程被杀在建 C → 不记名单
// ⑤ 名单上限：连崩 NVK_FM_LIST + 1 个不同的对 → 名单 NVK_FM_LIST 条，最早的被挤掉、最新的在
// ⑥ 两条线程：崩的是线程乙（在建 E），线程甲同时在建 D → 只记 E
// ⑦ SPIR-V 分行：行数 / 每行字节、按行拼回逐字节相等
#include "nvn_vk_fatal_mark.h"
#include <signal.h>
#include <stdlib.h>
#include <sched.h>
#include <sys/wait.h>

static int g_red;
static char g_lines[64][2400];
static int g_nlines;
static void cap_log(int red, const char *line) {
    if (red) ++g_red;
    if (g_nlines < 64) snprintf(g_lines[g_nlines++], sizeof g_lines[0], "%s", line);
}
static int g_fail;
#define CHECK(name, want, got) do { long long w_ = (long long)(want), g_ = (long long)(got); \
    if (w_ != g_) { fprintf(stderr, "%s 期望 %lld 读到 %lld\n", name, w_, g_); g_fail = 1; } \
    else printf("%s 期望 %lld 读到 %lld\n", name, w_, g_); } while (0)

static char g_dir[256];
static const struct nvk_fm_drv DRV1 = {.vendor = 0x5143, .device = 0x43050a01, .version = 0x80000000u | 512u, .uuid = {1, 2, 3}};
static const struct nvk_fm_drv DRV2 = {.vendor = 0x5143, .device = 0x43050a01, .version = 0x80000000u | 744u, .uuid = {9, 9, 9}};

static void on_segv(int sig) { (void)sig; }
static struct nvk_fm *g_child_fm;
static void segv_handler(int sig) { (void)sig; nvk_fm_crash(g_child_fm); _exit(9); }

// 一局：打开 → 按 how 做 → 退出。how：'c' 建 (vs,fs) 时真空指针崩；'k' 建着时被杀（_exit，不崩）；'r' 崩溃被恢复后建完、再建 (vs2,fs2) 时被杀
static int run_session(const struct nvk_fm_drv *drv, char how, uint64_t vs, uint64_t fs, uint64_t vs2, uint64_t fs2) {
    pid_t p = fork();
    if (p == 0) {
        static struct nvk_fm m = NVK_FM_INIT;
        nvk_fm_open(&m, g_dir, drv, NULL);
        g_child_fm = &m;
        signal(SIGSEGV, segv_handler);
        int s = nvk_fm_begin(&m, NVK_FM_WARM, vs, fs, "pipe st prim=4");
        if (s < 0) _exit(3);
        if (how == 'c') { *(volatile uint32_t *)(uintptr_t)0x1c8 = 0; _exit(4); }
        if (how == 'k') _exit(0);
        if (how == 'r') {
            nvk_fm_crash(&m);   // 恢复路径：致命处理记了槽、故障被认领后线程继续
            nvk_fm_end(&m, s);
            if (nvk_fm_begin(&m, NVK_FM_WARM, vs2, fs2, "pipe") < 0) _exit(5);
            _exit(0);
        }
        _exit(6);
    }
    int st = 0;
    waitpid(p, &st, 0);
    return WIFEXITED(st) ? WEXITSTATUS(st) : -1;
}
struct two { struct nvk_fm *m; uint64_t vs, fs; int crash; volatile int *ready; };
static void *two_thread(void *a) {
    struct two *t = a;
    int s = nvk_fm_begin(t->m, NVK_FM_WARM, t->vs, t->fs, "pipe");
    (void)s;
    __atomic_add_fetch(t->ready, 1, __ATOMIC_SEQ_CST);
    if (t->crash) { while (__atomic_load_n(t->ready, __ATOMIC_SEQ_CST) < 2) sched_yield(); *(volatile uint32_t *)(uintptr_t)0x1c8 = 0; }
    for (;;) pause();
    return NULL;
}
static int run_two_threads(void) {
    pid_t p = fork();
    if (p == 0) {
        static struct nvk_fm m = NVK_FM_INIT;
        nvk_fm_open(&m, g_dir, &DRV1, NULL);
        g_child_fm = &m;
        signal(SIGSEGV, segv_handler);
        static volatile int ready;
        static struct two a, b;
        a = (struct two){&m, 0xd1, 0xd2, 0, &ready};
        b = (struct two){&m, 0xe1, 0xe2, 1, &ready};
        pthread_t ta, tb;
        pthread_create(&ta, NULL, two_thread, &a);
        pthread_create(&tb, NULL, two_thread, &b);
        pthread_join(tb, NULL);
        _exit(7);
    }
    int st = 0;
    waitpid(p, &st, 0);
    return WIFEXITED(st) ? WEXITSTATUS(st) : -1;
}
static void reopen(struct nvk_fm *m, const struct nvk_fm_drv *drv) { g_red = 0; g_nlines = 0; nvk_fm_open(m, g_dir, drv, cap_log); }
static void fresh_dir(const char *tag) {
    snprintf(g_dir, sizeof g_dir, "%s/fm_%s", getenv("TMPDIR") ? getenv("TMPDIR") : "/tmp", tag);
    mkdir(g_dir, 0700);
    char p[300]; snprintf(p, sizeof p, "%s" NVK_FM_SUBDIR_SUFFIX "/%s", g_dir, NVK_FM_NAME); unlink(p);
}

int main(void) {
    (void)on_segv;
    static struct nvk_fm m = NVK_FM_INIT;
    // ①
    fresh_dir("crash");
    CHECK("① 崩的那局子进程退出码（信号处理 _exit(9)）", 9, run_session(&DRV1, 'c', 0xa1, 0xa2, 0, 0));
    reopen(&m, &DRV1);
    CHECK("① 下一局 A 在名单", 0, nvk_fm_listed(&m, 0xa1, 0xa2));
    CHECK("① 下一局 B 不在名单", -1, nvk_fm_listed(&m, 0xb1, 0xb2));
    CHECK("① 名单条数", 1, m.f.nlist);
    CHECK("① 记入名单的红行（记入 + 生效）", 2, g_red);
    CHECK("① 记入名单行带当时注记", 1, strstr(g_lines[0], "记入名单") && strstr(g_lines[0], "pipe st prim=4") ? 1 : 0);
    CHECK("① A 的 vs 取回（首次）", 1, nvk_fm_cap_take(&m, 0xa1));
    CHECK("① A 的 vs 取回（第二次不取）", 0, nvk_fm_cap_take(&m, 0xa1));
    CHECK("① A 的 fs 取回（首次）", 1, nvk_fm_cap_take(&m, 0xa2));
    CHECK("① 别的键不取", 0, nvk_fm_cap_take(&m, 0xb1));
    reopen(&m, &DRV1);   // 再下一局：名单还在、取过的不再取
    CHECK("① 再下一局 A 仍在名单", 0, nvk_fm_listed(&m, 0xa1, 0xa2));
    CHECK("① 再下一局 A 的 fs 已取过不再取", 0, nvk_fm_cap_take(&m, 0xa2));
    // ② 负对照：换驱动
    reopen(&m, &DRV2);
    CHECK("② 换驱动后 A 不在名单", -1, nvk_fm_listed(&m, 0xa1, 0xa2));
    CHECK("② 换驱动后名单条数", 0, m.f.nlist);
    // ③ 被杀 / 正常退出时标记残留
    fresh_dir("kill");
    CHECK("③ 被杀那局退出码", 0, run_session(&DRV1, 'k', 0xa1, 0xa2, 0, 0));
    reopen(&m, &DRV1);
    CHECK("③ 标记残留但没原生崩溃：A 不在名单", -1, nvk_fm_listed(&m, 0xa1, 0xa2));
    CHECK("③ 名单条数", 0, m.f.nlist);
    CHECK("③ 不记名单行（非红）", 1, g_nlines == 1 && strstr(g_lines[0], "不记名单") && !g_red ? 1 : 0);
    // ④ 恢复后建完、再被杀
    fresh_dir("recover");
    CHECK("④ 那局退出码", 0, run_session(&DRV1, 'r', 0xa1, 0xa2, 0xc1, 0xc2));
    reopen(&m, &DRV1);
    CHECK("④ 恢复过的 A 不在名单", -1, nvk_fm_listed(&m, 0xa1, 0xa2));
    CHECK("④ 被杀时在建的 C 不在名单", -1, nvk_fm_listed(&m, 0xc1, 0xc2));
    // ⑤ 上限
    fresh_dir("cap");
    for (unsigned i = 0; i <= NVK_FM_LIST; ++i) {
        if (run_session(&DRV1, 'c', 0x100 + i, 0x200 + i, 0, 0) != 9) { fprintf(stderr, "⑤ 第 %u 局没崩\n", i); g_fail = 1; }
        reopen(&m, &DRV1);   // 每局之后的那一局打开时记名单
    }
    CHECK("⑤ 名单条数封顶", NVK_FM_LIST, m.f.nlist);
    CHECK("⑤ 最早的被挤掉", -1, nvk_fm_listed(&m, 0x100, 0x200));
    CHECK("⑤ 第二早的还在", 0, nvk_fm_listed(&m, 0x101, 0x201));
    CHECK("⑤ 最新的在", NVK_FM_LIST - 1, nvk_fm_listed(&m, 0x100 + NVK_FM_LIST, 0x200 + NVK_FM_LIST));
    // ⑥ 两条线程
    fresh_dir("two");
    CHECK("⑥ 那局退出码", 9, run_two_threads());
    reopen(&m, &DRV1);
    CHECK("⑥ 崩的线程乙在建的 E 在名单", 0, nvk_fm_listed(&m, 0xe1, 0xe2));
    CHECK("⑥ 线程甲在建的 D 不在名单", -1, nvk_fm_listed(&m, 0xd1, 0xd2));
    // ⑦ SPIR-V 分行
    {
        static unsigned char spv[2500];
        for (unsigned i = 0; i < sizeof spv; ++i) spv[i] = (unsigned char)(i * 7 + 3);
        g_nlines = 0;
        nvk_fm_spv_dump(cap_log, "vs", 0x96bf2d9fb90d3ac7ull, spv, sizeof spv);
        CHECK("⑦ 行数（2500 字节 / 每行 1024）", 3, g_nlines);
        static unsigned char back[4096];
        size_t nb = 0;
        int tag_ok = 1;
        for (int r = 0; r < g_nlines; ++r) {
            char want[96]; snprintf(want, sizeof want, "fatal spv vs=96bf2d9fb90d3ac7 bytes=2500 %d/3 ", r + 1);
            if (strncmp(g_lines[r], want, strlen(want))) tag_ok = 0;
            const char *h = g_lines[r] + strlen(want);
            int grp = 0;
            for (; *h; ++h) {
                if (*h == ' ') { if (grp != 32) tag_ok = 0; grp = 0; continue; }
                unsigned v; sscanf(h, "%2x", &v); back[nb++] = (unsigned char)v; ++h; grp += 2;
            }
        }
        CHECK("⑦ 行头（标签 / 键 / 总字节 / 行号）与 16 字节一组", 1, tag_ok);
        CHECK("⑦ 拼回字节数", (long long)sizeof spv, (long long)nb);
        CHECK("⑦ 拼回逐字节相等", 0, memcmp(back, spv, sizeof spv) ? 1 : 0);
    }
    if (g_fail) { fprintf(stderr, "nvn_vk_fatal_mark_test：有红\n"); return 1; }
    printf("nvn_vk_fatal_mark_test：全绿\n");
    return 0;
}
