// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 宿主阻塞原语的等待类（长帧行的等待拆账，runtime/include/s2a_hlock.h 慢路径按类计时）。只有类名，不引任何头：
//   图形层非苹果构建（graphics/nvn/host/dm_hl.h 的 #else 分支）不走 s2a_hlock.h，调用点照样写类名
#pragma once
enum { S2A_HLW_LOCK, S2A_HLW_COND, S2A_HLW_SLEEP, S2A_HLW_JOIN, S2A_HLW_QUEUE, S2A_HLW_GPU, S2A_HLW_BUILD, S2A_HLW_SWAP, S2A_HLW_OTHER, S2A_HLW_N };
