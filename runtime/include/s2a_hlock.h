// 宿主阻塞原语（D-E2KY，12-27）：游戏线程走进宿主代码后要阻塞（宿主锁、条件变量、睡、等 GPU），一律经这里。
// Horizon 下线程在内核里阻塞一定让出核；我们的游戏线程进宿主调用时一路持核，持核卡在宿主锁上就把同核游戏线程全挡在核外。
//   停图现场（ib5 第 3 局帧 8136）：三个核的持有者都卡在同一把宿主读写锁上，其余游戏线程全在等核。
// 做法：先 try，拿到即走（无竞争零额外开销：11-21 每次进出宿主都放取核，CPU 95% → 231%，不能再走那条路）；
//   try 不中、真要阻塞了才调 s2a_core_hl_begin：只有持核的游戏线程、不在缺页信号处理里、惰性取核开着才放核，回游戏代码时（s2a_guest_return）再取。
//   宿主自己的线程（编码、上屏、编译）没有核账，直接阻塞。
// 图形层（graphics/nvn 苹果直连路径）不许直接调下面这些原语：tools/hlock_lint.py 门禁拦，确需原样调的行写「hl:raw <理由>」。
#ifndef S2A_HLOCK_H
#define S2A_HLOCK_H
#include <pthread.h>
#include <time.h>
#include <unistd.h>

// 慢路径在 runtime/src/thread.c（强定义）：要真阻塞了；放了核回 1，交给 s2a_core_hl_end 配对。
// 这里的弱缺省 = 不放核（按宿主线程算）：给只编图形层、不链线程层的地方用（单测直接 #include .inc、Python 驱动的编译，它们的线程都是宿主线程）。
//   宿主把 libnvn 静态链进同一个程序（graphics/build.mk：Mac s2arm-host / iOS），thread.c 的强定义盖过它；
//   t_thread ㊳b 在同样的静态链接里核过「游戏线程争用 → 放核 1」，弱缺省顶上去那项就红。thread.c 自己不包含本头
// 同一编译单元里已有强定义（thread.c 先定义了 S2A_HLOCK_STRONG，再被单编单元连同 t_thread.c 一起 #include：run_pause_wait_host 适配器）
//   就只声明：弱缺省和强定义同在一个单元是重定义编译错，不是链接时覆盖
// 等在哪类东西上（长帧行的等待拆账，graphics/nvn/gfx/nvn/hle_nvn.c）：慢路径按类记本线程真等了多久。
//   锁 / 条件变量 / 睡 / 等线程结束按原语自动归类；等 GPU、等编译、等上屏链这些语义类由调用点用 *_k 变体标。
//   计时在线程层强定义里（runtime/src/thread.c）：只在真要阻塞的慢路径上多读两次钟，try 就中的快路径不变
#include "s2a_hlw.h"   // 等待类 S2A_HLW_*（单列一个头：图形层非苹果构建不引本头，也要认这些类名）
#ifdef S2A_HLOCK_STRONG
int s2a_core_hl_begin(void);
int s2a_core_hl_begin_k(int kind);
void s2a_core_hl_end(int released);
void s2a_hl_wait_read(unsigned long long out[S2A_HLW_N]);
#else
__attribute__((weak)) int s2a_core_hl_begin(void) { return 0; }
__attribute__((weak)) int s2a_core_hl_begin_k(int kind) { (void)kind; return 0; }
__attribute__((weak)) void s2a_core_hl_end(int released) { (void)released; }
// 本线程至今按类累计的真等待纳秒（没链线程层：全 0）
__attribute__((weak)) void s2a_hl_wait_read(unsigned long long out[S2A_HLW_N]) { for (int i = 0; i < S2A_HLW_N; i++) out[i] = 0; }
#endif

static inline int hl_mutex_lock(pthread_mutex_t *m) {
    if (!pthread_mutex_trylock(m)) return 0;
    int r = s2a_core_hl_begin_k(S2A_HLW_LOCK); int e = pthread_mutex_lock(m); /* hl:raw 实现 */ s2a_core_hl_end(r); return e;
}
static inline int hl_rwlock_rdlock(pthread_rwlock_t *l) {
    if (!pthread_rwlock_tryrdlock(l)) return 0;
    int r = s2a_core_hl_begin_k(S2A_HLW_LOCK); int e = pthread_rwlock_rdlock(l); /* hl:raw 实现 */ s2a_core_hl_end(r); return e;
}
static inline int hl_rwlock_wrlock(pthread_rwlock_t *l) {
    if (!pthread_rwlock_trywrlock(l)) return 0;
    int r = s2a_core_hl_begin_k(S2A_HLW_LOCK); int e = pthread_rwlock_wrlock(l); /* hl:raw 实现 */ s2a_core_hl_end(r); return e;
}
static inline int hl_cond_wait_k(pthread_cond_t *c, pthread_mutex_t *m, int kind) {
    int r = s2a_core_hl_begin_k(kind); int e = pthread_cond_wait(c, m); /* hl:raw 实现 */ s2a_core_hl_end(r); return e;
}
static inline int hl_cond_wait(pthread_cond_t *c, pthread_mutex_t *m) { return hl_cond_wait_k(c, m, S2A_HLW_COND); }
static inline int hl_cond_timedwait_k(pthread_cond_t *c, pthread_mutex_t *m, const struct timespec *at, int kind) {
    int r = s2a_core_hl_begin_k(kind); int e = pthread_cond_timedwait(c, m, at); /* hl:raw 实现 */ s2a_core_hl_end(r); return e;
}
static inline int hl_cond_timedwait(pthread_cond_t *c, pthread_mutex_t *m, const struct timespec *at) { return hl_cond_timedwait_k(c, m, at, S2A_HLW_COND); }
static inline int hl_usleep_k(useconds_t us, int kind) {
    int r = s2a_core_hl_begin_k(kind); int e = usleep(us); /* hl:raw 实现 */ s2a_core_hl_end(r); return e;
}
static inline int hl_usleep(useconds_t us) {
    int r = s2a_core_hl_begin_k(S2A_HLW_SLEEP); int e = usleep(us); /* hl:raw 实现 */ s2a_core_hl_end(r); return e;
}
static inline int hl_nanosleep(const struct timespec *t, struct timespec *rem) {
    int r = s2a_core_hl_begin_k(S2A_HLW_SLEEP); int e = nanosleep(t, rem); /* hl:raw 实现 */ s2a_core_hl_end(r); return e;
}
static inline int hl_join(pthread_t t, void **ret) {
    int r = s2a_core_hl_begin_k(S2A_HLW_JOIN); int e = pthread_join(t, ret); /* hl:raw 实现 */ s2a_core_hl_end(r); return e;
}
#endif
