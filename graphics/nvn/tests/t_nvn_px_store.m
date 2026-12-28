// 像素存储上限（nvn_mtl.m px_store_est / px_store_skip，D-R6AZ 12-28）：投机建（预热 / 预建 / 前瞻）之前估一组颜色目标每像素的片上存储，
//   可能超上限就不建（Metal 超限时直接中止进程：iPhone12,1 / apple6「requires 112 bytes of pixel storage. This device supports 64 bytes.」）。
// 期望（按约定手写，不由被测实现推出）：格式表没核到前，每个颜色目标按最大可能 16 字节、上限按见到过的最小值 64 字节——
//   ① 7 个颜色目标：上界 7 × 16 = 112 字节 > 64 → 跳过（D-R6AZ 那一组：设备原话 112 对 64）
//   ② 4 个颜色目标：上界 64 字节，不超 → 照建（不多跳）；格式最小的 R8 也按 16 算（估大不估小）
//   ③ 5 个：80 字节 > 64 → 跳过；空槽（中间隔一个 Invalid）不算目标
//   ④ 跳过计数：① ③ 两次 → 2；② 不计
//   ①–④ 按 apple6 档（不支持 Apple7 族，A13 那台）判；⑤ apple7 档：同一个 7 目标组合照常预建（回 0）、不计数——和改前 main 一样
//   ⑥ 生产路径（不设单测档）在本机（Apple 芯片 Mac 都支持 Apple7 族）上不跳过
#include "nvn_mtl_view.h"   // nvn_mtl.m 的声明视图（tools/nvn_mtl_view.py）：nvn_mtl.m 编一次、各单测共用，链 $(NVN_MTL_VIEW_LIB)
static unsigned checks, fails;
#define VERIFY(c, ...) do { checks++; int ok_ = !!(c); if (!ok_) fails++; printf("%s ", ok_ ? "PASS" : "FAIL"); printf(__VA_ARGS__); putchar('\n'); fflush(stdout); } while (0)

static MTLRenderPipelineDescriptor *desc(int n, MTLPixelFormat pf, int gap) {   // n 个颜色目标；gap ≥ 0：那一槽留空、目标往后挪一槽
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    for (int i = 0, slot = 0; i < n; i++, slot++) { if (slot == gap) slot++; d.colorAttachments[slot].pixelFormat = pf; }
    return d;
}
int main(void) {
    @autoreleasepool {
        uint64_t s0 = g_px_store_skipped;
        g_px_store_fam_test = 0;   // apple6 档
        MTLRenderPipelineDescriptor *d7 = desc(7, MTLPixelFormatRGBA16Float, -1), *d4 = desc(4, MTLPixelFormatR8Unorm, -1), *d5 = desc(5, MTLPixelFormatRGBA8Unorm, 2);
        VERIFY(px_store_est(d7) == 112, "① 7 个颜色目标上界 112 字节（读到 %u）", px_store_est(d7));
        VERIFY(px_store_skip(d7, "t", nil, nil) == 1, "① 112 > 64：投机建跳过");
        VERIFY(px_store_est(d4) == 64, "② 4 个 R8 也按每个 16 字节算，上界 64（读到 %u）", px_store_est(d4));
        VERIFY(px_store_skip(d4, "t", nil, nil) == 0, "② 64 不超 64：照建");
        VERIFY(px_store_est(d5) == 80, "③ 5 个（槽 2 留空、目标在 0 1 3 4 5）上界 80（读到 %u）", px_store_est(d5));
        VERIFY(px_store_skip(d5, "t", nil, nil) == 1, "③ 80 > 64：跳过");
        VERIFY(g_px_store_skipped - s0 == 2, "④ 跳过计数 2（读到 %llu）", (unsigned long long)(g_px_store_skipped - s0));
        g_px_store_fam_test = 1;   // apple7 档
        VERIFY(px_store_skip(d7, "t", nil, nil) == 0, "⑤ apple7 档：7 目标组合照常预建");
        VERIFY(g_px_store_skipped - s0 == 2, "⑤ apple7 档不计跳过（读到 %llu，应仍 2）", (unsigned long long)(g_px_store_skipped - s0));
        g_px_store_fam_test = -1;
        if (!g_dev) g_dev = MTLCreateSystemDefaultDevice();
        VERIFY(g_dev && px_store_skip(d7, "t", nil, nil) == 0, "⑥ 生产路径：本机（Apple 芯片 Mac，支持 Apple7 族）7 目标照建");
    }
    printf("%s t_nvn_px_store：%u 项，%u 项不符\n", fails ? "✗" : "✓", checks, fails);
    return fails ? 1 : 0;
}
