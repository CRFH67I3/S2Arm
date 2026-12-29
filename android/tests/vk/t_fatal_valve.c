// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 驱动建管线必崩的安全阀，整条后端链路（Mesa lavapipe + VVL）。每局一个进程，同一个缓存目录：
//   第 1 局（子进程）：诊断注入 nvk_fatal_inject=1 → 第一次预热建管线（程序对 A = vs + 绿片元）在驱动调用前读空指针；
//     本夹具的 SIGSEGV 处理照运行时致命处理那样调 s2a_vk_fatal_mark()，再 _exit(9)。
//   第 2 局（父进程，注入开关仍开着）：
//     ① 起局记名单：红行「记入名单」带 A 的两把键和当时注记（pipe vs=… fs=…）
//     ② A 的两把键装载时取回：宿主日志出现「fatal spv vs=<A 的 vs 键>」「fatal spv fs=<A 的 fs 键>」，首行四个字节是 SPIR-V 魔数；
//        B 的片元键不取
//     ③ 预热建 A → 不建（UNSUPPORTED），「预热跳过名单里的」恰好一行；名单不空 → 不再注入（本局不崩）
//     ④ 预热建 B（vs + 蓝片元）→ 照建
//     ⑤ 绘制路径建 A → 照建，「绘制路径整管线建名单里的 … 建成」恰好一行
// 期望值全由本文件定的程序键与开关推出。
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
#include <pthread.h>

#include "nvn_backend.h"
#include "vk_die.h"
#include "nvn_plat.h"
#include "vk_device.h"

void s2a_vk_fatal_mark(void);
void nvn_gpu_pipe_warm_scope(int on);

#define REQUIRE(cond) do { if (!(cond)) { fprintf(stderr, "【红】%s:%d REQUIRE(%s)\n", __FILE__, __LINE__, #cond); s2a_vk_die(1); } } while (0)
#define GPU(call) do { nvn_gpu_rc r_ = (call); if (!nvn_gpu_ok(r_)) { fprintf(stderr, "【红】%s:%d %s → %d %s\n", __FILE__, __LINE__, #call, r_.code, err.why); s2a_vk_die(1); } } while (0)

static int g_inject = 1;
int nvn_plat_flag(const char *name, int dflt) {
    if (!name) return dflt;
    if (!strcmp(name, "nvk_fatal_inject")) return g_inject;
    if (!strcmp(name, "nvk_pipe_gpl")) return 0;   // 走整管线（崩溃机 GPL 关着）
    return dflt;
}
static pthread_mutex_t g_log_mu = PTHREAD_MUTEX_INITIALIZER;
static char *g_log; static size_t g_log_n, g_log_cap;
void nvn_plat_log(int level, const char *cls, const char *text) {
    (void)cls;
    pthread_mutex_lock(&g_log_mu);
    size_t need = strlen(text) + 16;
    if (g_log_n + need >= g_log_cap) { g_log_cap = (g_log_cap + need) * 2; g_log = realloc(g_log, g_log_cap); }
    g_log_n += (size_t)snprintf(g_log + g_log_n, g_log_cap - g_log_n, "%s%s\n", level == NVN_PLAT_LOG_RED ? "【红】" : "", text);
    pthread_mutex_unlock(&g_log_mu);
}
static unsigned count_lines(const char *needle) {
    unsigned n = 0;
    for (const char *p = g_log; p && (p = strstr(p, needle)); ++p) ++n;
    return n;
}

static int load_spv(const char *path, void **buf, size_t *len) {
    FILE *f = fopen(path, "rb");
    if (!f) return 0;
    fseek(f, 0, SEEK_END); long n = ftell(f); fseek(f, 0, SEEK_SET);
    *buf = malloc((size_t)n); *len = (size_t)n;
    int ok = fread(*buf, 1, (size_t)n, f) == (size_t)n;
    fclose(f);
    return ok;
}
static nvn_gpu_pipe_desc make_desc(nvn_gpu_shader vs, nvn_gpu_shader fs) {
    nvn_gpu_pipe_desc d = {0};
    d.st[NVN_GPU_SH_VS].sh = vs;
    d.st[NVN_GPU_SH_FS].sh = fs;
    d.prim = NVN_DRAW_PRIMITIVE_TRIANGLES;
    d.cfmt[0] = NVN_FORMAT_RGBA8;
    d.samples = 1;
    d.origin_ll = 1;
    d.poly.mode = NVN_POLYGON_MODE_FILL;
    d.color.logic_op = 3;
    d.chmask.mask = 0xF;
    return d;
}

static const uint8_t K_VS[8] = {0x96, 0xbf, 0x2d, 0x9f, 0xb9, 0x0d, 0x3a, 0xc7};
static const uint8_t K_FA[8] = {0x1c, 0x4e, 0x4a, 0xf3, 0xd0, 0x2f, 0x8a, 0x24};
static const uint8_t K_FB[8] = {0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0xcc};
static void *vspv, *fapv, *fbpv;
static size_t vlen, falen, fblen;
static struct s2a_vk_device g_dev;
static nvn_gpu_shader g_vs, g_fa, g_fb;

static void session_open(const char *cdir) {
    char why[256] = "";
    REQUIRE(s2a_vk_device_create(&g_dev, why, sizeof why) == 0);
    nvn_gpu_open_desc od = {0};
    od.host_device = &g_dev;
    od.cache_dir = cdir;
    nvn_gpu_err err = {0};
    GPU(nvn_gpu_open(&od, &err));
    static const nvn_gpu_layout empty = {0};
    nvn_gpu_shader_src v = {.stage = NVN_GPU_SH_VS, .kind = NVN_GPU_BLOB_SPIRV, .blob = vspv, .bytes = vlen, .entry = "main", .layout = &empty};
    nvn_gpu_shader_src a = {.stage = NVN_GPU_SH_FS, .kind = NVN_GPU_BLOB_SPIRV, .blob = fapv, .bytes = falen, .entry = "main", .layout = &empty};
    nvn_gpu_shader_src b = {.stage = NVN_GPU_SH_FS, .kind = NVN_GPU_BLOB_SPIRV, .blob = fbpv, .bytes = fblen, .entry = "main", .layout = &empty};
    memcpy(v.key, K_VS, 8); memcpy(a.key, K_FA, 8); memcpy(b.key, K_FB, 8);
    GPU(nvn_gpu_shader_load(&v, &g_vs, &err));
    GPU(nvn_gpu_shader_load(&a, &g_fa, &err));
    GPU(nvn_gpu_shader_load(&b, &g_fb, &err));
}
static void on_segv(int sig) { (void)sig; s2a_vk_fatal_mark(); _exit(9); }

int main(int argc, char **argv) {
    if (argc != 3) { fprintf(stderr, "usage: %s <shader_dir> <cache_dir>\n", argv[0]); return 2; }
    char p[600];
    snprintf(p, sizeof p, "%s/tri3.vert.spv", argv[1]); REQUIRE(load_spv(p, &vspv, &vlen));
    snprintf(p, sizeof p, "%s/solid_green.frag.spv", argv[1]); REQUIRE(load_spv(p, &fapv, &falen));
    snprintf(p, sizeof p, "%s/solid_blue.frag.spv", argv[1]); REQUIRE(load_spv(p, &fbpv, &fblen));
    // ---- 第 1 局：子进程，预热建 A 时注入崩溃 ----
    pid_t pid = fork();
    if (pid == 0) {
        signal(SIGSEGV, on_segv);
        session_open(argv[2]);
        nvn_gpu_pipe_desc d = make_desc(g_vs, g_fa);
        nvn_gpu_pipe pipe = NULL; nvn_gpu_err err = {0};
        nvn_gpu_pipe_warm_scope(1);
        (void)nvn_gpu_pipe_get(&d, NVN_GPU_PIPE_SYNC, &pipe, &err);
        fprintf(stderr, "【红】第 1 局没崩：注入没生效\n");
        _exit(3);
    }
    int st = 0;
    waitpid(pid, &st, 0);
    printf("fatal-valve 第 1 局退出码 期望 9 读到 %d\n", WIFEXITED(st) ? WEXITSTATUS(st) : -1);
    REQUIRE(WIFEXITED(st) && WEXITSTATUS(st) == 9);

    // ---- 第 2 局 ----
    session_open(argv[2]);
    nvn_gpu_err err = {0};
    char want[256];
    snprintf(want, sizeof want, "记入名单（驱动");
    unsigned rec = count_lines(want);
    const int rec_note = strstr(g_log, "pipe vs=96bf2d9fb90d3ac7 fs=1c4e4af3d02f8a24") != NULL;
    printf("fatal-valve ① 记入名单 期望 1 读到 %u；带当时注记 期望 1 读到 %d\n", rec, rec_note);
    REQUIRE(rec == 1 && rec_note);
    const char *vrow = strstr(g_log, "fatal spv vs=96bf2d9fb90d3ac7 bytes=");
    const char *frow = strstr(g_log, "fatal spv fs=1c4e4af3d02f8a24 bytes=");
    const unsigned fb_rows = count_lines("fatal spv fs=5566778899aabbcc");
    int magic_ok = 0;
    if (vrow) { const char *h = strstr(vrow, " 1/"); if (h) { h = strchr(h + 1, ' '); magic_ok = h && !strncmp(h + 1, "03022307", 8); } }
    printf("fatal-valve ② vs 取回 期望 1 读到 %d；fs 取回 期望 1 读到 %d；SPIR-V 魔数 期望 1 读到 %d；B 片元取回行 期望 0 读到 %u\n",
           vrow != NULL, frow != NULL, magic_ok, fb_rows);
    REQUIRE(vrow && frow && magic_ok && fb_rows == 0);

    nvn_gpu_pipe pa = NULL, pb = NULL, pd = NULL;
    nvn_gpu_pipe_desc da = make_desc(g_vs, g_fa), db = make_desc(g_vs, g_fb);
    nvn_gpu_pipe_warm_scope(1);
    const nvn_gpu_rc ra = nvn_gpu_pipe_get(&da, NVN_GPU_PIPE_SYNC, &pa, &err);
    const unsigned skip = count_lines("预热跳过名单里的 vs=96bf2d9fb90d3ac7 fs=1c4e4af3d02f8a24");
    printf("fatal-valve ③ 预热建 A 期望 UNSUPPORTED(%d) 读到 %d；跳过行 期望 1 读到 %u\n", NVN_GPU_E_UNSUPPORTED, ra.code, skip);
    REQUIRE(ra.code == NVN_GPU_E_UNSUPPORTED && !pa && skip == 1);
    const nvn_gpu_rc rb = nvn_gpu_pipe_get(&db, NVN_GPU_PIPE_SYNC, &pb, &err);
    printf("fatal-valve ④ 预热建 B 期望 0 读到 %d\n", rb.code);
    REQUIRE(nvn_gpu_ok(rb) && pb);
    nvn_gpu_pipe_warm_scope(0);
    const nvn_gpu_rc rd = nvn_gpu_pipe_get(&da, NVN_GPU_PIPE_SYNC, &pd, &err);
    const unsigned built = count_lines("绘制路径整管线建名单里的 vs=96bf2d9fb90d3ac7 fs=1c4e4af3d02f8a24：建成");
    printf("fatal-valve ⑤ 绘制路径建 A 期望 0 读到 %d；建成行 期望 1 读到 %u\n", rd.code, built);
    REQUIRE(nvn_gpu_ok(rd) && pd && built == 1);
    GPU(nvn_gpu_close(S2A_TEST_FENCE_NS, &err));
    s2a_vk_device_destroy(&g_dev, 1);
    printf("fatal-valve 全绿\n");
    fflush(NULL);
    return 0;
}
