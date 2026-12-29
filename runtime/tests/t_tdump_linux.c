// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 全线程现场（Linux 版，runtime/src/tdump_linux.c：Linux 平台共用）单测。只能在 Linux 上跑（/proc/self/task、tgkill）；
//   x86_64 与 aarch64 都跑（产品是 aarch64，宿主门禁多是 x86_64）。期望值都不经被测代码算：线程名 / 函数名是本文件起的，线程数读 /proc。
//   ① 一条命名线程在已知函数里空转：现场里有它的名字，它的 pc 落在那个函数上（PC 采样的本义：在跑的线程停在哪个循环里）
//   ② 一条命名线程停在条件变量上：现场里有它的名字；取完照常能被唤醒、退出（采样信号不打坏它的等待）
//   ③ 空转线程取完照常往下跑（计数还在涨）
//   ④ 现场的线程数 = 取现场那一刻 /proc/self/task 的条数；有「本线程，发起现场」一行；有开头与结尾两行（tools/stall_classify.py 按它们切块）
//   ⑤ 负对照：一条线程屏蔽了采样信号 → 它那一行标「没应答」，整个现场 1 秒内取完，不挂死
//   ⑥ aarch64：采到的线程有寄存器行 x0 … x28
#ifndef _GNU_SOURCE
#define _GNU_SOURCE 1
#endif
#include "../src/native.h"
#include <dirent.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <sys/stat.h>
#include <time.h>
int s2a_dump_threads(const char *why);
int s2a_dump_threads_signal(void);   // 被测文件用的采样信号号（负对照线程要屏蔽它）
module_t *module_of(const void *p) { (void)p; return NULL; }   // 桩：单测没有游戏模块，地址全走宿主符号

static pthread_mutex_t mu = PTHREAD_MUTEX_INITIALIZER; static pthread_cond_t cv = PTHREAD_COND_INITIALIZER;
static atomic_int go, parked, spinning, masked_ready, after_park, stop_spin, stop_masked;
static atomic_ulong spins;
__attribute__((noinline)) void t_tdump_marker_wait(void) {
    pthread_mutex_lock(&mu); atomic_store(&parked, 1); while (!atomic_load(&go)) pthread_cond_wait(&cv, &mu); pthread_mutex_unlock(&mu);
    __asm__ volatile("" ::: "memory");
}
__attribute__((noinline)) void t_tdump_marker_spin(void) {
    atomic_store(&spinning, 1);
    while (!atomic_load_explicit(&stop_spin, memory_order_relaxed)) atomic_fetch_add_explicit(&spins, 1, memory_order_relaxed);
}
static void *park_body(void *a) { (void)a; pthread_setname_np(pthread_self(), "s2a-tdpark"); t_tdump_marker_wait(); atomic_store(&after_park, 1); return NULL; }
static void *spin_body(void *a) { (void)a; pthread_setname_np(pthread_self(), "s2a-tdspin"); t_tdump_marker_spin(); return NULL; }
static void *masked_body(void *a) {
    (void)a; pthread_setname_np(pthread_self(), "s2a-tdmask");
    sigset_t s; sigemptyset(&s); sigaddset(&s, s2a_dump_threads_signal()); pthread_sigmask(SIG_BLOCK, &s, NULL);
    atomic_store(&masked_ready, 1);
    while (!atomic_load(&stop_masked)) usleep(1000);
    return NULL;
}
static int task_count(void) { int n = 0; DIR *d = opendir("/proc/self/task"); struct dirent *e; while (d && (e = readdir(d))) if (e->d_name[0] != '.') n++; if (d) closedir(d); return n; }
static double now_s(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return (double)t.tv_sec + (double)t.tv_nsec / 1e9; }
// 找「线程 …「名字」…」那一行开始的块（到下一个「线程 」行或结尾）
static const char *thread_block(const char *buf, const char *name, char *out, size_t cap) {
    char needle[64]; snprintf(needle, sizeof needle, "「%s」", name);
    const char *p = strstr(buf, needle); if (!p) return NULL;
    while (p > buf && p[-1] != '\n') p--;
    const char *e = strstr(strchr(p, '\n') ? strchr(p, '\n') + 1 : p + strlen(p), "[现场] 线程 ");
    size_t n = e ? (size_t)(e - p) : strlen(p); if (n >= cap) n = cap - 1;
    memcpy(out, p, n); out[n] = 0; return out;
}
static int fails;
static void check(const char *what, int ok) { printf("%s %s\n", ok ? "✓" : "✗", what); fails += !ok; }
int main(void) {
    char dir[] = "/tmp/t_tdumplxXXXXXX"; if (!mkdtemp(dir)) return 1;
    char lp[256]; snprintf(lp, sizeof lp, "%s/host.log", dir); g_s2a_logfd = open(lp, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    pthread_t tp, ts, tm;
    pthread_create(&tp, NULL, park_body, NULL); pthread_create(&ts, NULL, spin_body, NULL); pthread_create(&tm, NULL, masked_body, NULL);
    while (!atomic_load(&parked) || !atomic_load(&spinning) || !atomic_load(&masked_ready)) usleep(1000);
    usleep(20000);
    const int want_n = task_count();
    const double t0 = now_s();
    const int n = s2a_dump_threads("单测");
    const double took = now_s() - t0;
    const unsigned long s0 = atomic_load(&spins); usleep(20000); const unsigned long s1 = atomic_load(&spins);
    pthread_mutex_lock(&mu); atomic_store(&go, 1); pthread_cond_broadcast(&cv); pthread_mutex_unlock(&mu);
    pthread_join(tp, NULL);
    atomic_store(&stop_spin, 1); pthread_join(ts, NULL); atomic_store(&stop_masked, 1); pthread_join(tm, NULL);
    FILE *f = fopen(lp, "r"); static char buf[1 << 20]; size_t len = f ? fread(buf, 1, sizeof buf - 1, f) : 0; if (f) fclose(f); buf[len] = 0;
    static char blk[16384];
    check("④ 返回的线程数 = 取现场时 /proc/self/task 的条数", n == want_n);
    check("④ 开头一行「===== 全线程现场：单测（N 条线程」", strstr(buf, "===== 全线程现场：单测（") != NULL);
    check("④ 结尾一行「===== 现场完 =====」", strstr(buf, "===== 现场完 =====") != NULL);
    check("④ 有「本线程，发起现场」一行", strstr(buf, "本线程，发起现场") != NULL);
    const char *sb = thread_block(buf, "s2a-tdspin", blk, sizeof blk);
    check("① 现场里有空转线程「s2a-tdspin」", sb != NULL);
    check("① 空转线程的 pc 落在 t_tdump_marker_spin", sb && strstr(sb, "pc t_tdump_marker_spin+") != NULL);
#if defined(__aarch64__)
    check("⑥ 空转线程有寄存器行 x0 与 x28", sb && strstr(sb, "    x0 ") && strstr(sb, "    x28 "));
#endif
    const char *pb = thread_block(buf, "s2a-tdpark", blk, sizeof blk);
    check("② 现场里有停住线程「s2a-tdpark」", pb != NULL);
    check("② 停住线程取完照常被唤醒、退出", atomic_load(&after_park) == 1);
    check("③ 空转线程取完还在跑（20 毫秒里计数在涨）", s1 > s0);
    const char *mb = thread_block(buf, "s2a-tdmask", blk, sizeof blk);
    check("⑤ 屏蔽采样信号的线程那一行标「没应答」", mb && strstr(mb, "没应答") != NULL);
    check("⑤ 整个现场 1 秒内取完（没卡在不应答的线程上）", took < 1.0);
    printf("（读数：线程 %d 条，取现场 %.0f 毫秒）\n", n, took * 1000);
    if (fails) { printf("—— host.log ——\n%s\n", buf); printf("t_tdump_linux：%d 项不通\n", fails); return 1; }
    printf("t_tdump_linux：全通\n");
    return 0;
}
