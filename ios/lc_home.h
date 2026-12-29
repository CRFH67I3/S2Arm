// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 本 App 的「文稿」在「文件」App 里的哪里（#3514，ios/files_where.h s2a_files_where 用；runtime/tests/t_lc_home.c 测）。纯 C、不依赖 Foundation。
//   装进 LiveContainer 后，LiveContainer 起本 App 前把家目录（HOME）改到它自己的文件夹里（LiveContainer 源码 LiveContainer/LCBootstrap.m）：
//     私有 App：<LC_HOME_PATH>/Documents/Data/Application/<数据文件夹>   —— 「文件」App 里在 LiveContainer 的文稿下，App 菜单里有「打开数据文件夹」
//     共享 App：<LiveContainer 的 App Group>/…/Data/Application/<数据文件夹> —— 「文件」App 看不到；App 设置里「转换为私有App」后同上
//     其余（自选文件夹、SideStore 特例）：家目录是别处
//   LC_HOME_PATH 是 LiveContainer 自己原来的家目录（同一文件 setenv）。屏上提示原先一律写「我的 iPhone → App 名」，在 LiveContainer 里指错地方
#pragma once
#include <string.h>
enum { S2A_LC_NONE = 0, S2A_LC_PRIVATE = 1, S2A_LC_SHARED = 2, S2A_LC_OTHER = 3 };
// home = 本进程家目录；lc_home = 环境变量 LC_HOME_PATH（没设传 NULL）。路径末尾的「/」不影响判断
static inline int s2a_lc_home_kind(const char *home, const char *lc_home) {
    if (!lc_home || !*lc_home || !home || !*home) return S2A_LC_NONE;
    size_t ln = strlen(lc_home), hn = strlen(home);
    while (ln > 1 && lc_home[ln - 1] == '/') ln--;
    while (hn > 1 && home[hn - 1] == '/') hn--;
    static const char mid[] = "/Data/Application/", doc[] = "/Documents";
    const size_t mn = sizeof mid - 1, dn = sizeof doc - 1;
    // 数据文件夹 = 家目录最后一段：非空、不再含「/」
    const char *last = NULL;
    for (size_t i = 0; i + mn <= hn; i++) if (!memcmp(home + i, mid, mn)) last = home + i + mn;
    if (!last || last >= home + hn || memchr(last, '/', (size_t)(home + hn - last))) return S2A_LC_OTHER;
    size_t pre = (size_t)(last - mn - home);   // 「/Data/Application/」前面那段
    if (pre == ln + dn && !memcmp(home, lc_home, ln) && !memcmp(home + ln, doc, dn)) return S2A_LC_PRIVATE;
    return S2A_LC_SHARED;
}
