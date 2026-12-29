// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 建管线注记进日志（backend_vulkan.c pipe_fatal_note 与图形管线建失败那一支）：真实驱动（lavapipe）上建三条状态不同的图形管线。
//   ① 调试开关 nvk_pipe_note_log=1：建管线成功也打「建管线注记：pipe vs=… fs=… plc=… fb=… st prim=… ms=… c=0:…b… lo=… z=… va=… sp=… ld=… rd=…」一行，
//      字段与致命行 doing= 那段同格式（nvn_vk_pipe_note.h），槽 0 开了混合要带 b<因子>.<因子>.<方程>/…；vs= / fs= 各 16 位十六进制键。
//   ② 负对照 nvk_pipe_note_log=0：建成功不打这一行。
//   ③ 开关关、驱动建管线返回错误（vkCreateGraphicsPipelines 包装成 VK_ERROR_OUT_OF_DEVICE_MEMORY）：打一行 RED 级
//      「【红】建图形管线失败（… VK_ERROR_OUT_OF_DEVICE_MEMORY -2）：pipe vs=…」，字段与 ① 相同；nvn_gpu_pipe_get 返回失败。
//   期望值不跑被测实现就能写：字段名来自 nvn_vk_pipe_note.h 的格式说明，混合因子 / 方程取本测试自己填的值。
#include "nvn_backend.h"
#include "nvn_plat.h"
#include "nvn_plat_vk.h"
#include "vk_die.h"
#include "vk_device.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static nvn_gpu_err err;
static int note_mode, fail_mode;
static unsigned failures;
#define REQUIRE(x) do { if (!(x)) { fprintf(stderr, "fixture failed line %d: %s rc=%d why=%s\n", __LINE__, #x, err.rc.code, err.why); exit(2); } } while (0)
#define GPU(x) REQUIRE(nvn_gpu_ok(x))
#define EXPECT(cond, ...) do { if (!(cond)) { failures++; printf("  EXPECT 失败 line %d: ", __LINE__); printf(__VA_ARGS__); printf("\n"); } } while (0)

const char *const *nvn_plat_vk_instance_exts(uint32_t *n) { *n = 0; return NULL; }
VkResult nvn_plat_vk_surface_create(VkInstance i, void *w, VkSurfaceKHR *s) { (void)i; (void)w; *s = VK_NULL_HANDLE; return VK_ERROR_EXTENSION_NOT_PRESENT; }
int nvn_plat_window_size(void *w, uint32_t *x, uint32_t *y) { (void)w; (void)x; (void)y; return 0; }
void nvn_plat_safepoint(void) {}
int nvn_plat_flag(const char *n, int d) {
    if (!strcmp(n, "nvk_dq")) return 0;
    if (!strcmp(n, "nvk_pipe_note_log")) return note_mode;
    return d;
}
// 日志：只收 "pipe" 类别里本测试要找的两种行（建管线注记 / 建图形管线失败），记原文与级别
static char got_note[1024], got_fail[1024];
static int got_fail_level = -1;
static unsigned n_note, n_fail;
void nvn_plat_log(int l, const char *c, const char *s) {
    fprintf(stderr, "[%s] %s\n", c ? c : "", s ? s : "");
    if (!c || strcmp(c, "pipe") || !s) return;
    if (!strncmp(s, "建管线注记：", strlen("建管线注记："))) { n_note++; snprintf(got_note, sizeof got_note, "%s", s); }
    if (strstr(s, "建图形管线失败")) { n_fail++; got_fail_level = l; snprintf(got_fail, sizeof got_fail, "%s", s); }
}

// 驱动建图形管线：fail_mode 时不调真驱动、直接返回错误（两级回放关；入口查找也换成包装，后端两种取法都过这里）
extern __typeof__(vkCreateGraphicsPipelines) __real_vkCreateGraphicsPipelines;
VKAPI_ATTR VkResult VKAPI_CALL __wrap_vkCreateGraphicsPipelines(VkDevice d, VkPipelineCache pc, uint32_t n, const VkGraphicsPipelineCreateInfo *ci,
                                                                const VkAllocationCallbacks *a, VkPipeline *out) {
    if (fail_mode) { for (uint32_t i = 0; i < n; i++) out[i] = VK_NULL_HANDLE; return VK_ERROR_OUT_OF_DEVICE_MEMORY; }
    return __real_vkCreateGraphicsPipelines(d, pc, n, ci, a, out);
}
extern __typeof__(vkGetDeviceProcAddr) __real_vkGetDeviceProcAddr;
VKAPI_ATTR PFN_vkVoidFunction VKAPI_CALL __wrap_vkGetDeviceProcAddr(VkDevice d, const char *name) {
    PFN_vkVoidFunction real = __real_vkGetDeviceProcAddr(d, name);
    if (real && name && !strcmp(name, "vkCreateGraphicsPipelines")) return (PFN_vkVoidFunction)__wrap_vkCreateGraphicsPipelines;
    return real;
}

static nvn_gpu_shader shader(const char *dir, const char *name, nvn_gpu_stage stage) {
    char path[1024]; REQUIRE(snprintf(path, sizeof path, "%s/%s.spv", dir, name) < (int)sizeof path);
    FILE *f = fopen(path, "rb"); REQUIRE(f); REQUIRE(!fseek(f, 0, SEEK_END)); long n = ftell(f); REQUIRE(n > 0); rewind(f);
    void *data = malloc((size_t)n); REQUIRE(data); REQUIRE(fread(data, 1, (size_t)n, f) == (size_t)n); fclose(f);
    nvn_gpu_shader_src s = {0}; s.stage = stage; s.kind = NVN_GPU_BLOB_SPIRV; s.entry = "main"; s.blob = data; s.bytes = (size_t)n;
    nvn_gpu_shader h = NULL; GPU(nvn_gpu_shader_load(&s, &h, &err)); free(data); return h;
}

// 一行注记里该有的字段（nvn_vk_pipe_note.h 的格式 + pipe_fatal_note 的键前缀）；blend = 槽 0 开混合时的 b 段原文
static void check_fields(const char *what, const char *line, const char *blend) {
    static const char *const keys[] = {"pipe vs=", " fs=", " plc=", " fb=", " st prim=4", " ms=1", " c=0:", " lo=", " z=", " va=", " sp=", " ld=", " rd="};
    for (unsigned i = 0; i < sizeof keys / sizeof keys[0]; i++) EXPECT(strstr(line, keys[i]), "%s：缺字段「%s」：%s", what, keys[i], line);
    const char *vs = strstr(line, "vs="), *fs = strstr(line, " fs=");
    EXPECT(vs && fs && fs - (vs + 3) == 16, "%s：vs= 键不是 16 位十六进制：%s", what, line);
    if (blend) EXPECT(strstr(line, blend), "%s：槽 0 开了混合，缺「%s」：%s", what, blend, line);
}

int main(int argc, char **argv) {
    REQUIRE(argc == 2);
    struct s2a_vk_device dev; char why[256];
    if (s2a_vk_device_create(&dev, why, sizeof why)) { fprintf(stderr, "%s\n", why); return 2; }
    nvn_gpu_open_desc od = {0}; od.host_device = &dev; od.app_label = "pipe-note-log"; GPU(nvn_gpu_open(&od, &err));
    nvn_gpu_shader vs = shader(argv[1], "cold_guard.vert", NVN_GPU_SH_VS), fs = shader(argv[1], "tri_solid.frag", NVN_GPU_SH_FS);
    nvn_gpu_pipe_desc pd = {0}; pd.poly.mode = NVN_POLYGON_MODE_FILL; pd.prim = 4; pd.samples = 1; pd.chmask.mask = 15;
    pd.st[NVN_GPU_SH_VS].sh = vs; pd.st[NVN_GPU_SH_FS].sh = fs; pd.cfmt[0] = NVN_FORMAT_RGBA8;
    pd.color.logic_op = 3;
    pd.color.blend_en = 1;   // 槽 0 开混合：因子 / 方程取 NVN 的枚举值，注记里按十六进制原样写
    pd.blend[0].src_rgb = NVN_BLEND_FUNC_SRC_ALPHA; pd.blend[0].dst_rgb = NVN_BLEND_FUNC_ONE_MINUS_SRC_ALPHA; pd.blend[0].eq_rgb = NVN_BLEND_EQUATION_ADD;
    pd.blend[0].src_a = NVN_BLEND_FUNC_ONE; pd.blend[0].dst_a = NVN_BLEND_FUNC_ZERO; pd.blend[0].eq_a = NVN_BLEND_EQUATION_ADD;
    char blend[64];
    snprintf(blend, sizeof blend, "0:%xb%x.%x.%x/%x.%x.%x", (unsigned)NVN_FORMAT_RGBA8, (unsigned)NVN_BLEND_FUNC_SRC_ALPHA, (unsigned)NVN_BLEND_FUNC_ONE_MINUS_SRC_ALPHA,
             (unsigned)NVN_BLEND_EQUATION_ADD, (unsigned)NVN_BLEND_FUNC_ONE, (unsigned)NVN_BLEND_FUNC_ZERO, (unsigned)NVN_BLEND_EQUATION_ADD);

    // ① 开关开、建成功 → 一行注记，字段齐全
    note_mode = 1; fail_mode = 0; n_note = n_fail = 0;
    nvn_gpu_pipe p1 = NULL; GPU(nvn_gpu_pipe_get(&pd, NVN_GPU_PIPE_SYNC, &p1, &err));
    printf("pipe-note-log case=on notes=%u fails=%u\n", n_note, n_fail);
    EXPECT(n_note >= 1, "开关开：建管线成功没打「建管线注记」");
    EXPECT(n_fail == 0, "开关开、建成功：不该有「建图形管线失败」，有 %u 行", n_fail);
    if (n_note) check_fields("开关开", got_note + strlen("建管线注记："), blend);

    // ② 负对照：开关关、建成功（换写掩码，不撞缓存；逻辑操作留 COPY，否则混合被规范化清掉）→ 不打注记
    note_mode = 0; n_note = n_fail = 0; pd.chmask.mask = 7;
    nvn_gpu_pipe p2 = NULL; GPU(nvn_gpu_pipe_get(&pd, NVN_GPU_PIPE_SYNC, &p2, &err));
    printf("pipe-note-log case=off notes=%u fails=%u\n", n_note, n_fail);
    EXPECT(n_note == 0, "负对照（开关关）：建成功也打了 %u 行「建管线注记」", n_note);

    // ③ 开关关、驱动返回错误 → RED 一行，字段与 ① 同
    fail_mode = 1; n_note = n_fail = 0; pd.chmask.mask = 3;
    nvn_gpu_pipe p3 = NULL; const nvn_gpu_rc r = nvn_gpu_pipe_get(&pd, NVN_GPU_PIPE_SYNC, &p3, &err);
    fail_mode = 0;
    printf("pipe-note-log case=fail ok=%d notes=%u fails=%u level=%d\n", nvn_gpu_ok(r), n_note, n_fail, got_fail_level);
    EXPECT(!nvn_gpu_ok(r), "驱动返回错误：nvn_gpu_pipe_get 却报成功");
    EXPECT(n_fail >= 1, "驱动返回错误：没打「建图形管线失败」");
    EXPECT(got_fail_level == NVN_PLAT_LOG_RED, "建图形管线失败那行级别 %d，期望 RED（%d）", got_fail_level, NVN_PLAT_LOG_RED);
    if (n_fail) {
        EXPECT(strstr(got_fail, "VK_ERROR_OUT_OF_DEVICE_MEMORY"), "失败行没写驱动返回值：%s", got_fail);
        const char *body = strstr(got_fail, "：pipe vs=");
        EXPECT(body, "失败行没带注记原文（「：pipe vs=…」）：%s", got_fail);
        if (body) check_fields("建失败", body + strlen("："), blend);
    }

    nvn_gpu_shader_release(vs); nvn_gpu_shader_release(fs);
    GPU(nvn_gpu_close(S2A_TEST_FENCE_NS, &err));
    REQUIRE(!s2a_vk_device_destroy(&dev, 1));
    printf("pipe-note-log failures=%u\n", failures);
    return failures != 0;
}
