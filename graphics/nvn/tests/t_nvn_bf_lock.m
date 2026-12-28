// 可读瓦片版特化（bf_fn）的锁只护表与在途登记（D-MRKW 12-28）：native-test-nvn_bf_lock
// 起因：iPhone 实机三次「提交线程一次提交 ≥ 700 ms」全线程现场，提交线程都停在 bf_fn 取 g_fz_fn_lock，持锁的是预热工人，
//   正在锁里 newFunctionWithName:constantValues: 等编译服务回话（同局编译服务 5 秒慢编译 7 次），一次提交卡 1–2 秒。
// 特化换成可控的桩（BF_SPECIALIZE）：按本线程的 t_mode 决定快、卡到放行、失败。期望全部按规则手写，不跑被测实现推：
//   ① 线程甲特化键 K1 卡住时，主线程要另一个键 K2：照常特化、当场返回（< 300 ms；甲仍卡着）
//   ② 甲卡着时，主线程要表里已有的键 K3：当场返回表里那个对象，桩不调
//   ③ 甲卡着时，线程乙要同一个键 K1：等甲（乙在放行前不返回）；放行后甲乙拿到同一个对象，K1 的桩只调 1 次，同键等待计 1 次
//   ④ 特化失败（桩返回 nil）：返回 nil、不进表、在途摘掉——同键再要一次桩再调一次（同原先失败不进表）
#define BF_SPECIALIZE(lib, cv, e) bf_stub()
@protocol MTLFunction; static id<MTLFunction> bf_stub(void);
#include "../gfx/nvn/nvn_mtl.m"
static __thread int t_mode;   // 0 快 1 卡到 g_go 放行 2 失败
static dispatch_semaphore_t g_go; static _Atomic int g_calls;
static id<MTLFunction> bf_stub(void) {
    atomic_fetch_add(&g_calls, 1);
    if (t_mode == 1) dispatch_semaphore_wait(g_go, DISPATCH_TIME_FOREVER);
    return t_mode == 2 ? nil : (id<MTLFunction>)[NSObject new];
}
static int bad, n;
static void ck(int ok, const char *what) { n++; printf("%s %s\n", ok ? "  ✓" : "  ✗", what); if (!ok) bad++; }
static double ms_since(uint64_t t0) { return (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6; }
int main(void) {
    @autoreleasepool {
        g_go = dispatch_semaphore_create(0);
        NvShader *fs = [NvShader new]; strcpy(fs->key, "00112233aabbccdd_b"); fs->rf.nfc = 1; fs->rf.nfo = 1; fs->rf.fo_color[0] = 0;
        fs->bf_lib = (id<MTLLibrary>)[NSObject new]; fs->bf_tried = 2;   // 库已在（不走读包）
        static const int fx[1] = {0}; static const uint8_t lmap[8] = {0, 1, 2, 3, 4, 5, 6, 7};   // 静态：块里要引用
        // 先放一个 K3（fbmask 3）进表
        id<MTLFunction> k3 = bf_fn(fs, fx, 3, lmap);
        // 甲：K1（fbmask 1）卡住
        __block id<MTLFunction> a = nil, b = nil; __block int a_done = 0, b_done = 0;
        dispatch_group_t g = dispatch_group_create();
        dispatch_group_async(g, dispatch_get_global_queue(0, 0), ^{ t_mode = 1; a = bf_fn(fs, fx, 1, lmap); a_done = 1; t_mode = 0; });
        for (int i = 0; i < 200 && atomic_load(&g_calls) < 2; i++) usleep(5000);   // 等甲进到桩里（K3 1 次 + K1 1 次）
        ck(atomic_load(&g_calls) == 2 && !a_done, "前提：甲已进 K1 的特化、卡着");
        // ① 另一个键 K2（fbmask 2）
        uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); id<MTLFunction> k2 = bf_fn(fs, fx, 2, lmap); double ms2 = ms_since(t0);
        printf("    K2 用时 %.1f ms\n", ms2);
        ck(k2 && ms2 < 300 && !a_done, "① 甲卡着时要另一个键：当场特化返回（< 300 ms），甲仍卡着");
        // ② 表里已有的 K3
        t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); int c0 = atomic_load(&g_calls); id<MTLFunction> k3b = bf_fn(fs, fx, 3, lmap); double ms3 = ms_since(t0);
        ck(k3b == k3 && atomic_load(&g_calls) == c0 && ms3 < 300 && !a_done, "② 甲卡着时要表里已有的键：当场拿到同一个对象，桩不调");
        // ③ 乙要同一个 K1
        uint64_t w0 = atomic_load(&g_bf_fly_waits); c0 = atomic_load(&g_calls);
        dispatch_group_async(g, dispatch_get_global_queue(0, 0), ^{ t_mode = 1; b = bf_fn(fs, fx, 1, lmap); b_done = 1; t_mode = 0; });
        usleep(150000);
        ck(!b_done && atomic_load(&g_calls) == c0, "③ 乙要同一个键：在等甲，没有自己再特化");
        dispatch_semaphore_signal(g_go);
        long w = dispatch_group_wait(g, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
        ck(!w && a && a == b && atomic_load(&g_calls) == c0 && atomic_load(&g_bf_fly_waits) == w0 + 1, "③ 放行后甲乙同一个对象，K1 只特化 1 次，同键等待计 1 次");
        // ④ 失败
        t_mode = 2; c0 = atomic_load(&g_calls); id<MTLFunction> f4 = bf_fn(fs, fx, 4, lmap); id<MTLFunction> f4b = bf_fn(fs, fx, 4, lmap); t_mode = 0;
        bf_key bk; memset(&bk, 0, sizeof bk); memcpy(bk.key, fs->key, sizeof bk.key); bk.fbmask = 4; bk.nfc = 1; memcpy(bk.lmap, lmap, 8);
        ck(!f4 && !f4b && atomic_load(&g_calls) == c0 + 2 && !hm_get_id(&g_bf_fly, &bk) && !hm_get_id(&g_bf_fn, &bk), "④ 特化失败：返回 nil、不进表、在途摘掉，再要一次再特化一次");
    }
    if (bad) { printf("✗ t_nvn_bf_lock：%d 项里 %d 项不符\n", n, bad); return 1; }
    printf("✓ t_nvn_bf_lock：%d 项全过\n", n); return 0;
}
