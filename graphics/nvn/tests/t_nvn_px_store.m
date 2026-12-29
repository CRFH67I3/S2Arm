// 像素存储上限下的管线预建（nvn_px_split.inc px_pso_a / px_rps / par_render，D-R6AZ 12-28）：apple6 及更老（不支持 Apple7 族、一律 Metal 3）
//   一组颜色目标每像素片上存储超过 64 字节时 Metal 建管线直接中止进程。第一步曾让投机建（预热 / 预建 / 前瞻）跳过这类组合；拆两遍之后改成照常预建，
//   只建前面能挂上的那组（A 组）、其余槽（B 组）的管线后台另建。本单测按约定手写期望（每个目标按最大 16 字节、上限 64 字节、按槽号顺序先放满 A 组）：
//   ① 7 个目标（槽 0..6）：A 组 = 槽 0..3、B 组 = 槽 4..6；A 描述符里槽 4..6 为 Invalid，B 描述符里槽 0..3 为 Invalid
//   ② 4 个目标：64 不超 64，不拆（原描述符照用、没有 B 组）
//   ③ 5 个目标在槽 0 1 3 4 5（槽 2 留空）：A 组 = 0 1 3 4、B 组 = 5（空槽不算目标）
//   ④ 生产建法 px_rps 与预建 / 预热 / 前瞻共用的 par_render：建出的管线都带 B 组管线（px_pso_b 非空），即预建不再跳过
//   ⑤ apple7 档：7 目标不拆；⑥ Metal 4（受限档不会出现，apple6 不在 Metal 4 族）：不拆；⑦ 生产路径在本机（支持 Apple7 族）不拆
//   ⑧ 屏蔽写开关（gal_spvx.c 文件头 ④）：片元入口声明了 S2A_NOWR（function_constant 107）、按生产经 fn_spec 特化，B 组登记标上 nowr；
//     4×1 目标、全屏三角形 = 4 个片元，每个片元 S2A_NOWR 为假时原子加 1：A 组管线画一次计数 4，B 组管线画一次计数仍是 4（写不发生）
//   ⑨ 旧库（入口没有这个开关）：B 组不标 nowr，B 组管线照样写（计数 4 → 8，即现状：两遍各写一次，由 swrite_note 记【红】）
#include "nvn_mtl_view.h"   // nvn_mtl.m 的声明视图（tools/nvn_mtl_view.py）：nvn_mtl.m 编一次、各单测共用，链 $(NVN_MTL_VIEW_LIB)
static unsigned checks, fails;
#define VERIFY(c, ...) do { checks++; int ok_ = !!(c); if (!ok_) fails++; printf("%s ", ok_ ? "PASS" : "FAIL"); printf(__VA_ARGS__); putchar('\n'); fflush(stdout); } while (0)

static NSString *const kSrc = @"#include <metal_stdlib>\nusing namespace metal;\n"
    "struct V { float4 p [[position]]; };\n"
    "vertex V vs(uint i [[vertex_id]]) { V o; o.p = float4(float(i & 1), float(i >> 1), 0.5, 1); return o; }\n"
    "struct F { half4 c0 [[color(0)]]; half4 c1 [[color(1)]]; half4 c2 [[color(2)]]; half4 c3 [[color(3)]]; half4 c4 [[color(4)]]; half4 c5 [[color(5)]]; half4 c6 [[color(6)]]; };\n"
    "fragment F fs() { F o; o.c0 = o.c1 = o.c2 = o.c3 = o.c4 = o.c5 = o.c6 = half4(1); return o; }\n";
#define NEED(c) do { if (!(c)) { fprintf(stderr, "t_nvn_px_store: %s 不成立（第 %d 行）\n", #c, __LINE__); exit(2); } } while (0)
static NSString *const kSrcW = @"#include <metal_stdlib>\nusing namespace metal;\n"
    "struct V { float4 p [[position]]; };\n"
    "vertex V vsf(uint i [[vertex_id]]) { float2 q = float2((i << 1) & 2, i & 2); V o; o.p = float4(q * 2.0 - 1.0, 0.5, 1); return o; }\n"
    "constant bool S2A_NOWR [[function_constant(107)]];\n"
    "constant bool NOWR_ON = is_function_constant_defined(S2A_NOWR) && S2A_NOWR;\n"
    "struct F { half4 c0 [[color(0)]]; half4 c1 [[color(1)]]; half4 c2 [[color(2)]]; half4 c3 [[color(3)]]; half4 c4 [[color(4)]]; half4 c5 [[color(5)]]; half4 c6 [[color(6)]]; };\n"
    "fragment F fsw(device atomic_uint *n [[buffer(0)]]) { if (!NOWR_ON) atomic_fetch_add_explicit(n, 1u, memory_order_relaxed); F o; o.c0 = o.c1 = o.c2 = o.c3 = o.c4 = o.c5 = o.c6 = half4(1); return o; }\n";
static NSString *const kSrcO = @"#include <metal_stdlib>\nusing namespace metal;\n"
    "struct F { half4 c0 [[color(0)]]; half4 c1 [[color(1)]]; half4 c2 [[color(2)]]; half4 c3 [[color(3)]]; half4 c4 [[color(4)]]; half4 c5 [[color(5)]]; half4 c6 [[color(6)]]; };\n"
    "fragment F fso(device atomic_uint *n [[buffer(0)]]) { atomic_fetch_add_explicit(n, 1u, memory_order_relaxed); F o; o.c0 = o.c1 = o.c2 = o.c3 = o.c4 = o.c5 = o.c6 = half4(1); return o; }\n";
static id<MTLFunction> t_vs, t_fs;
// 用管线 ps 往挂在 mask 那些槽上的 4×1 RGBA16F 目标画一个全屏三角形（4 个片元），片元缓冲 0 = 计数 cnt
static void draw_count(id<MTLRenderPipelineState> ps, unsigned mask, id<MTLBuffer> cnt) {
    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:4 height:1 mipmapped:NO]; td.usage = MTLTextureUsageRenderTarget;
    for (int i = 0; i < 8; i++) if (mask >> i & 1) { rp.colorAttachments[i].texture = [g_dev newTextureWithDescriptor:td]; rp.colorAttachments[i].loadAction = MTLLoadActionClear; rp.colorAttachments[i].storeAction = MTLStoreActionStore; }
    id<MTLCommandQueue> q = [g_dev newCommandQueue]; id<MTLCommandBuffer> cb = [q commandBuffer]; id<MTLRenderCommandEncoder> re = [cb renderCommandEncoderWithDescriptor:rp];
    [re setRenderPipelineState:ps]; [re setFragmentBuffer:cnt offset:0 atIndex:0]; [re drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3]; [re endEncoding];
    [cb commit]; [cb waitUntilCompleted]; NEED(!cb.error);
}
static MTLRenderPipelineDescriptor *desc(int n, int gap) {   // n 个 RGBA16F 目标；gap ≥ 0：那一槽留空、目标往后挪一槽
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new]; d.vertexFunction = t_vs; d.fragmentFunction = t_fs;
    for (int i = 0, slot = 0; i < n; i++, slot++) { if (slot == gap) slot++; d.colorAttachments[slot].pixelFormat = MTLPixelFormatRGBA16Float; }
    return d;
}
static unsigned fmask(MTLRenderPipelineDescriptor *d) { unsigned m = 0; for (int i = 0; i < 8; i++) if (d.colorAttachments[i].pixelFormat != MTLPixelFormatInvalid) m |= 1u << i; return m; }
static int split_of(MTLRenderPipelineDescriptor *d, unsigned *ma, unsigned *mb) {   // 回 1 = 拆；*ma / *mb 为 A / B 描述符挂着的槽
    PxB *b = nil; MTLRenderPipelineDescriptor *a = px_pso_a(d, &b);
    *ma = fmask(a); *mb = b ? fmask(b->d) : 0;
    return b != nil && a != d;
}
int main(void) {
    @autoreleasepool {
        g_dev = MTLCreateSystemDefaultDevice(); NEED(g_dev);
        NSError *e = nil; id<MTLLibrary> lib = [g_dev newLibraryWithSource:kSrc options:nil error:&e];
        if (!lib) fprintf(stderr, "MSL: %s\n", e.localizedDescription.UTF8String);
        NEED(lib); t_vs = [lib newFunctionWithName:@"vs"]; t_fs = [lib newFunctionWithName:@"fs"];
        unsigned ma, mb;
        g_m3 = 1; g_px_store_fam_test = 0;   // apple6 档：Metal 3、不支持 Apple7 族
        VERIFY(split_of(desc(7, -1), &ma, &mb) && ma == 0x0f && mb == 0x70, "① 7 目标：A 组槽 0..3、B 组槽 4..6（读到 A %#x B %#x）", ma, mb);
        VERIFY(!split_of(desc(4, -1), &ma, &mb) && ma == 0x0f && !mb, "② 4 目标：64 不超 64，不拆（读到 A %#x B %#x）", ma, mb);
        VERIFY(split_of(desc(5, 2), &ma, &mb) && ma == 0x1b && mb == 0x20, "③ 5 目标在槽 0 1 3 4 5：A 组 0 1 3 4、B 组 5（读到 A %#x B %#x）", ma, mb);
        e = nil; id<MTLRenderPipelineState> p1 = px_rps(desc(7, -1), &e);
        VERIFY(p1 && px_pso_b(p1), "④ px_rps：7 目标建出 A 组管线且带 B 组管线（%s）", e ? e.localizedDescription.UTF8String : "无错");
        e = nil; id<MTLRenderPipelineState> p2 = par_render(desc(7, -1), nil, &e);
        VERIFY(p2 && px_pso_b(p2), "④ par_render（预建 / 预热 / 前瞻共用）：7 目标建出 A 组管线且带 B 组管线（%s）", e ? e.localizedDescription.UTF8String : "无错");
        g_px_store_fam_test = 1;   // apple7 档
        VERIFY(!split_of(desc(7, -1), &ma, &mb) && ma == 0x7f, "⑤ apple7 档：7 目标不拆（读到 A %#x）", ma);
        g_px_store_fam_test = 0; g_m3 = 0;   // Metal 4
        VERIFY(!split_of(desc(7, -1), &ma, &mb) && ma == 0x7f, "⑥ Metal 4：不拆（读到 A %#x）", ma);
        g_px_store_fam_test = -1; g_m3 = 1;
        VERIFY(!split_of(desc(7, -1), &ma, &mb) && ma == 0x7f, "⑦ 生产路径：本机（支持 Apple7 族）7 目标不拆（读到 A %#x）", ma);
        g_px_store_fam_test = 0;   // ⑧ ⑨ 回 apple6 档
        id<MTLLibrary> lw = [g_dev newLibraryWithSource:kSrcW options:nil error:&e], lo = lw ? [g_dev newLibraryWithSource:kSrcO options:nil error:&e] : nil;
        if (!lo) fprintf(stderr, "MSL: %s\n", e.localizedDescription.UTF8String);
        NEED(lw && lo);
        id<MTLFunction> vf = [lw newFunctionWithName:@"vsf"], fw = fn_spec(lw, @"fsw", [MTLFunctionConstantValues new], &e), fo = [lo newFunctionWithName:@"fso"];   // 同 lib_entry：声明了常量的按空常量特化
        NEED(vf && fw && fo);
        for (int k = 0; k < 2; k++) {
            MTLRenderPipelineDescriptor *d = desc(7, -1); d.vertexFunction = vf; d.fragmentFunction = k ? fo : fw;
            e = nil; id<MTLRenderPipelineState> pa = px_rps(d, &e), pb = pa ? px_pso_b(pa) : nil; NEED(pa && pb);
            PxB *b = objc_getAssociatedObject(pa, &k_px_b);
            id<MTLBuffer> cnt = [g_dev newBufferWithLength:4 options:MTLResourceStorageModeShared]; *(uint32_t *)cnt.contents = 0;
            draw_count(pa, 0x0f, cnt); uint32_t na = *(uint32_t *)cnt.contents; draw_count(pb, 0x70, cnt); uint32_t nb = *(uint32_t *)cnt.contents;
            if (!k) VERIFY(b->nowr && na == 4 && nb == 4, "⑧ 入口有 S2A_NOWR：B 组标 nowr、A 组画后计数 4、B 组画后仍 4（读到 nowr %d、%u → %u）", b->nowr, na, nb);
            else VERIFY(!b->nowr && na == 4 && nb == 8, "⑨ 旧库（入口没有开关）：B 组不标 nowr、照样写，计数 4 → 8（读到 nowr %d、%u → %u）", b->nowr, na, nb);
        }
    }
    printf("%s t_nvn_px_store：%u 项，%u 项不符\n", fails ? "✗" : "✓", checks, fails);
    return fails ? 1 : 0;
}
