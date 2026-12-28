// 颜色目标超像素存储上限时拆成两遍（nvn_mtl.m px_split，D-R6AZ 第二步 12-28）：apple6 及更老（不支持 Apple7 族，一律走 Metal 3 后端）
//   一组颜色目标每像素片上存储超过 64 字节时 Metal 直接中止进程。拆法：这一遍的颜色目标分两组，各挂一遍，同一串绘制原序画两遍。
// 本单测在本机强制「受限档」（g_px_store_fam_test = 0）逼出拆遍，按 Metal 3 / Metal 4 两个子进程各跑一次：
//   两遍：遍 1 清屏（6 个颜色目标各一种颜色、深度 1.0）+ 近层；遍 2（深度载入）远层带 discard + 前层带混合 / 部分写掩码 / 裁剪。
//   期望值全按 NVN 语义手算（下面 want()），不跑被测实现：
//   - 近层（z = 0.2，左半列 0..7）写 (20+i, 101, 8x, 255)
//   - 远层（z = 0.8，满屏，discard x % 4 == 0）：左半被深度挡住；右半 x % 4 != 0 的写 (40+i, 102, 8x, 255)，其余保留清屏色
//     → 遍 2 的深度是载入的；拆开后第二组目标那一遍若没拿到遍 1 末的深度，左半会被远层盖掉
//   - 前层（z = 0.1，满屏，裁剪到内存第 0、1 行）：槽 4、5 加法混合 ONE + ONE；槽 3 只写 R；其余写 (1+i, 3, 0, 0)
//   - 深度（新建的 DEPTH32F，遍 1 显式清 1.0）：前层行 0.1、左半 0.2、右半 x % 4 != 0 为 0.8、其余 1.0；拆开（受限档）与不拆（不受限档）逐字节相同
//     → 遍 2 若把这张新贴图当「首次挂上」再清成 0（rp_begin_ex_ ds_fresh 先判后建贴图），LESS 全不过、颜色与深度都错
// 「每个渲染编码器挂了几个颜色目标」由本单测自己量：在命令缓冲的类上换掉 renderCommandEncoderWithDescriptor:，数描述符里的颜色附件，
//   不读被测实现的计数。判据：
//   ① 受限档 + Metal 3（apple6 真走的路）：每个编码器 ≤ 4 个颜色目标（6 × 16 字节 = 96 > 64，4 × 16 = 64 不超），6 个目标逐 texel 全对
//   受限档只跑 Metal 3：apple6 及更老的 GPU 不在 Metal 4 族，nvn_be_pick 一律给 Metal 3，拆遍只做在 Metal 3 路径上
//   ② 不受限档（Apple7 族，本机生产路径）：照旧一遍挂 6 个，像素同样全对（负对照：不该拆的不拆）
#include "nvn_mtl_view.h"   // nvn_mtl.m 的声明视图（tools/nvn_mtl_view.py）：nvn_mtl.m 编一次、各单测共用，链 $(NVN_MTL_VIEW_LIB)
#include "../gfx/nvn/nvn_protos.h"
#include <objc/runtime.h>
#include <sys/wait.h>

extern void *h_nvnBootstrapLoader(const char *name);

static NVNdevice device;
static NVNqueue queue;
static NVNmemoryPool pool;
static NVNcommandBuffer commands;
static uint8_t *storage;
static unsigned checks, failures;

enum { POOL_SIZE = 16 << 20, CMD_SIZE = 1 << 20, CMD_OFF = 0, READBACK_OFF = 2 << 20, TEX_OFF = 4 << 20, W = 16, H = 4, NT = 6 };

#define REQUIRE(c) do { if (!(c)) { fprintf(stderr, "FAIL setup %s:%d: %s\n", __FILE__, __LINE__, #c); exit(1); } } while (0)
#define VERIFY(c, ...) do { checks++; int ok_ = !!(c); if (!ok_) failures++; \
    printf("%s ", ok_ ? "PASS" : "FAIL"); printf(__VA_ARGS__); putchar('\n'); fflush(stdout); } while (0)

static void *load(const char *name) { void *e = h_nvnBootstrapLoader(name); REQUIRE(e != NULL); return e; }
#define API(name) ((NVNT_##name)load(#name))

static NSString *const kShaderSrc = @"#include <metal_stdlib>\n"
"using namespace metal;\n"
"struct VOut { float4 pos [[position]]; float4 v [[user(locn0)]]; };\n"
"vertex VOut vs_left(uint i [[vertex_id]]) {\n"
"  float2 q[6] = {float2(-1,-1), float2(0,-1), float2(-1,1), float2(0,-1), float2(0,1), float2(-1,1)};\n"
"  VOut o; o.pos = float4(q[i], 0.2, 1); o.v = float4(1, 0, 0, 0); return o;\n"
"}\n"
"vertex VOut vs_far(uint i [[vertex_id]]) {\n"
"  float2 q[3] = {float2(-1,-1), float2(3,-1), float2(-1,3)};\n"
"  VOut o; o.pos = float4(q[i], 0.8, 1); o.v = float4(2, 0, 0, 0); return o;\n"
"}\n"
"vertex VOut vs_front(uint i [[vertex_id]]) {\n"
"  float2 q[3] = {float2(-1,-1), float2(3,-1), float2(-1,3)};\n"
"  VOut o; o.pos = float4(q[i], 0.1, 1); o.v = float4(3, 0, 0, 0); return o;\n"
"}\n"
"struct F6 { float4 c0 [[color(0)]]; float4 c1 [[color(1)]]; float4 c2 [[color(2)]]; float4 c3 [[color(3)]]; float4 c4 [[color(4)]]; float4 c5 [[color(5)]]; };\n"
"static float4 val(uint tag, uint i, uint x) {\n"
"  if (tag == 1u) return float4(float(20u + i), 101.0, float(8u * x), 255.0) / 255.0;\n"
"  if (tag == 2u) return float4(float(40u + i), 102.0, float(8u * x), 255.0) / 255.0;\n"
"  return float4(float(1u + i), 3.0, 0.0, 0.0) / 255.0;\n"
"}\n"
"static F6 all6(VOut in) { uint t = uint(in.v.x + 0.5), x = uint(in.pos.x); F6 o;\n"
"  o.c0 = val(t, 0u, x); o.c1 = val(t, 1u, x); o.c2 = val(t, 2u, x); o.c3 = val(t, 3u, x); o.c4 = val(t, 4u, x); o.c5 = val(t, 5u, x); return o; }\n"
"fragment F6 fs6(VOut in [[stage_in]]) { return all6(in); }\n"
"fragment F6 fs6d(VOut in [[stage_in]]) { if ((uint(in.pos.x) & 3u) == 0u) discard_fragment(); return all6(in); }\n";

static NvShader *make_shader(id<MTLLibrary> lib, NSString *name, int stage, const char *key, int discards) {
    NvShader *s = [NvShader new]; s->stage = stage; s->fn = [lib newFunctionWithName:name]; REQUIRE(s->fn != nil);
    strlcpy(s->key, key, sizeof s->key);
    s->rf.pos_attr = -1;
    char err[256] = "";
    if (stage == 0) {
        s->rf.has_user = 1; s->rf.user_out = 1u;
        REQUIRE(!nvn_refl_from_json(@{ @"route": @"B", @"bindings": @[], @"user_out": @[@0] }, &s->rf, err, sizeof err));
    } else {
        s->rf.has_user = 2; s->rf.user_in = 1u;
        s->rf.color_known = 1; s->rf.color_mask = (1u << NT) - 1; s->rf.may_discard = (uint8_t)discards;
    }
    return s;
}

static NVNprogram *make_program(NvShader *vs, NvShader *fs) {
    static NVNprogram programs[8]; static unsigned count; REQUIRE(count < 8);
    NVNprogram *p = &programs[count++]; REQUIRE(API(nvnProgramInitialize)(p, &device));
    prog_t *guest = (prog_t *)p; guest->serial = nvn_new_serial(); NvProg *native = [NvProg new]; native->gp = guest;
    native->sh[0] = vs; native->sh[1] = fs;
    serial_put(guest->serial, native);
    return p;
}

static size_t g_tex_at = TEX_OFF;
static void make_tex(NVNtexture *t, NVNformat f) {
    NVNtextureBuilder b; API(nvnTextureBuilderSetDefaults)(&b); API(nvnTextureBuilderSetDevice)(&b, &device);
    API(nvnTextureBuilderSetTarget)(&b, NVN_TEXTURE_TARGET_2D); API(nvnTextureBuilderSetSize2D)(&b, W, H);
    API(nvnTextureBuilderSetLevels)(&b, 1); API(nvnTextureBuilderSetFormat)(&b, f);
    API(nvnTextureBuilderSetFlags)(&b, NVN_TEXTURE_FLAGS_COMPRESSIBLE);
    size_t sz = API(nvnTextureBuilderGetStorageSize)(&b);
    REQUIRE(g_tex_at + sz <= POOL_SIZE);
    API(nvnTextureBuilderSetStorage)(&b, &pool, (ptrdiff_t)g_tex_at);
    REQUIRE(API(nvnTextureInitialize)(t, &b));
    g_tex_at += (sz + 65535) & ~(size_t)65535;
}

static void begin_rec(void) { API(nvnCommandBufferAddCommandMemory)(&commands, &pool, CMD_OFF, CMD_SIZE); API(nvnCommandBufferBeginRecording)(&commands); }
static void submit_and_finish(void) {
    NVNcommandHandle h = API(nvnCommandBufferEndRecording)(&commands); REQUIRE(h != 0);
    API(nvnQueueSubmitCommands)(&queue, 1, &h); API(nvnQueueFinish)(&queue);
    REQUIRE(mtl_last_commit_error() == 0);
}

// 每个渲染编码器挂的颜色目标数（本单测自己量）
static int g_enc_n, g_enc_max;
static IMP g_orig_rce;
static id my_rce(id self, SEL sel, id dd) {   // MTLRenderPassDescriptor / MTL4RenderPassDescriptor：只读同名的 colorAttachments
    MTLRenderPassDescriptor *d = dd;
    int n = 0; for (int i = 0; i < 8; i++) if (d.colorAttachments[i].texture) n++;
    g_enc_n++; if (n > g_enc_max) g_enc_max = n;
    return ((id (*)(id, SEL, id))g_orig_rce)(self, sel, dd);
}
static void hook_cb_class(id<MTLCommandQueue> q) {
    if (!q) return;
    Class c = object_getClass([q commandBuffer]); Method m = class_getInstanceMethod(c, @selector(renderCommandEncoderWithDescriptor:));
    REQUIRE(m != NULL);
    IMP prev = method_setImplementation(m, (IMP)my_rce);
    if (prev != (IMP)my_rce) g_orig_rce = prev;
}

// 槽 i、texel (x, y) 的期望字节（手算，见文件头）
static void want(int i, int x, int y, uint8_t o[4]) {
    uint8_t c[4] = {(uint8_t)(10 * i + 5), 0, 0, 255};
    if (x < 8) { c[0] = (uint8_t)(20 + i); c[1] = 101; c[2] = (uint8_t)(8 * x); c[3] = 255; }
    else if (x % 4) { c[0] = (uint8_t)(40 + i); c[1] = 102; c[2] = (uint8_t)(8 * x); c[3] = 255; }
    if (y < 2) {
        const uint8_t s[4] = {(uint8_t)(1 + i), 3, 0, 0};
        if (i >= 4) for (int k = 0; k < 4; k++) { int v = c[k] + s[k]; c[k] = (uint8_t)(v > 255 ? 255 : v); }
        else if (i == 3) c[0] = s[0];
        else memcpy(c, s, 4);
    }
    memcpy(o, c, 4);
}

static int child(int metal3, int limited) {
    alarm(60);
    mtl_init();
    REQUIRE(g_m3 == metal3);
    g_px_store_fam_test = limited ? 0 : 1;
    if (metal3) hook_cb_class(g_q3 ? g_q3 : g_q);
    else if (@available(macOS 26.0, *)) {   // Metal 4：命令缓冲由设备建（MTL4CommandBuffer），渲染编码器同名选择子
        Class c = object_getClass([g_dev newCommandBuffer]); Method m = class_getInstanceMethod(c, @selector(renderCommandEncoderWithDescriptor:));
        REQUIRE(m != NULL); IMP prev = method_setImplementation(m, (IMP)my_rce); if (prev != (IMP)my_rce) g_orig_rce = prev;
    }
    NVNdeviceBuilder db; API(nvnDeviceBuilderSetDefaults)(&db); REQUIRE(API(nvnDeviceInitialize)(&device, &db));
    NVNqueueBuilder qb; API(nvnQueueBuilderSetDefaults)(&qb); API(nvnQueueBuilderSetDevice)(&qb, &device); REQUIRE(API(nvnQueueInitialize)(&queue, &qb));
    REQUIRE(!posix_memalign((void **)&storage, 16384, POOL_SIZE)); memset(storage, 0, POOL_SIZE);
    NVNmemoryPoolBuilder pb; API(nvnMemoryPoolBuilderSetDefaults)(&pb); API(nvnMemoryPoolBuilderSetDevice)(&pb, &device);
    API(nvnMemoryPoolBuilderSetStorage)(&pb, storage, POOL_SIZE);
    API(nvnMemoryPoolBuilderSetFlags)(&pb, NVN_MEMORY_POOL_FLAGS_CPU_UNCACHED | NVN_MEMORY_POOL_FLAGS_GPU_CACHED);
    REQUIRE(API(nvnMemoryPoolInitialize)(&pool, &pb));
    REQUIRE(API(nvnCommandBufferInitialize)(&commands, &device));
    static uint8_t ctrl[16384]; API(nvnCommandBufferAddControlMemory)(&commands, ctrl, sizeof ctrl);
    NVNtexture rt[NT], dt; for (int i = 0; i < NT; i++) make_tex(&rt[i], NVN_FORMAT_RGBA8); make_tex(&dt, NVN_FORMAT_DEPTH32F);
    NSError *err = nil; id<MTLLibrary> lib = [g_dev newLibraryWithSource:kShaderSrc options:nil error:&err];
    if (!lib) fprintf(stderr, "MSL compile error: %s\n", err.localizedDescription.UTF8String);
    REQUIRE(lib != nil);
    NvShader *fs = make_shader(lib, @"fs6", 1, "00000000000000f1", 0), *fsd = make_shader(lib, @"fs6d", 1, "00000000000000f2", 1);
    NVNprogram *p_left = make_program(make_shader(lib, @"vs_left", 0, "00000000000000a1", 0), fs);
    NVNprogram *p_far = make_program(make_shader(lib, @"vs_far", 0, "00000000000000a2", 0), fsd);
    NVNprogram *p_front = make_program(make_shader(lib, @"vs_front", 0, "00000000000000a3", 0), fs);
    const NVNtexture *ts[NT]; for (int i = 0; i < NT; i++) ts[i] = &rt[i];
    NVNpolygonState poly; API(nvnPolygonStateSetDefaults)(&poly);
    NVNdepthStencilState ds; API(nvnDepthStencilStateSetDefaults)(&ds);
    API(nvnDepthStencilStateSetDepthTestEnable)(&ds, 1); API(nvnDepthStencilStateSetDepthWriteEnable)(&ds, 1); API(nvnDepthStencilStateSetDepthFunc)(&ds, NVN_DEPTH_FUNC_LESS);
    NVNmultisampleState ms; API(nvnMultisampleStateSetDefaults)(&ms);
    NVNcolorState cs0; API(nvnColorStateSetDefaults)(&cs0);
    NVNchannelMaskState cm0; API(nvnChannelMaskStateSetDefaults)(&cm0);
    #define STATE() do { API(nvnCommandBufferBindPolygonState)(&commands, &poly); API(nvnCommandBufferBindDepthStencilState)(&commands, &ds); \
        API(nvnCommandBufferBindMultisampleState)(&commands, &ms); API(nvnCommandBufferBindColorState)(&commands, &cs0); API(nvnCommandBufferBindChannelMaskState)(&commands, &cm0); \
        API(nvnCommandBufferSetRenderTargets)(&commands, NT, ts, NULL, &dt, NULL); API(nvnCommandBufferSetViewport)(&commands, 0, 0, W, H); \
        API(nvnCommandBufferSetScissor)(&commands, 0, 0, W, H); } while (0)
    g_enc_n = g_enc_max = 0;
    // 遍 1：清屏 + 近层。深度贴图是新建的、第一次挂上就在这一遍（显式清 1.0）：遍 2 必须载入这一遍末的深度，不能当「新贴图」再清成 0（rp_begin_ex_ ds_fresh）
    begin_rec(); STATE();
    for (int i = 0; i < NT; i++) { const float c[4] = {(10 * i + 5) / 255.0f, 0, 0, 1}; API(nvnCommandBufferClearColor)(&commands, i, c, 15); }
    API(nvnCommandBufferClearDepthStencil)(&commands, 1.0f, 1, 0, 0);
    API(nvnCommandBufferBindProgram)(&commands, p_left, NVN_SHADER_STAGE_VERTEX_BIT | NVN_SHADER_STAGE_FRAGMENT_BIT);
    API(nvnCommandBufferDrawArrays)(&commands, NVN_DRAW_PRIMITIVE_TRIANGLES, 0, 6);
    API(nvnCommandBufferSetRenderTargets)(&commands, 0, NULL, NULL, NULL, NULL);
    submit_and_finish();
    // 遍 2：深度载入；远层（discard）、前层（裁剪到第 0、1 行，槽 4、5 加法混合，槽 3 只写 R）
    begin_rec(); STATE();
    API(nvnCommandBufferBindProgram)(&commands, p_far, NVN_SHADER_STAGE_VERTEX_BIT | NVN_SHADER_STAGE_FRAGMENT_BIT);
    API(nvnCommandBufferDrawArrays)(&commands, NVN_DRAW_PRIMITIVE_TRIANGLES, 0, 3);
    NVNcolorState cs1; API(nvnColorStateSetDefaults)(&cs1); API(nvnColorStateSetBlendEnable)(&cs1, 4, 1); API(nvnColorStateSetBlendEnable)(&cs1, 5, 1);
    API(nvnCommandBufferBindColorState)(&commands, &cs1);
    for (int i = 4; i < 6; i++) {
        NVNblendState bs; API(nvnBlendStateSetDefaults)(&bs); API(nvnBlendStateSetBlendTarget)(&bs, i);
        API(nvnBlendStateSetBlendFunc)(&bs, NVN_BLEND_FUNC_ONE, NVN_BLEND_FUNC_ONE, NVN_BLEND_FUNC_ONE, NVN_BLEND_FUNC_ONE);
        API(nvnBlendStateSetBlendEquation)(&bs, NVN_BLEND_EQUATION_ADD, NVN_BLEND_EQUATION_ADD);
        API(nvnCommandBufferBindBlendState)(&commands, &bs);
    }
    NVNchannelMaskState cm1; API(nvnChannelMaskStateSetDefaults)(&cm1); API(nvnChannelMaskStateSetChannelMask)(&cm1, 3, 1, 0, 0, 0);
    API(nvnCommandBufferBindChannelMaskState)(&commands, &cm1);
    API(nvnCommandBufferSetScissor)(&commands, 0, 0, W, 2);
    API(nvnCommandBufferBindProgram)(&commands, p_front, NVN_SHADER_STAGE_VERTEX_BIT | NVN_SHADER_STAGE_FRAGMENT_BIT);
    API(nvnCommandBufferDrawArrays)(&commands, NVN_DRAW_PRIMITIVE_TRIANGLES, 0, 3);
    API(nvnCommandBufferSetRenderTargets)(&commands, 0, NULL, NULL, NULL, NULL);
    submit_and_finish();
    const int enc_max = g_enc_max, enc_n = g_enc_n;
    // 读回 6 个目标
    begin_rec();
    const NVNbufferAddress rb = API(nvnMemoryPoolGetBufferAddress)(&pool) + READBACK_OFF;
    NVNcopyRegion whole = {0, 0, 0, W, H, 1};
    for (int i = 0; i < NT; i++) API(nvnCommandBufferCopyTextureToBuffer)(&commands, &rt[i], NULL, &whole, rb + (NVNbufferAddress)(i * W * H * 4), 0);
    API(nvnCommandBufferCopyTextureToBuffer)(&commands, &dt, NULL, &whole, rb + (NVNbufferAddress)(NT * W * H * 4), 0);
    submit_and_finish();
    const char *tag = limited ? (metal3 ? "受限档 Metal 3" : "受限档 Metal 4") : (metal3 ? "不受限档 Metal 3" : "不受限档 Metal 4");
    if (limited) VERIFY(enc_max <= 4, "%s：每个渲染编码器最多挂 %d 个颜色目标（应 ≤ 4；共 %d 个编码器）", tag, enc_max, enc_n);
    else VERIFY(enc_max == NT, "%s 负对照：不拆，一遍挂 %d 个颜色目标（读到 %d）", tag, NT, enc_max);
    int bad = 0, shown = 0;
    for (int i = 0; i < NT; i++) for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) {
        const uint8_t *g = storage + READBACK_OFF + (i * W * H + y * W + x) * 4; uint8_t w[4]; want(i, x, y, w);
        if (memcmp(g, w, 4)) { bad++; if (shown++ < 6) printf("  槽 %d (%d,%d) 读到 %u %u %u %u，期望 %u %u %u %u\n", i, x, y, g[0], g[1], g[2], g[3], w[0], w[1], w[2], w[3]); }
    }
    if (bad && getenv("PXS_DUMP")) for (int i = 0; i < NT; i++) for (int y = 0; y < H; y++) { printf("  槽 %d 行 %d：", i, y);
        for (int x = 0; x < W; x++) { const uint8_t *g = storage + READBACK_OFF + (i * W * H + y * W + x) * 4; printf(" %u/%u/%u/%u", g[0], g[1], g[2], g[3]); } putchar('\n'); }
    VERIFY(!bad, "%s：6 个目标 × %d texel 逐字节对（错 %d 个）", tag, W * H, bad);
    // 深度（DEPTH32F，深度写开、LESS）：前层第 0、1 行 0.1；其余左半近层 0.2；右半 x % 4 != 0 远层 0.8；剩下的是遍 1 的清除值 1.0
    const float *dg = (const float *)(const void *)(storage + READBACK_OFF + NT * W * H * 4); int dbad = 0;
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) {
        const float w = y < 2 ? 0.1f : x < 8 ? 0.2f : x % 4 ? 0.8f : 1.0f;
        if (dg[y * W + x] != w) { if (dbad++ < 6) printf("  深度 (%d,%d) 读到 %.9g，期望 %.9g\n", x, y, dg[y * W + x], w); }
    }
    VERIFY(!dbad, "%s：深度 %d texel 逐值对（错 %d 个）", tag, W * H, dbad);
    const char *out = getenv("PXS_DEPTH_OUT");   // 父进程比两档深度字节相同
    if (out) { FILE *f = fopen(out, "wb"); REQUIRE(f && fwrite(dg, 4, W * H, f) == (size_t)(W * H)); fclose(f); }
    return failures != 0;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc == 4 && !strcmp(argv[1], "--child")) return child(atoi(argv[2]), atoi(argv[3]));
        REQUIRE(argc == 1);
        unsigned bad = 0, runs = 0;
        for (int limited = 1; limited >= 0; limited--) for (int metal3 = 1; metal3 >= 0; metal3--) {
            if (limited && !metal3) continue;   // 受限档只在 Metal 3：apple6 及更老不在 Metal 4 族，一律走 Metal 3（nvn_be.h）
            fflush(NULL); pid_t pid = fork(); REQUIRE(pid >= 0);
            if (!pid) {
                if (metal3) setenv("NXGAL_BE", "mtl3", 1); else unsetenv("NXGAL_BE");
                setenv("DM_NVN_ENC_THREAD", "0", 1); setenv("DM_PRESENT_LINK", "0", 1);
                char dp[64]; snprintf(dp, sizeof dp, "/tmp/t_nvn_px_split.%d.%d%d", (int)getppid(), limited, metal3); setenv("PXS_DEPTH_OUT", dp, 1);
                execl(argv[0], argv[0], "--child", metal3 ? "1" : "0", limited ? "1" : "0", (char *)NULL);
                _exit(127);
            }
            int st = 0; pid_t w; do { w = waitpid(pid, &st, 0); } while (w < 0 && errno == EINTR);
            REQUIRE(w == pid);
            int ok = WIFEXITED(st) && WEXITSTATUS(st) == 0; runs++;
            printf("%s 子进程 %s Metal %d（status=%d）\n", ok ? "PASS" : "FAIL", limited ? "受限档" : "不受限档", metal3 ? 3 : 4, st);
            bad += !ok;
        }
        {   // 拆开（受限档 Metal 3）与不拆（不受限档 Metal 3）的深度逐字节相同
            uint8_t a[W * H * 4], b[W * H * 4]; char pa[64], pb2[64];
            snprintf(pa, sizeof pa, "/tmp/t_nvn_px_split.%d.11", (int)getpid()); snprintf(pb2, sizeof pb2, "/tmp/t_nvn_px_split.%d.01", (int)getpid());
            FILE *fa = fopen(pa, "rb"), *fb = fopen(pb2, "rb");
            int same = fa && fb && fread(a, 1, sizeof a, fa) == sizeof a && fread(b, 1, sizeof b, fb) == sizeof b && !memcmp(a, b, sizeof a);
            if (fa) fclose(fa); if (fb) fclose(fb);
            for (int k = 0; k < 2; k++) for (int m3 = 0; m3 < 2; m3++) { char q[64]; snprintf(q, sizeof q, "/tmp/t_nvn_px_split.%d.%d%d", (int)getpid(), k, m3); unlink(q); }
            printf("%s 深度：拆两遍（受限档 Metal 3）与不拆（不受限档 Metal 3）逐字节相同\n", same ? "PASS" : "FAIL"); bad += !same; runs++;
        }
        if (bad) printf("✗ t_nvn_px_split：%u 路里 %u 路不过\n", runs, bad);
        else printf("✓ t_nvn_px_split：受限档 Metal 3 拆两遍每遍 ≤ 4 个颜色目标且 6 目标与深度逐字节对、拆与不拆深度相同，不受限档不拆（%u 项）\n", runs);
        return bad != 0;
    }
}
