// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 手机出包的后台继续（BGContinuedProcessingTask，iOS 26+）拿没拿到，以及出包页要不要提示「请别切走」。
//   标识按运行时的包名拼（<包名>.onphonepack.<随机>），Info.plist 的 BGTaskSchedulerPermittedIdentifiers 由装机工具按最终包名写。
//   套壳运行（外壳自己的包名，权限声明在外壳手里，我们改不了）、第三方签名改了包名没改声明、系统低于 iOS 26：系统不给后台继续，
//   出包退回前台继续，界面说清「出包期间请别切走」，不拦。纯逻辑，单测 tests/onphone_bg_note_test.py 直接编译本头
#pragma once
#include "onphone_pack.h"

enum { S2A_OPP_BG_UNKNOWN = 0, S2A_OPP_BG_OK = 1, S2A_OPP_BG_REFUSED = -1 };

// 后台继续被拒、而出包还没结束（出包中 / 正在暂停 / 暂停中 / 上次没跑完等继续）→ 1 = 出包页加「请别切走」
static inline int s2a_opp_bg_stay_note(int bg, int state) {
    if (bg != S2A_OPP_BG_REFUSED) return 0;
    return state == S2A_OPP_RUNNING || state == S2A_OPP_PAUSING || state == S2A_OPP_PAUSED || state == S2A_OPP_SAVED;
}
