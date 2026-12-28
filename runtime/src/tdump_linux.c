// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 全线程现场（Linux 平台共用一份；苹果是 tdump.c 的 Mach 挂起版）：本进程每条线程的名字、内核状态、优先级、用户态时间、
//   pc / lr / 帧指针回溯（游戏地址写「模块+偏移（导出名）」，宿主写「符号+偏移（库+库内偏移）」）、aarch64 的 x0–x28。行格式同 tdump.c
//   （行首「[现场] 」，开头「===== 全线程现场：…（N 条线程）=====」、结尾「===== 现场完 =====」），tools/stall_classify.py 不用另认一种。
// 做法：PC 采样。Linux 没有「挂起别的线程再读它的寄存器」的进程内接口，逐条线程发一个专用实时信号（tgkill），处理函数里只把
//   信号上下文的寄存器与沿帧指针走出来的返回地址抄进一张静态表、置一个序号；发起线程等序号到了（每条至多 TD_WAIT_MS）再处理下一条。
//   处理函数里不加锁、不分配、不打日志；读帧指针链用「往管道写 16 字节」的办法（坏地址只返回 EFAULT，不会崩，同 plat_nvn.c prof_peek16）。
//   全部采完才符号化（dladdr）与写日志。没应答的（屏蔽了信号 / 在内核里不可中断等待 / 已退出）照写一行「没应答」，不等第二次。
// 与苹果版的差别：不是同一瞬间的全体快照，是逐条线程依次采（每条一个瞬间）。卡死的线程状态不变，采到哪一刻都一样；
//   在跑的线程采到的就是它此刻所在的循环——停帧要找的正是这个（12-12 一次停帧：线程表三条「在跑」线程看不出在哪空转）。
// 信号：SIGRTMAX − 2（全仓没有别处用：SIGURG 时钟抢占、SIGUSR2 确定性看门狗、SIGPROF 剖析、SIGRTMIN 起几个归 libc / ART）。
//   第一次取现场时才装处理函数；该信号已被别人装了处理函数就不抢，整份现场只打一行说明。装时带 SA_ONSTACK：游戏线程只放行带它的信号
//   （android/native/guest_signal.c s2a_android_guest_sigmask），帧落在备用信号栈上、不压游戏栈。SA_RESTART：被打断的可重启系统调用照常继续。
// 调用方：出图停住看门（ap_host.c，按 dlsym 取 s2a_dump_threads）、崩溃处理。
// 只在 Linux 编（安卓、Linux 宿主）：苹果有自己的 tdump.c；runtime/src/*.c 被多处按通配整编（上屏驻留 / 限帧单测等），这里自守，不靠各处名单排除。
#if defined(__linux__)
#ifndef _GNU_SOURCE
#define _GNU_SOURCE 1
#endif
#include "native.h"
#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <sys/syscall.h>
#include <time.h>
#include <ucontext.h>
#include <unistd.h>

enum { TD_MAX = 512, TD_FR = 32, TD_WAIT_MS = 50 };
#define TD_STACK_SPAN ((uint64_t)8 << 20)   // 帧指针只在 sp 往上 8 MiB 内走（栈内），出界即停

typedef struct {
    pid_t tid; int self, answered; char state; int prio; double utime; char name[32], wchan[48];
    uint64_t pc, lr, sp, fp; uint64_t fr[TD_FR]; int nfr; uint64_t x[29]; int nx;
} td_ent;
static td_ent g_td[TD_MAX];
static _Atomic pid_t g_want;          // 正在采的线程（处理函数只认它）
static _Atomic uint32_t g_seq, g_got; // 发起方每发一次 +1；处理函数抄完把 g_got 置成同一个值
static td_ent *_Atomic g_slot;        // 这一次抄进哪一格
static int g_pipe[2] = {-1, -1};
static int g_sig;

int s2a_dump_threads_signal(void) { return SIGRTMAX - 2; }

static int peek16(uint64_t a, uint64_t out[2]) {   // 信号安全地读 a 处 16 字节：坏地址 write 返回 EFAULT
    if ((a & 7) || a < 0x10000) return 0;
    if (write(g_pipe[1], (const void *)(uintptr_t)a, 16) != 16) return 0;
    return read(g_pipe[0], out, 16) == 16;
}
static void on_sample(int sig, siginfo_t *si, void *ctx) {
    (void)sig; (void)si;
    const int se = errno;
    td_ent *e = atomic_load_explicit(&g_slot, memory_order_acquire);
    const uint32_t seq = atomic_load_explicit(&g_seq, memory_order_acquire);
    if (!e || (pid_t)syscall(SYS_gettid) != atomic_load_explicit(&g_want, memory_order_acquire)) { errno = se; return; }   // 迟到的 / 不是叫我
    const ucontext_t *uc = ctx;
#if defined(__aarch64__)
    e->pc = uc->uc_mcontext.pc; e->sp = uc->uc_mcontext.sp; e->lr = uc->uc_mcontext.regs[30]; e->fp = uc->uc_mcontext.regs[29];
    for (int i = 0; i < 29; i++) e->x[i] = uc->uc_mcontext.regs[i];
    e->nx = 29;
#elif defined(__x86_64__)
    e->pc = (uint64_t)uc->uc_mcontext.gregs[REG_RIP]; e->sp = (uint64_t)uc->uc_mcontext.gregs[REG_RSP]; e->lr = 0; e->fp = (uint64_t)uc->uc_mcontext.gregs[REG_RBP];
    e->nx = 0;
#else
    e->pc = e->sp = e->lr = e->fp = 0; e->nx = 0;
#endif
    e->nfr = 0;
    uint64_t fp = e->fp, fr[2];
    while (e->nfr < TD_FR && fp >= e->sp && fp - e->sp < TD_STACK_SPAN && peek16(fp, fr)) {
        if (!fr[1]) break;
        e->fr[e->nfr++] = fr[1] & 0x0000007fffffffffull;   // 去掉指针认证位
        if (fr[0] <= fp) break;
        fp = fr[0];
    }
    e->answered = 1;
    atomic_store_explicit(&g_got, seq, memory_order_release);
    errno = se;
}
// 装处理函数（第一次取现场时）。0 = 可用；否则原因写进 why
static int install(char *why, size_t n) {
    if (g_sig) return 0;
    const int sig = s2a_dump_threads_signal();
    struct sigaction cur;
    if (sigaction(sig, NULL, &cur)) { snprintf(why, n, "读信号 %d 的处理函数失败 errno=%d", sig, errno); return -1; }
    if ((cur.sa_flags & SA_SIGINFO) ? cur.sa_sigaction != NULL : (cur.sa_handler != SIG_DFL && cur.sa_handler != SIG_IGN)) {
        snprintf(why, n, "信号 %d 已有别的处理函数，不抢", sig); return -1; }
    if (pipe(g_pipe)) { snprintf(why, n, "建管道失败 errno=%d", errno); return -1; }
    for (int k = 0; k < 2; k++) { (void)fcntl(g_pipe[k], F_SETFL, O_NONBLOCK); (void)fcntl(g_pipe[k], F_SETFD, FD_CLOEXEC); }
    struct sigaction sa; memset(&sa, 0, sizeof sa);
    sa.sa_sigaction = on_sample; sa.sa_flags = SA_SIGINFO | SA_ONSTACK | SA_RESTART; sigemptyset(&sa.sa_mask);
    if (sigaction(sig, &sa, NULL)) { snprintf(why, n, "装信号 %d 失败 errno=%d", sig, errno); close(g_pipe[0]); close(g_pipe[1]); g_pipe[0] = g_pipe[1] = -1; return -1; }
    g_sig = sig;
    return 0;
}
static void read_proc(td_ent *e) {   // /proc/self/task/<tid>/{comm,stat,wchan}：名字、状态、优先级、用户态时间、内核里在等什么
    char p[96], b[1024]; int fd; ssize_t r;
    snprintf(p, sizeof p, "/proc/self/task/%d/comm", (int)e->tid);
    if ((fd = open(p, O_RDONLY | O_CLOEXEC)) >= 0) { r = read(fd, e->name, sizeof e->name - 1); close(fd); if (r > 0) { e->name[r] = 0; char *nl = strchr(e->name, '\n'); if (nl) *nl = 0; } }
    snprintf(p, sizeof p, "/proc/self/task/%d/stat", (int)e->tid);
    e->state = '?'; e->prio = -1;
    if ((fd = open(p, O_RDONLY | O_CLOEXEC)) >= 0) {
        r = read(fd, b, sizeof b - 1); close(fd);
        if (r > 0) { b[r] = 0; const char *q = strrchr(b, ')');   // 名字里可能有空格和括号：从最后一个 ')' 往后数
            if (q && q[1] == ' ') { e->state = q[2]; unsigned long ut = 0; long pr = 0;
                if (sscanf(q + 2, "%*c %*d %*d %*d %*d %*d %*u %*u %*u %*u %*u %lu %*u %*d %*d %ld", &ut, &pr) == 2) { e->utime = (double)ut / (double)sysconf(_SC_CLK_TCK); e->prio = (int)pr; } } }
    }
    snprintf(p, sizeof p, "/proc/self/task/%d/wchan", (int)e->tid);
    if ((fd = open(p, O_RDONLY | O_CLOEXEC)) >= 0) { r = read(fd, e->wchan, sizeof e->wchan - 1); close(fd); e->wchan[r > 0 ? r : 0] = 0; if (!strcmp(e->wchan, "0")) e->wchan[0] = 0; }
}
static void where(uint64_t a, char *b, size_t n) {
    if (s2a_guest_where(a, b, n)) return;   // 游戏模块：带导出名
    Dl_info di;
    if (dladdr((void *)(uintptr_t)a, &di) && di.dli_fname) {
        const char *lib = strrchr(di.dli_fname, '/') ? strrchr(di.dli_fname, '/') + 1 : di.dli_fname;
        const uint64_t off = a - (uint64_t)(uintptr_t)di.dli_fbase;
        if (di.dli_sname) snprintf(b, n, "%s+%#llx（%s+%#llx）", di.dli_sname, (unsigned long long)(a - (uint64_t)(uintptr_t)di.dli_saddr), lib, (unsigned long long)off);
        else snprintf(b, n, "?+0（%s+%#llx）", lib, (unsigned long long)off);
        return;
    }
    snprintf(b, n, "%#llx", (unsigned long long)a);
}
static void out(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
static void out(const char *fmt, ...) {
    char b[512]; va_list ap; va_start(ap, fmt); vsnprintf(b, sizeof b, fmt, ap); va_end(ap);
    s2a_log_line("[现场] %s", b);
}
static const char *state_name(char s) {
    switch (s) { case 'R': return "在跑"; case 'S': return "等待"; case 'D': return "不可中断等待"; case 'T': case 't': return "停"; case 'Z': case 'X': return "终止"; default: return "?"; }
}
int s2a_dump_threads(const char *why) {
    static pthread_mutex_t mu = PTHREAD_MUTEX_INITIALIZER;
    pthread_mutex_lock(&mu);
    char err[128] = "";
    const int can = !install(err, sizeof err);
    const pid_t self = (pid_t)syscall(SYS_gettid), pid = getpid();
    int n = 0;
    DIR *d = opendir("/proc/self/task"); struct dirent *de;
    while (d && (de = readdir(d))) { if (de->d_name[0] == '.') continue; if (n < TD_MAX) { memset(&g_td[n], 0, sizeof g_td[n]); g_td[n].tid = (pid_t)atoi(de->d_name); g_td[n].self = g_td[n].tid == self; } n++; }
    if (d) closedir(d);
    const int m = n < TD_MAX ? n : TD_MAX;
    out("===== 全线程现场：%s（%d 条线程，PC 采样%s%s）=====", why ? why : "", n, can ? "" : "不可用：", can ? "" : err);
    if (n > m) out("线程 %d 条，只记前 %d 条", n, m);
    // 逐条采：先采、再读 /proc（采完马上读，状态与采到的那一刻挨得最近）；全部采完才符号化、写日志
    for (int i = 0; i < m; i++) {
        td_ent *e = &g_td[i];
        if (!e->self && can) {
            const uint32_t seq = atomic_fetch_add_explicit(&g_seq, 1, memory_order_acq_rel) + 1;
            atomic_store_explicit(&g_slot, e, memory_order_release);
            atomic_store_explicit(&g_want, e->tid, memory_order_release);
            if (!syscall(SYS_tgkill, pid, e->tid, g_sig))
                for (int w = 0; w < TD_WAIT_MS && atomic_load_explicit(&g_got, memory_order_acquire) != seq; w++) { struct timespec ts = {0, 1000000}; nanosleep(&ts, NULL); }
            atomic_store_explicit(&g_want, 0, memory_order_release);
            atomic_store_explicit(&g_slot, NULL, memory_order_release);
            if (atomic_load_explicit(&g_got, memory_order_acquire) != seq) e->answered = 0;   // 迟到的那份不算（处理函数已认不出它）
        }
        read_proc(e);
    }
    for (int i = 0; i < m; i++) {
        td_ent *e = &g_td[i]; char b[256];
        out("线程 %d/%d tid %d「%s」%s 优先级 %d QoS - 用户态 %.2f s%s%s%s", i + 1, n, (int)e->tid, e->name[0] ? e->name : "无名", state_name(e->state), e->prio, e->utime,
            e->wchan[0] ? "，内核里在 " : "", e->wchan, e->self ? "（本线程，发起现场）" : "");
        if (e->self) {
            where((uint64_t)(uintptr_t)__builtin_return_address(0), b, sizeof b); out("    lr %s", b);
            continue;
        }
        if (!can) continue;
        if (!e->answered) { out("    没应答：%d 毫秒内没收到采样（屏蔽了信号 / 在内核里不可中断等待 / 已退出）", TD_WAIT_MS); continue; }
        where(e->pc, b, sizeof b); out("    pc %s", b);
        if (e->lr) { where(e->lr & 0x0000007fffffffffull, b, sizeof b); out("    lr %s", b); }
        for (int k = 0; k < e->nfr; k++) { where(e->fr[k], b, sizeof b); out("    #%d %s", k, b); }
        for (int r = 0; r < e->nx; r += 4)
            out("    x%-2d %016llx %016llx %016llx %016llx", r, (unsigned long long)e->x[r], r + 1 < e->nx ? (unsigned long long)e->x[r + 1] : 0ull,
                r + 2 < e->nx ? (unsigned long long)e->x[r + 2] : 0ull, r + 3 < e->nx ? (unsigned long long)e->x[r + 3] : 0ull);
    }
    out("===== 现场完 =====");
    pthread_mutex_unlock(&mu);
    return n;
}
#endif   // __linux__
