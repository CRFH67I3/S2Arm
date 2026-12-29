#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
# 门禁间接：android/tests/vk/run.sh 默认档按 standalone/*.sh 通配逐个跑
# 计算着色器「分支里的 barrier」改写（android/native/nvn/nvn_vk_barrier_uniform.h）的静态核对：手拼模块逐字比对
# mode1 提到选择头之前 / mode2 换 OpNop 的改写结果，不该改的原样，截断输入不炸；含撤回修复的负对照。
# 不建设备、不要着色器编译器。
set -euo pipefail
repo=$(cd "$(dirname "$0")/../../../.." && pwd)
[ -z "${1:-}" ] || exit 64
python3 "$repo/android/tests/barrier_uniform_test.py" --cc "${CC:-cc}"
