// 预热插队（nvn_mtl.m warm_urgent_index / warm_bump / warm_pick，11-06 卡顿线异度3 冷装读档：场景管线排在清单末尾、第一帧干等 2714 ms）：直接包含生产 nvn_mtl.m。
// 清单 6 条 R 行（顶点|片元）：0 a|x、1 b|y、2 c|z、3 c|z、4 d|w、5 e|v。期望按规则手写：
//   ① 什么都不插：按清单顺序 0 1 2 3 4 5，之后 -1
//   ② 先插 c|z → 先领 2 3，再顺序 0；此时再插 c|z 不重复入队（已领）；插 e|v → 下一个领 5；之后顺序 1 4，顺序路走到 5 时跳过（已领），然后 -1
//   ③ 插一对清单里没有的、或片元为空的 → 不改顺序；收尾（warm_urgent_end）后再插 → 不入队
@class WarmTask; static void bx_exact(WarmTask *t); static void bx_base(WarmTask *t);
#define WARM_BASE_EXACT bx_exact
#define WARM_BASE_R bx_base
#define WARM_BG_TASK bg_task
#define WARM_HOLD_US 5000
@class WarmTask; static void bg_task(WarmTask *t);
#include "../gfx/nvn/nvn_mtl.m"
static char g_bg_seq[64]; static _Atomic int g_bg_n;
static void bg_put(char c) { int i = atomic_fetch_add(&g_bg_n, 1); if (i < 63) g_bg_seq[i] = c; }
static void bg_task(WarmTask *t);
static int g_bx_exact, g_bx_base; static char g_bx_seq[64];
static int g_bg_drop;   // 编完这一条余量就掉
static void bg_task(WarmTask *t) { if (g_bg_drop) { g_bg_drop = 0; atomic_store(&g_mem_avail_fake, (int64_t)100 << 20); } bg_put(t->kind == 1 ? 'R' : t->kind == 2 ? 'C' : t->kind == 4 ? 'M' : 'S'); }
static void bx_exact(WarmTask *t) { g_bx_seq[g_bx_exact++ + g_bx_base] = t->kind == 2 ? 'c' : t->kind == 4 ? 'm' : '?'; }
static pthread_t g_bx_thr; static _Atomic int g_bx_thr_n, g_bx_other, g_bx_slow;   // ⑧ 基础遍是哪几条线程跑的；g_bx_slow：每行基础 20 ms（两路都进基础遍时一定会分到两条线程）
static void bx_base(WarmTask *t) { if (atomic_load(&g_bx_slow)) usleep(20000); g_bx_seq[g_bx_exact + g_bx_base++] = t->kind == 1 ? 'r' : 's';
    if (!atomic_fetch_add(&g_bx_thr_n, 1)) g_bx_thr = pthread_self(); else if (!pthread_equal(g_bx_thr, pthread_self())) atomic_store(&g_bx_other, 1); }
static int bad;
static void ck(int ok, const char *what) { printf("%s %s\n", ok ? "  ✓" : "  ✗", what); if (!ok) bad++; }
static NSArray<WarmTask *> *mk(void) {
    const char *p[6][2] = {{"a", "x"}, {"b", "y"}, {"c", "z"}, {"c", "z"}, {"d", "w"}, {"e", "v"}};
    NSMutableArray *a = [NSMutableArray array];
    for (int i = 0; i < 6; i++) { WarmTask *t = [WarmTask new]; t->kind = 1; t->vkey = @(p[i][0]); t->fkey = @(p[i][1]); [a addObject:t]; }
    return a;
}
static NSString *seq(_Atomic long *next, int k) { NSMutableArray *o = [NSMutableArray array]; for (int i = 0; i < k; i++) [o addObject:@(warm_pick(next, 6))]; return [o componentsJoinedByString:@" "]; }
int main(void) {
    @autoreleasepool {
        // 先建基础那一遍：清单 R C M S R（kind 1 2 4 0 1）→ 图形行与库行走基础（r / s），计算 / 网格当场编精确的（c / m），顺序照清单；精确的那遍（warm_pick）不再领 C、M
        { NSMutableArray<WarmTask *> *l = [NSMutableArray array]; const int ks[5] = {1, 2, 4, 0, 1};
          for (int i = 0; i < 5; i++) { WarmTask *t = [WarmTask new]; t->kind = ks[i]; t->vkey = @"a"; t->fkey = @"x"; [l addObject:t]; }
          warm_urgent_index(l); for (int j = 0; j < 5; j++) warm_base_step(l, j);
          ck(!strcmp(g_bx_seq, "rcmsr"), "先建基础遍：顺序 r c m s r（计算 / 网格当场编，不押后）");
          _Atomic long nx = 0; NSMutableArray *got = [NSMutableArray array]; for (long i; (i = warm_pick(&nx, 5)) >= 0; ) [got addObject:@(i)];
          ck([[got componentsJoinedByString:@" "] isEqualToString:@"0 3 4"], "下一遍只剩 0 3 4：C、M 已领，不重编");
          g_bx_exact = g_bx_base = 0; memset(g_bx_seq, 0, sizeof g_bx_seq); warm_base_step(l, 1);
          ck(g_bx_exact == 0, "同一计算行再来一次：已领过，不重编"); }
        // 放行之后的后台工人（真首装）：清单 R0 M1 C2 S3 R4，窗口里先编 M1 R0；窗外 C2 当场编、S3 / R4 走先建基础那一遍，再精确。余量低：只有窗口在跑，余量回来才接窗外
        { NSMutableArray<WarmTask *> *l = [NSMutableArray array]; const int ks[5] = {1, 4, 2, 0, 1};
          for (int i = 0; i < 5; i++) { WarmTask *t = [WarmTask new]; t->kind = ks[i]; t->vkey = @"a"; t->fkey = @"x"; [l addObject:t]; }
          warm_urgent_index(l); long ord[2] = {1, 0}; g_bg_n = 0; memset(g_bg_seq, 0, sizeof g_bg_seq); g_bx_exact = g_bx_base = 0; memset(g_bx_seq, 0, sizeof g_bx_seq);
          warm_bg *b = calloc(1, sizeof *b); b->tasks = l; b->n = 5; atomic_store(&b->bnext, 2); b->worder = ord; b->wm = 2; b->base_first = 1; b->roll = 1; atomic_store(&b->left, 1);
          atomic_store(&g_mem_avail_fake, (int64_t)100 << 20);   // 100 MB：低于 1536
          __block int done = 0; dispatch_group_t gg = dispatch_group_create(); dispatch_group_async(gg, dispatch_get_global_queue(0, 0), ^{ warm_bg_worker(b); done = 1; });
          usleep(120000); ck(!strcmp(g_bg_seq, "MR") && !done && !g_bx_exact && !g_bx_base, "低余量：只编了窗口 M1、R0，窗外（先建基础遍、精确遍）一条没跑");
          atomic_store(&g_mem_avail_fake, (int64_t)4096 << 20); dispatch_group_wait(gg, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
          ck(done && !strcmp(g_bx_seq, "csr"), "余量回来：窗外先建基础遍照清单序 C2 当场编、S3 / R4 走基础（c s r）");
          ck(!strcmp(g_bg_seq, "MRSR"), "再精确：只剩 S3、R4（窗口的 M1、R0 与当场编的 C2 不重编）");
          // 先建基础遍已走完（bnext = n），精确遍编完第一条 R0 余量就掉：别的一条不领，急件不受影响；余量回来接着编完
          warm_urgent_index(l); g_bg_n = 0; memset(g_bg_seq, 0, sizeof g_bg_seq); g_bx_exact = g_bx_base = 0;
          memset(b, 0, sizeof *b); b->tasks = l; b->n = 5; atomic_store(&b->bnext, 5); b->base_first = 1; b->roll = 1; atomic_store(&b->left, 1);
          done = 0; g_bg_drop = 1;
          dispatch_group_async(gg, dispatch_get_global_queue(0, 0), ^{ warm_bg_worker(b); done = 1; });
          usleep(120000); ck(!strcmp(g_bg_seq, "R") && !done, "精确遍途中余量掉了：停在 R0");
          warm_bump("a", "x");   // 急件索引只含图形 / 网格行：M1、R4 与已领的 R0 同一对
          usleep(120000); ck(!strcmp(g_bg_seq, "RMR") && !done, "低余量时急件 M1、R4 照编，别的一条不领");
          atomic_store(&g_mem_avail_fake, (int64_t)4096 << 20); dispatch_group_wait(gg, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
          ck(done && !strcmp(g_bg_seq, "RMRCS"), "余量回来：按清单序编完其余 C、S");
          atomic_store(&g_mem_avail_fake, -2); free(b); atomic_store(&g_wu_bumped, 0); atomic_store(&g_wu_taken, 0); }
        // ⑤ 先建基础那一遍走不走（12-28 普查：原先只在真首装走，94% 的局一条基础没建）：期望按规则手写——混合管线开着就走，
        //   低余量压住两遍（roll）只在真首装（首帧前真编 ≥ 32、不是之后的启动）；混合管线关着不走（负对照）
        { int bf, ro;
          warm_bg_mode(1, 0, WARM_WHY_LATER, &bf, &ro); ck(bf == 1 && ro == 0, "⑤ 之后的启动、混合开：走基础遍，低余量不压精确遍");
          warm_bg_mode(1, 0, WARM_WHY_NOMARK, &bf, &ro); ck(bf == 1 && ro == 0, "⑤ 首装但首帧前真编 0 条（清单没有首帧标记）：走基础遍");
          warm_bg_mode(1, 31, WARM_WHY_LIMIT, &bf, &ro); ck(bf == 1 && ro == 0, "⑤ 首帧前真编 31 条：走基础遍");
          warm_bg_mode(1, 32, WARM_WHY_LIMIT, &bf, &ro); ck(bf == 1 && ro == 1, "⑤ 真首装（≥ 32 条）：走基础遍，低余量压两遍（原口径）");
          warm_bg_mode(0, 500, WARM_WHY_LIMIT, &bf, &ro); ck(bf == 0 && ro == 0, "⑤ 负对照：混合管线关着，不走基础遍"); }
        // ⑥ 之后的启动（roll = 0）低余量：基础遍让开、精确遍照旧编完（基础遍加开之前它们不受余量压，不能因加开而被卡住）
        { NSMutableArray<WarmTask *> *l = [NSMutableArray array]; const int ks[3] = {1, 1, 1};
          for (int i = 0; i < 3; i++) { WarmTask *t = [WarmTask new]; t->kind = ks[i]; t->vkey = @"a"; t->fkey = @"x"; [l addObject:t]; }
          warm_urgent_index(l); g_bg_n = 0; memset(g_bg_seq, 0, sizeof g_bg_seq); g_bx_exact = g_bx_base = 0; memset(g_bx_seq, 0, sizeof g_bx_seq);
          warm_bg *b = calloc(1, sizeof *b); b->tasks = l; b->n = 3; atomic_store(&b->bnext, 0); b->base_first = 1; b->roll = 0; atomic_store(&b->left, 1);
          atomic_store(&g_mem_avail_fake, (int64_t)100 << 20);
          __block int done = 0; dispatch_group_t gg = dispatch_group_create(); dispatch_group_async(gg, dispatch_get_global_queue(0, 0), ^{ warm_bg_worker(b); done = 1; });
          dispatch_group_wait(gg, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
          ck(done && !g_bx_base && !strcmp(g_bg_seq, "RRR"), "⑥ 之后的启动低余量：不建基础，精确遍照旧编完 3 条");
          // 余量够：基础遍照清单序走完 3 行，再精确遍 3 条
          warm_urgent_index(l); g_bg_n = 0; memset(g_bg_seq, 0, sizeof g_bg_seq); g_bx_exact = g_bx_base = 0; memset(g_bx_seq, 0, sizeof g_bx_seq);
          memset(b, 0, sizeof *b); b->tasks = l; b->n = 3; b->base_first = 1; atomic_store(&b->left, 1); done = 0;
          atomic_store(&g_mem_avail_fake, (int64_t)4096 << 20);
          dispatch_group_async(gg, dispatch_get_global_queue(0, 0), ^{ warm_bg_worker(b); done = 1; });
          dispatch_group_wait(gg, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
          ck(done && !strcmp(g_bx_seq, "rrr") && !strcmp(g_bg_seq, "RRR"), "⑥ 之后的启动余量够：先建 3 行基础（r r r），再精确 3 条");
          atomic_store(&g_mem_avail_fake, -2); free(b); atomic_store(&g_wu_bumped, 0); atomic_store(&g_wu_taken, 0); }
        // ⑦ 先建基础那一遍给前瞻让路（12-28 真机：基础遍和首遇 / 前瞻抢编译服务，首遇等待 38.6 s）：前瞻表里有一条在编的（used、没 done、没卡死）
        //   → 基础遍一行不取；那条编完 → 接着取完 3 行，记让路 1 次、时长 > 0。卡死过的那条（stuck）不挡（它可能永远编不完）
        { NSMutableArray<WarmTask *> *l = [NSMutableArray array];
          for (int i = 0; i < 3; i++) { WarmTask *t = [WarmTask new]; t->kind = 1; t->vkey = @"a"; t->fkey = @"x"; [l addObject:t]; }
          warm_urgent_index(l); g_bg_n = 0; memset(g_bg_seq, 0, sizeof g_bg_seq); g_bx_exact = g_bx_base = 0; memset(g_bx_seq, 0, sizeof g_bx_seq);
          atomic_store(&g_warm_base_yn, 0); atomic_store(&g_warm_base_yns, 0);
          hl_mutex_lock(&g_pp_mu); g_pp[0].used = 1; g_pp[0].done = 0; g_pp[0].stuck = 0; pthread_mutex_unlock(&g_pp_mu);
          warm_bg *b = calloc(1, sizeof *b); b->tasks = l; b->n = 3; b->base_first = 1; atomic_store(&b->left, 1);
          __block int done = 0; dispatch_group_t gg = dispatch_group_create(); dispatch_group_async(gg, dispatch_get_global_queue(0, 0), ^{ warm_bg_worker(b); done = 1; });
          usleep(150000); ck(!done && g_bx_base == 0, "⑦ 前瞻有一条在编：基础遍一行不取");
          hl_mutex_lock(&g_pp_mu); g_pp[0].done = 1; pthread_mutex_unlock(&g_pp_mu);
          dispatch_group_wait(gg, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
          ck(done && g_bx_base == 3 && atomic_load(&g_warm_base_yn) == 1 && atomic_load(&g_warm_base_yns) >= 100000000ull, "⑦ 那条编完：基础遍取完 3 行，让路 1 次、≥ 100 ms");
          warm_urgent_index(l); g_bx_exact = g_bx_base = 0; memset(g_bx_seq, 0, sizeof g_bx_seq); g_bg_n = 0; memset(g_bg_seq, 0, sizeof g_bg_seq);
          hl_mutex_lock(&g_pp_mu); g_pp[0].done = 0; g_pp[0].stuck = 1; pthread_mutex_unlock(&g_pp_mu);
          memset(b, 0, sizeof *b); b->tasks = l; b->n = 3; b->base_first = 1; atomic_store(&b->left, 1); done = 0;
          dispatch_group_async(gg, dispatch_get_global_queue(0, 0), ^{ warm_bg_worker(b); done = 1; });
          dispatch_group_wait(gg, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
          ck(done && g_bx_base == 3, "⑦ 在编的那条卡死过（stuck）：不挡，基础遍照取 3 行");
          hl_mutex_lock(&g_pp_mu); memset(&g_pp[0], 0, sizeof g_pp[0]); pthread_mutex_unlock(&g_pp_mu);
          free(b); atomic_store(&g_wu_bumped, 0); atomic_store(&g_wu_taken, 0); }
        // ⑧ 基础遍只一路：两个工人同跑，6 行基础都出自同一条线程；另一个直接去精确遍，6 条精确都编到
        { NSMutableArray<WarmTask *> *l = [NSMutableArray array];
          for (int i = 0; i < 6; i++) { WarmTask *t = [WarmTask new]; t->kind = 1; t->vkey = @"a"; t->fkey = @"x"; [l addObject:t]; }
          warm_urgent_index(l); g_bg_n = 0; memset(g_bg_seq, 0, sizeof g_bg_seq); g_bx_exact = g_bx_base = 0; memset(g_bx_seq, 0, sizeof g_bx_seq);
          atomic_store(&g_bx_thr_n, 0); atomic_store(&g_bx_other, 0); atomic_store(&g_bx_slow, 1);
          warm_bg *b = calloc(1, sizeof *b); b->tasks = l; b->n = 6; b->base_first = 1; atomic_store(&b->left, 2);
          dispatch_group_t gg = dispatch_group_create();
          for (int w = 0; w < 2; w++) dispatch_group_async(gg, dispatch_get_global_queue(0, 0), ^{ warm_bg_worker(b); });
          long r = dispatch_group_wait(gg, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
          ck(!r && g_bx_base == 6 && atomic_load(&g_bx_thr_n) == 6 && !atomic_load(&g_bx_other) && g_bg_n == 6, "⑧ 两个工人：6 行基础都在同一条线程，另一个去精确遍，精确 6 条"); atomic_store(&g_bx_slow, 0);
          free(b); atomic_store(&g_wu_bumped, 0); atomic_store(&g_wu_taken, 0); }
        _Atomic long next = 0; warm_urgent_index(mk());
        ck([seq(&next, 7) isEqualToString:@"0 1 2 3 4 5 -1"], "① 不插队：按清单顺序，领完回 -1");

        next = 0; warm_urgent_index(mk());
        warm_bump("c", "z");
        NSString *s1 = seq(&next, 3);
        warm_bump("c", "z");   // 2 3 已领：不重复入队
        warm_bump("e", "v");
        NSString *s2 = seq(&next, 4);
        printf("    ② 实际：%s | %s\n", s1.UTF8String, s2.UTF8String);
        ck([s1 isEqualToString:@"2 3 0"], "② 插 c|z：先领 2 3，再顺序 0");
        ck([s2 isEqualToString:@"5 1 4 -1"], "② 再插 c|z 不重复；插 e|v 先领 5；顺序路跳过已领的 5，领完回 -1");
        ck(atomic_load(&g_wu_bumped) == 3 && atomic_load(&g_wu_taken) == 3, "② 计数：插队 3 行、由急件领走 3 行");

        next = 0; warm_urgent_index(mk());
        warm_bump("q", "q"); warm_bump("a", NULL);
        ck([seq(&next, 2) isEqualToString:@"0 1"], "③ 清单里没有的对、片元为空的对：不改顺序");
        warm_urgent_end(); warm_bump("e", "v");
        ck([seq(&next, 1) isEqualToString:@"2"], "③ 收尾后再插不入队");

        // ④ 首遇让路：提交线程在等首遇管线（g_fu_waiting）时工人不领新行，等完放行；计一次让路
        next = 0; warm_urgent_index(mk());
        atomic_store(&g_fu_waiting, 1);
        __block _Atomic long got = -9; dispatch_semaphore_t done = dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{ atomic_store(&got, warm_pick(&next, 6)); dispatch_semaphore_signal(done); });
        // 原先睡 100 ms 再看「没领」、判让路累计 ≥ 90 ms：负载高时工人 100 ms 内还没走到领行，之后不让路直接领、让路 0 次而假红。
        //   现在等工人真正进入让路（生产只读计数 g_fu_yield_in = 1，兜底 30 秒）：此刻它没领就是在让路（确定，不靠时间窗）
        for (int i = 0; i < 3000 && atomic_load(&g_fu_yield_in) == 0 && atomic_load(&got) == -9; i++) usleep(10000);
        ck(atomic_load(&g_fu_yield_in) == 1 && atomic_load(&got) == -9, "④ 首遇在等：工人进入让路、没领新行");
        atomic_store(&g_fu_waiting, 0);
        ck(!dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC)) && atomic_load(&got) == 0, "④ 首遇等完：工人放行，领第 0 行");
        ck(atomic_load(&g_fu_yield_n) == 1 && atomic_load(&g_fu_yield_ns) > 0, "④ 计数：让路 1 次、累计 > 0");
    }
    printf(bad ? "✗ t_nvn_warmbump：%d 项不通\n" : "✓ t_nvn_warmbump：9 项全过\n", bad);
    return bad ? 1 : 0;
}
