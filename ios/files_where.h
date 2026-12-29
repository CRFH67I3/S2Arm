// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 「文件」App 里本 App 的数据在哪（#3514）：玩家用 LiveContainer 装 S2Arm 时，「文件」App →「我的 iPhone」下没有本 App 的文件夹，
//   数据在 LiveContainer 给它的数据文件夹里（私有 App：LiveContainer 自己的 Documents/Data/Application/<文件夹>；共享 App：App 组容器，「文件」App 里看不到）。
//   判在哪种装法：lc_home.h s2a_lc_home_kind（HOME 对 LC_HOME_PATH，单测 runtime/tests/t_lc_home.c）。
//   头文件内联：下游 D2R 构建（pack/downstream/d2r/build.py）只编 ios/d2r 几个源文件、不链 notice.m，也要用。
//   本文件在 tests/ios_l10n_test.py 的 SRCS 里（S2AL 键在这里用到）
#pragma once
#import <Foundation/Foundation.h>
#include <stdlib.h>
#include "lc_home.h"
#include "s2a_l10n.h"

// 一句「去哪找」的路径说法，接在「打开 …」「放进 … 里的」之后；app = 本 App 显示名（LiveContainer 列表里显示的也是它）
static inline NSString *s2a_files_where(NSString *app) {
    const char *home = getenv("HOME");
    switch (s2a_lc_home_kind(home && *home ? home : NSHomeDirectory().fileSystemRepresentation, getenv("LC_HOME_PATH"))) {
    case S2A_LC_PRIVATE: return [NSString stringWithFormat:S2AL(@"files.where.lc"), app];
    case S2A_LC_SHARED: return [NSString stringWithFormat:S2AL(@"files.where.lcShared"), app];
    case S2A_LC_OTHER: return [NSString stringWithFormat:S2AL(@"files.where.lcOther"), app];
    default: return [NSString stringWithFormat:S2AL(@"files.where"), app];
    }
}
// Mac 访达「文件」里列出的 App 名：LiveContainer 里跑时那里只有 LiveContainer
static inline NSString *s2a_finder_app(NSString *app) {
    const char *home = getenv("HOME");
    return s2a_lc_home_kind(home && *home ? home : NSHomeDirectory().fileSystemRepresentation, getenv("LC_HOME_PATH")) == S2A_LC_NONE ? app : @"LiveContainer";
}
