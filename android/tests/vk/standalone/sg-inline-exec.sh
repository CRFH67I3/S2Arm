#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
# 门禁间接：android/tests/vk/run.sh 默认档按 standalone/*.sh 通配逐个跑，可单跑 --sg-inline-exec。
# 子组内联（android/native/nvn/nvn_vk_sg_inline.h）执行等价：sg_inline_test.py 编出的计算用例（单块 / 多块 / 多返回包循环 /
# 嵌套 void 子程序 / 精确修饰），改写前后在 lavapipe 上各派发一次，存储缓冲逐字节相同且确有写入；另一支模块作负对照必须不同。
# 真实驱动（lavapipe）+ validation 层。
set -euo pipefail
repo=$(cd "$(dirname "$0")/../../../.." && pwd)
out="$repo/build/vk-sg-inline-exec"
mkdir -p "$out"
: "${S2A_LAVAPIPE_ICD:?lavapipe required}"
: "${S2A_VK_LAYER_DIR:?validation required}"
[ -f "$repo/build/c883-ndk/vulkan/vulkan_core.h" ] || { echo 'NDK 29 headers missing' >&2; exit 2; }
args=(--cc "${CC:-cc}" --keep "$out/spv")
if [ -n "${GLSLC:-}" ] && [ -x "$GLSLC" ]; then args+=(--shader-tools "$(dirname "$GLSLC")"); fi
python3 "$repo/android/tests/sg_inline_test.py" "${args[@]}" > "$out/static.log"
cases=(cs_shuffle_x2 cs_shuffle_x200 cs_two_helpers cs_branchy_helper cs_extinst_helper cs_void_sub_nested cs_precise_helper cs_if_helper)
cc -D_POSIX_C_SOURCE=200809L -std=c11 -O1 -g -Wall -Wextra -Werror -I "$repo/android/tests/vkhost" -I "$repo/build/c883-ndk" \
    -I "$repo/android/tests/vk" "$repo/android/tests/vk/t_sg_inline_exec.c" -lvulkan -lm -o "$out/test"
export VK_ICD_FILENAMES="$S2A_LAVAPIPE_ICD" VK_LAYER_PATH="$S2A_VK_LAYER_DIR" VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation
. "$repo/android/tests/vk/profile_env.sh"
log="$out/run.log"
set +e
timeout 120 "$out/test" "$out/spv" cs_extinst_helper "${cases[@]}" > "$log" 2>&1
rc=$?
set -e
grep '^sg-inline-exec ' "$log" || true
if [ "$rc" -ne 0 ] || grep -qE 'Validation Error|VUID-' "$log" || ! grep -q '^sg-inline-exec failures=0 ' "$log"; then
    grep -E 'EXPECT|Validation Error|VUID-|assertion' "$log" | head -20
    echo "【红】sg-inline-exec rc=$rc" >&2; exit 1
fi
