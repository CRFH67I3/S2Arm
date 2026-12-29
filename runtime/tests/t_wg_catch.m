// t_wg_catch：帧间隔工作组系统调用外壳的 @try/@catch（ios/wg_objc.m，D-5EAP）。
//   对位——「修前」纯 C 裸调抛 ObjC 异常的系统接口 → 进程被信号中止（std::terminate → SIGABRT，同 D-5EAP 真机）；
//   「修后」外壳 @try/@catch 捕异常 → 记一行中文日志（含异常名与原因）、返回失败、进程存活降级。
//   期望手写、不跑被测实现即可算出：
//     child=bare    裸调抛异常桩、不捕              → 子进程被信号中止（WIFSIGNALED）
//     child=wrapped 经外壳 s2a_wg_make + 抛异常桩    → 子进程正常退出(0) 且输出含「抛异常」「Failed to create work interval」
//     主进程 null 桩（AudioWorkIntervalCreate 返回空）→ s2a_wg_make 返回 NULL（老降级路径）
//     主进程 真实（set NULL）                        → s2a_wg_make 返回非空；join / interval_start / finish / leave 不崩
//     主进程 guard 抛异常                            → s2a_wg_guard_run_for_test 返回 INT_MIN、进程存活
//     主进程 guard 正常返回 42                        → 返回 42
#import <Foundation/Foundation.h>
#include <os/workgroup.h>
#include <stdio.h>
#include <string.h>
#include <limits.h>
#include <unistd.h>
#include <sys/wait.h>

extern void *s2a_wg_make(const char *name);
extern int  s2a_wg_join(void *wg, void *tok);
extern void s2a_wg_leave(void *wg, void *tok);
extern int  s2a_wg_interval_start(void *wg, uint64_t start, uint64_t deadline);
extern int  s2a_wg_interval_finish(void *wg);
extern void s2a_wg_set_mk_for_test(void *fn);
extern int  s2a_wg_guard_run_for_test(int (^body)(void));

// 抛异常桩：模拟 iPhone18,1 / iOS 27.3 上 AudioWorkIntervalCreate 在系统库内部抛的那个异常
static os_workgroup_interval_t throw_mk(const char *n, os_clockid_t c, os_workgroup_attr_t a) {
    (void)n; (void)c; (void)a;
    @throw [NSException exceptionWithName:@"NSInternalInconsistencyException" reason:@"Failed to create work interval" userInfo:nil];
}
static os_workgroup_interval_t null_mk(const char *n, os_clockid_t c, os_workgroup_attr_t a) { (void)n; (void)c; (void)a; return NULL; }

int main(int argc, char **argv) {
    if (argc > 1 && !strcmp(argv[1], "bare")) {   // 修前：裸调、不捕 —— 异常穿纯 C 栈，进程被中止
        throw_mk("x", OS_CLOCK_MACH_ABSOLUTE_TIME, NULL);
        _exit(0);   // 到不了
    }
    if (argc > 1 && !strcmp(argv[1], "wrapped")) {   // 修后：经外壳 —— @try/@catch 捕住，返回 NULL，进程存活
        s2a_wg_set_mk_for_test((void *)throw_mk);
        os_workgroup_interval_t wg = s2a_wg_make("t");
        if (wg) { printf("✗ 抛异常时外壳仍返回了非空工作组\n"); _exit(1); }
        _exit(0);
    }

    int bad = 0;

    // 1) 对照：裸调抛异常的子进程应被信号中止（证明「不捕则崩」）
    pid_t pb = fork();
    if (!pb) { execl(argv[0], argv[0], "bare", (char *)NULL); _exit(3); }
    int stb = 0; waitpid(pb, &stb, 0);
    if (!WIFSIGNALED(stb)) { printf("✗ 裸调抛异常的子进程未被信号中止（st=%d）—— 对照不成立\n", stb); bad++; }

    // 2) 修后：经外壳的子进程应正常退出(0)，输出含日志（抛异常 + 原因）
    int fd[2]; if (pipe(fd)) return 2;
    pid_t pw = fork();
    if (!pw) { dup2(fd[1], 2); dup2(fd[1], 1); close(fd[0]); execl(argv[0], argv[0], "wrapped", (char *)NULL); _exit(3); }
    close(fd[1]);
    static char out[65536]; size_t n = 0; ssize_t r;
    while (n < sizeof out - 1 && (r = read(fd[0], out + n, sizeof out - 1 - n)) > 0) n += (size_t)r;
    out[n] = 0; int stw = 0; waitpid(pw, &stw, 0);
    if (!(WIFEXITED(stw) && WEXITSTATUS(stw) == 0)) { printf("✗ 经外壳仍崩 / 非 0 退出（st=%d）\n", stw); bad++; }
    if (!strstr(out, "抛异常")) { printf("✗ 没记下「抛异常」日志\n"); bad++; }
    if (!strstr(out, "Failed to create work interval")) { printf("✗ 日志里没有异常原因\n"); bad++; }

    // 3) null 桩：AudioWorkIntervalCreate 返回空的老降级路径
    s2a_wg_set_mk_for_test((void *)null_mk);
    if (s2a_wg_make("t") != NULL) { printf("✗ 返回空桩下 s2a_wg_make 应为 NULL\n"); bad++; }

    // 4) 真实路径（Mac 上 AudioToolbox 有 AudioWorkIntervalCreate）：建成功、join / interval / leave 不崩
    s2a_wg_set_mk_for_test(NULL);
    os_workgroup_interval_t wg = s2a_wg_make("t");
    if (!wg) { printf("✗ 真实 AudioWorkIntervalCreate 建工作组失败\n"); bad++; }
    else {
        os_workgroup_join_token_s tok;
        int jr = s2a_wg_join((os_workgroup_t)wg, &tok);       // 返回值不强求 0（不同机型调度策略异），只要不崩
        uint64_t now = 1000000, per = 16000000;
        (void)s2a_wg_interval_start(wg, now, now + per);
        (void)s2a_wg_interval_finish(wg);
        if (jr == 0) s2a_wg_leave((os_workgroup_t)wg, &tok);  // 只有真加入了才离开
    }

    // 5) 共用捕获层：抛异常 → INT_MIN 且存活；正常 → 透传返回值
    if (s2a_wg_guard_run_for_test(^{ @throw [NSException exceptionWithName:@"X" reason:@"y" userInfo:nil]; return 0; }) != INT_MIN) {
        printf("✗ guard 对抛异常未返回 INT_MIN\n"); bad++;
    }
    if (s2a_wg_guard_run_for_test(^{ return 42; }) != 42) { printf("✗ guard 对正常返回未透传\n"); bad++; }

    printf("%s t_wg_catch：%d 处不符\n", bad ? "✗" : "✓", bad);
    return bad ? 1 : 0;
}
