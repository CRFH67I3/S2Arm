// 图形层的宿主阻塞原语（D-E2KY，12-27）：游戏线程在宿主锁 / 条件变量 / 睡眠 / 等 GPU 上真阻塞时放核（机制见 runtime/include/s2a_hlock.h）。
//   苹果直连路径（graphics/nvn/gfx/nvn、graphics/nvn/host、graphics/nvn 本层）不许直接调原语，tools/hlock_lint.py 门禁拦。
// 苹果构建：hl_* 就是 s2a_hlock.h 的那组（try 不中、持核游戏线程才放核）。
// 其余构建（非苹果的直连核心、Linux 单测也编这里的几个文件，头文件路径里不一定有 runtime/include）：
//   惰性取核在那边缺省关，s2a_core_hl_begin 一律不放核——hl_* 直接等于原语，行为与苹果关惰性取核时相同。
//   那边要开惰性取核（S2A_LAZY_CORE=1）跑每核一条之前，先把下面的 #else 改成同样走 s2a_hlock.h。
#ifndef DM_HL_H
#define DM_HL_H
#if defined(__APPLE__)
#include "../../../runtime/include/s2a_hlock.h"
#include <dispatch/dispatch.h>
#include <mach/mach_time.h>
#include <os/lock.h>
// 苹果专有原语（os_unfair_lock / mach_wait_until / dispatch）的 hl_*：共用头 s2a_hlock.h 不含苹果头（分层 R-02），放在这层
static inline void hl_unfair_lock(os_unfair_lock_t l) {
    if (os_unfair_lock_trylock(l)) return;
    int r = s2a_core_hl_begin_k(S2A_HLW_LOCK); os_unfair_lock_lock(l); /* hl:raw 实现 */ s2a_core_hl_end(r);
}
// pthread_cond_timedwait_relative_np 是达尔文扩展：<pthread.h> 只在不限定 POSIX 时（或 _DARWIN_C_SOURCE / C++）声明它，条件照抄 SDK。
//   安卓单测在 Mac 上按 -D_POSIX_C_SOURCE=200809L -std=c11 -Werror 编（android/tests/nvk_*_test.py），包装无条件写时隐式声明报错（12-28 main 红）。
//   用到它的 mono_wait.h / pso_archive.h 只在苹果直连构建（不限定 POSIX）里编
#if (!defined(_POSIX_C_SOURCE) && !defined(_XOPEN_SOURCE)) || defined(_DARWIN_C_SOURCE) || defined(__cplusplus)
static inline int hl_cond_timedwait_relative_np(pthread_cond_t *c, pthread_mutex_t *m, const struct timespec *rel) {
    int r = s2a_core_hl_begin(); int e = pthread_cond_timedwait_relative_np(c, m, rel); /* hl:raw 实现 */ s2a_core_hl_end(r); return e;
}
// 带等待类的版本（长帧等待拆账）。上面那个不改：出包翻译路径（graphics/metal 经 mono_wait.h）编进它，
//   它的代码一变，着色器阶段键的翻译代码分量（graphics/tools/shbake/xc_key.sh，翻译路径二进制哈希）就变、九款重翻；直连路径要分类的点走这个
static inline int hl_cond_timedwait_relative_k(pthread_cond_t *c, pthread_mutex_t *m, const struct timespec *rel, int kind) {
    int r = s2a_core_hl_begin_k(kind); int e = pthread_cond_timedwait_relative_np(c, m, rel); /* hl:raw 实现 */ s2a_core_hl_end(r); return e;
}
#endif
static inline kern_return_t hl_mach_wait_until(uint64_t deadline) {
    int r = s2a_core_hl_begin_k(S2A_HLW_SLEEP); kern_return_t e = mach_wait_until(deadline); /* hl:raw 实现 */ s2a_core_hl_end(r); return e;
}
static inline long hl_sem_wait(dispatch_semaphore_t s, dispatch_time_t t) {
    long e0 = dispatch_semaphore_wait(s, DISPATCH_TIME_NOW); /* hl:raw 不等 */
    if (!e0 || t == DISPATCH_TIME_NOW) return e0;
    int r = s2a_core_hl_begin_k(S2A_HLW_QUEUE); long e = dispatch_semaphore_wait(s, t); /* hl:raw 实现 */ s2a_core_hl_end(r); return e;
}
static inline long hl_group_wait(dispatch_group_t g, dispatch_time_t t) {
    if (t == DISPATCH_TIME_NOW) return dispatch_group_wait(g, t); /* hl:raw 不等 */
    int r = s2a_core_hl_begin_k(S2A_HLW_QUEUE); long e = dispatch_group_wait(g, t); /* hl:raw 实现 */ s2a_core_hl_end(r); return e;
}
static inline void hl_dispatch_sync(dispatch_queue_t q, dispatch_block_t b) {
    int r = s2a_core_hl_begin_k(S2A_HLW_QUEUE); dispatch_sync(q, b); /* hl:raw 实现 */ s2a_core_hl_end(r);
}
#if defined(__OBJC__)
#import <Metal/Metal.h>
// 等命令缓冲跑完（GPU 往返，常见几毫秒、慢时上百毫秒）：总要等，不先 try
static inline void hl_cb_wait(id<MTLCommandBuffer> cb) {
    int r = s2a_core_hl_begin_k(S2A_HLW_GPU); [cb waitUntilCompleted]; /* hl:raw 实现 */ s2a_core_hl_end(r);
}
#endif
#else
#include <pthread.h>
#include <time.h>
#include <unistd.h>
#include "../../../runtime/include/s2a_hlw.h"   // 等待类名（调用点带类，这边不计时）
#define hl_mutex_lock pthread_mutex_lock
#define hl_rwlock_rdlock pthread_rwlock_rdlock
#define hl_rwlock_wrlock pthread_rwlock_wrlock
#define hl_cond_wait pthread_cond_wait
#define hl_cond_timedwait pthread_cond_timedwait
#define hl_cond_wait_k(c, m, k) pthread_cond_wait(c, m)   // hl:raw 非苹果不放核，带类版本直通原语
#define hl_cond_timedwait_k(c, m, at, k) pthread_cond_timedwait(c, m, at)   // hl:raw 非苹果不放核，带类版本直通原语
#define hl_usleep_k(us, k) usleep(us)   // hl:raw 非苹果不放核，带类版本直通原语
#define hl_usleep usleep
#define hl_nanosleep nanosleep
#define hl_join pthread_join
#define hl_mach_wait_until mach_wait_until   // 安卓兼容层 compat/mach/mach.h 的 mach_wait_until（clock_nanosleep）
#endif
#endif
