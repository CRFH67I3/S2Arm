// 原生层内部组合接口，不属于托管 s2a_native ABI。
#pragma once
#include <stdint.h>
#include <stdatomic.h>
struct s2a_guest_main_args {
    uint64_t stack_top;
    int argc;
    char **argv;
#if defined(__APPLE__) && (!defined(__ANDROID__) && !defined(__OHOS__))
    _Atomic int entered;
#endif
};
// 任天堂 SDK 起局顺序（nn::init::Start）要的 7 个入口，按调用先后。起局层（guest_main.c）、Android 起局预检（runtime.c）、
//   图形选择前的非 SDK 程序判定（guest_gl.c）共用这一份。七个都没有 = 程序不是用官方 SDK 编的（自制工具链，#2998 / #3631）：
//   起局层照 Horizon 装载 NSO 的约定从 main 模块入口起（x0 = 0、x1 = 主线程句柄），程序自带的启动代码自己初始化。
enum { S2A_SDK_ENTRY_COUNT = 7 };
static inline const char *s2a_sdk_entry(int i) {
    static const char *const names[S2A_SDK_ENTRY_COUNT] = {"_init_libc0", "nnosInitialize", "_init_libc1",
        "nninitInitializeSdkModule", "nninitStartup", "_init_libc2", "nnMain"};
    return i >= 0 && i < S2A_SDK_ENTRY_COUNT ? names[i] : 0;
}
// 在独立宿主 pthread 上运行。args / argv 由调用方保有到线程退出。
// 使用真实 thread / xstack / det 实现与共享 SDK 初始化顺序。
void *s2a_guest_main(void *args);
