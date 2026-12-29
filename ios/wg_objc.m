// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 帧间隔工作组的系统调用外壳（D-5EAP，12-25）：AudioWorkIntervalCreate 与 os_workgroup_* 都是会抛 ObjC 异常的系统接口。
//   iPhone18,1 / iOS 27.3 上 AudioWorkIntervalCreate 在系统库内部抛 NSInternalInconsistencyException「Failed to create work interval」，
//   纯 C 的 thread.c 裸调、无 @try/@catch，异常穿过纯 C 栈 → std::terminate → SIGABRT（信号 6），玩到第 4 局途中整进程崩（非启动崩）。
//   这里把每个系统调用用 @try/@catch 包住：捕到异常记一行中文日志（带异常名与原因），按「这一步失败」降级（本局关功能、不重试），不再崩。
//   接口声明见 runtime/include/s2a_wg_objc.h（thread.c 弱引用）。本文件按 ios/*.m 通配自动进 IOS_SRCS。
#import <Foundation/Foundation.h>
#include "../runtime/src/native.h"
#include <os/workgroup.h>
#include <dlfcn.h>
#include <limits.h>

#define WG_EXC INT_MIN   // 共用捕获里「这一步抛了异常」的返回码，和系统返回的非 0 错误码区分开

typedef os_workgroup_interval_t (*s2a_wg_mk_t)(const char *, os_clockid_t, os_workgroup_attr_t);
static s2a_wg_mk_t g_mk_override;   // 单测注入：非空时替代真正的 AudioWorkIntervalCreate（注入抛异常桩 / 返回空桩 / 正常桩）
void s2a_wg_set_mk_for_test(void *fn) { g_mk_override = (s2a_wg_mk_t)fn; }

// 共用捕获：执行 body，捕到 ObjC 异常记一行中文日志（名 + 原因）返回 WG_EXC。五个系统调用都走这一层，
//   单测经 s2a_wg_guard_run_for_test 直接验证这一层对「抛异常」确实捕获 + 记日志 + 返回失败，不崩。
static int wg_guard(const char *what, int (^body)(void)) {
    @try {
        return body();
    } @catch (NSException *e) {
        LOG("【红】帧间隔工作组：%s 抛异常 %s：%s，本功能关", what, e.name.UTF8String ?: "?", e.reason.UTF8String ?: "（无原因）");
        return WG_EXC;
    }
}
int s2a_wg_guard_run_for_test(int (^body)(void)) { return wg_guard("单测", body); }

// 接口按不透明 void * 给（见 s2a_wg_objc.h：核心头不依赖 os/workgroup.h）；真身是 os_workgroup_interval_t / os_workgroup_join_token_t，这里转回。
void *s2a_wg_make(const char *name) {
    __block os_workgroup_interval_t wg = NULL;
    int rc = wg_guard("AudioWorkIntervalCreate", ^{
        s2a_wg_mk_t mk = g_mk_override;
        if (!mk) {
            void *h = dlopen("/System/Library/Frameworks/AudioToolbox.framework/AudioToolbox", RTLD_LAZY);
            mk = h ? (s2a_wg_mk_t)dlsym(h, "AudioWorkIntervalCreate") : NULL;
        }
        if (!mk) { LOG("【红】帧间隔工作组：AudioWorkIntervalCreate 找不到，本功能关"); return 0; }
        wg = mk(name, OS_CLOCK_MACH_ABSOLUTE_TIME, NULL);
        if (!wg) LOG("【红】帧间隔工作组：AudioWorkIntervalCreate 返回空，本功能关");
        return 0;
    });
    if (rc == WG_EXC) return NULL;   // 抛异常：wg_guard 已记红日志
    // os_workgroup_interval_t 是 ObjC 对象类型(OS_os_workgroup)：iOS 壳按 ARC 编，对象↔void* 互转必须显式 __bridge(不转移所有权，
    //   我们只借用句柄调系统函数，不碰引用计数)；单测按 MRC 编，__bridge 在非 ARC 下是 no-op，两种编法都过。join 令牌 tok 是 C struct 指针(os_workgroup_join_token_s*)、非 ObjC 对象，不桥接。
    return (__bridge void *)wg;
}

int s2a_wg_join(void *wg, void *tok) {
    return wg_guard("os_workgroup_join", ^{ return (int)os_workgroup_join((__bridge os_workgroup_t)wg, (os_workgroup_join_token_t)tok); });
}
void s2a_wg_leave(void *wg, void *tok) {
    wg_guard("os_workgroup_leave", ^{ os_workgroup_leave((__bridge os_workgroup_t)wg, (os_workgroup_join_token_t)tok); return 0; });
}
int s2a_wg_interval_start(void *wg, uint64_t start, uint64_t deadline) {
    return wg_guard("os_workgroup_interval_start", ^{ return (int)os_workgroup_interval_start((__bridge os_workgroup_interval_t)wg, start, deadline, NULL); });
}
int s2a_wg_interval_finish(void *wg) {
    return wg_guard("os_workgroup_interval_finish", ^{ return (int)os_workgroup_interval_finish((__bridge os_workgroup_interval_t)wg, NULL); });
}
