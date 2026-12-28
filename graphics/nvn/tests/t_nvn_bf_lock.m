// 可读瓦片版特化（bf_fn）的锁只护表与在途登记（D-MRKW 12-28）：native-test-nvn_bf_lock
// 起因：iPhone 实机三次「提交线程一次提交 ≥ 700 ms」全线程现场，提交线程都停在 bf_fn 取 g_fz_fn_lock，持锁的是预热工人，
//   正在锁里 newFunctionWithName:constantValues: 等编译服务回话（同局编译服务 5 秒慢编译 7 次），一次提交卡 1–2 秒。
// 特化换成可控的桩（BF_SPECIALIZE）：按本线程的 t_mode 决定快、卡到放行、失败。期望全部按规则手写，不跑被测实现推：
//   ① 线程甲特化键 K1 卡住时，主线程要另一个键 K2：照常特化、当场返回（< 300 ms；甲仍卡着）
//   ② 甲卡着时，主线程要表里已有的键 K3：当场返回表里那个对象，桩不调
//   ③ 甲卡着时，线程乙要同一个键 K1：等甲（乙在放行前不返回）；放行后甲乙拿到同一个对象，K1 的桩只调 1 次，同键等待计 1 次
//   ④ 特化失败（桩返回 nil）：返回 nil、不进表、在途摘掉——同键再要一次桩再调一次（同原先失败不进表）
// 同类（同日扫描，持全局锁读包 + 特化，提交线程也拿这把锁）：vin_fn（g_vin_lock）、pull_fn（g_pull_lock）、fs_typed_fn（g_fnt_mu）。
//   卡住的办法不改被测代码：库目录里放一个同名的命名管道（FIFO），读包那一步 open 会一直等到有人以写方式打开它。
//   ⑤⑥⑦ 线程甲首遇着色器 A、卡在读包时，主线程要着色器 B（库目录里没有它的文件，当场「没有库」）：当场返回（< 300 ms，甲仍卡着）；放行后甲返回 nil（空文件 = 没有库）。
//   改前：主线程等甲持着的那把全局锁，放行前不返回（按 2 秒判超时、再放行收尾）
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
static void fifo_release(const char *p) { int fd = open(p, O_WRONLY | O_NONBLOCK); if (fd >= 0) close(fd); }   // 读的那一方正等着：以写打开再关，它的 open 返回、读到空文件
// 甲在 blk_a 里卡在 fifo 上时，主线程跑 blk_b：返回 blk_b 用时（ms，超过 2000 记 -1）；收尾放行甲、等它返回，*a_out 记甲的结果是否为 nil
static double probe(const char *fifo, id (^blk_a)(void), id (^blk_b)(void), int *a_nil, int *a_waited) {
    __block id ra = (id)[NSObject new]; __block int a_done = 0; dispatch_group_t g = dispatch_group_create();
    dispatch_group_async(g, dispatch_get_global_queue(0, 0), ^{ ra = blk_a(); a_done = 1; });
    usleep(150000);   // 甲进到读包、在 open 上等
    *a_waited = !a_done;
    __block double ms = -1; dispatch_semaphore_t done = dispatch_semaphore_create(0); uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    dispatch_async(dispatch_get_global_queue(0, 0), ^{ (void)blk_b(); ms = ms_since(t0); dispatch_semaphore_signal(done); });
    long to = dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
    if (to) ms = -1;
    *a_waited = *a_waited && !a_done;
    for (int i = 0; i < 400 && !a_done; i++) { fifo_release(fifo); usleep(5000); }
    dispatch_group_wait(g, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    if (to) dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    *a_nil = a_done && !ra;
    return ms;
}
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
        // ⑤⑥⑦ 同类：库目录放 A 的命名管道
        char dir[] = "/tmp/t_bf_lock.XXXXXX"; const int have_dir = mkdtemp(dir) != NULL; ck(have_dir, "前提：临时库目录");
        g_msl_dir = @(dir);
        struct { const char *what, *suffix; int kind; } C[3] = {{"⑤ vin_fn（g_vin_lock）", "_bv", 0}, {"⑥ pull_fn（g_pull_lock）", "_bp", 1}, {"⑦ fs_typed_fn（g_fnt_mu）", "_ft", 2}};
        for (int c = 0; have_dir && c < 3; c++) {
            char ka[32], kb[32]; snprintf(ka, sizeof ka, "a%d00000000000000_b", c); snprintf(kb, sizeof kb, "b%d00000000000000_b", c);
            char fifo[600]; snprintf(fifo, sizeof fifo, "%s/%.16s%s.metallib", dir, ka, C[c].suffix);
            if (mkfifo(fifo, 0600)) { ck(0, "前提：命名管道"); continue; }
            NvShader *sa = [NvShader new], *sb = [NvShader new]; strcpy(sa->key, ka); strcpy(sb->key, kb);
            for (NvShader *o in @[sa, sb]) { o->rf.has_vin = 1; o->ventry = @"main0"; o->has_pull = 1; o->layer_out = 0; o->pull_rt = 0; o->fout_fc = 0; }
            const int kind = C[c].kind;
            id (^call)(NvShader *) = ^id(NvShader *o) { return kind == 0 ? vin_fn(o) : kind == 1 ? pull_fn(o) : fs_typed_fn(o, 0x101); };
            int a_nil = 0, a_waited = 0;
            double ms = probe(fifo, ^id{ return call(sa); }, ^id{ return call(sb); }, &a_nil, &a_waited);
            printf("    %s：甲卡着时要另一支用时 %s\n", C[c].what, ms < 0 ? "超过 2000 ms" : [NSString stringWithFormat:@"%.1f ms", ms].UTF8String);
            char msg[256]; snprintf(msg, sizeof msg, "%s 甲卡在读包时要另一支：当场返回（< 300 ms，甲仍卡着）；放行后甲返回 nil", C[c].what);
            ck(a_waited && ms >= 0 && ms < 300 && a_nil, msg);
            unlink(fifo);
        }
        if (have_dir) rmdir(dir);
    }
    if (bad) { printf("✗ t_nvn_bf_lock：%d 项里 %d 项不符\n", n, bad); return 1; }
    printf("✓ t_nvn_bf_lock：%d 项全过\n", n); return 0;
}
