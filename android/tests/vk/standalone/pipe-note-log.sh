#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
# 门禁间接：android/tests/vk/run.sh 默认档按 standalone/*.sh 通配逐个跑，可单跑 --pipe-note-log。
# 建管线注记进日志：调试开关 nvk_pipe_note_log=1 建成功也打注记（字段齐全、槽 0 混合段在）；开关关不打（负对照）；
# 驱动建图形管线返回错误时打 RED「建图形管线失败」行、带同格式注记。真实驱动（lavapipe）+ validation 层。
set -euo pipefail
repo=$(cd "$(dirname "$0")/../../../.." && pwd)
out="$repo/build/vk-pipe-note-log"
mkdir -p "$out"
: "${S2A_LAVAPIPE_ICD:?lavapipe required}"
: "${S2A_VK_LAYER_DIR:?validation required}"
[ -f "$repo/build/c883-ndk/vulkan/vulkan_core.h" ] || { echo 'NDK 29 headers missing' >&2; exit 2; }
glslc=${GLSLC:-glslc}
"$glslc" --target-env=vulkan1.1 "$repo/android/tests/vk/shaders/cold_guard.vert" -o "$out/cold_guard.vert.spv"
"$glslc" --target-env=vulkan1.1 "$repo/android/tests/vk/shaders/tri_solid.frag" -o "$out/tri_solid.frag.spv"
inc=()
for d in android/tests/vkhost build/c883-ndk graphics/nvn graphics/nvn/replay graphics/nvn/gfx/nvn graphics/nvn/gfx/nvn/include android/native android/native/nvn android/native/direct runtime/include; do inc+=(-I "$repo/$d"); done
src=("$repo/android/tests/vk/t_pipe_note_log.c" "$repo/graphics/nvn/replay/nvn_unimpl.c")
for f in android/native/nvn/backend_vulkan.c android/native/nvn/nvn_pipe_flight.c android/native/nvn/nvn_vk_pipe_once.c android/native/direct/vk_device.c android/native/direct/gs_path.c android/native/capprobe/capprobe_host.c android/native/nvn/nvn_vk_format.c graphics/nvn/gfx/nvn/nvn_fmt_expand.c android/native/nvn/nvn_vk_bcdec.c android/native/nvn/nvn_vk_driver_cache.c runtime/src/s2a_sha256.c; do src+=("$repo/$f"); done
cc -D_POSIX_C_SOURCE=200809L -std=c11 -O1 -g -Wall -Wextra -Werror -Wno-unused-parameter \
    -ffunction-sections -fdata-sections -DS2A_ANDROID_VK_BACKEND_NVN_VK=1 \
    "${inc[@]}" "${src[@]}" -Wl,--wrap=vkCreateGraphicsPipelines -Wl,--wrap=vkGetDeviceProcAddr \
    -Wl,--gc-sections -lvulkan -lpthread -lm -o "$out/test"
export VK_ICD_FILENAMES="$S2A_LAVAPIPE_ICD" VK_LAYER_PATH="$S2A_VK_LAYER_DIR" VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation
. "$repo/android/tests/vk/profile_env.sh"
log="$out/run.log"
set +e
timeout 60 "$out/test" "$out" > "$log" 2>&1
rc=$?
set -e
grep '^pipe-note-log ' "$log" || true
if [ "$rc" -ne 0 ] || grep -qE 'Validation Error|VUID-' "$log" || ! grep -q '^pipe-note-log failures=0' "$log"; then
    grep -E 'EXPECT|Validation Error|VUID-|fixture failed' "$log" | head -20
    echo "【红】pipe-note-log rc=$rc" >&2; exit 1
fi
