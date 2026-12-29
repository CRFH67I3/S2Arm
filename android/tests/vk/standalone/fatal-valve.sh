#!/usr/bin/env bash
# 门禁间接：android/tests/vk/run.sh 默认档按 standalone/*.sh 通配逐个跑。
# 驱动建管线必崩的安全阀整条后端链路（t_fatal_valve.c）：第 1 局注入崩溃、第 2 局记名单 / 预热跳过 / 别的照建 / 绘制路径照建 / SPIR-V 取回。
# 负对照：后端预热不查名单（把 pipe_build_flagged 里的跳过判断改成恒假）→ 必须红在 ③。
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
set -euo pipefail
repo=$(cd "$(dirname "$0")/../../../.." && pwd)
out="${S2A_FATAL_VALVE_OUT:-$repo/build/vk-fatal-valve}"
mkdir -p "$out/shaders"
: "${S2A_LAVAPIPE_ICD:?lavapipe required}"
: "${S2A_VK_LAYER_DIR:?validation required}"
[ -f "$repo/build/c883-ndk/vulkan/vulkan_core.h" ] || { echo 'NDK 29 headers missing' >&2; exit 2; }
glslc=${GLSLC:-glslc}
"$glslc" --target-env=vulkan1.1 "$repo/android/native/nvn/blit_shaders/fullscreen.vert" -o "$out/shaders/tri3.vert.spv"
"$glslc" --target-env=vulkan1.1 "$repo/android/tests/vk/shaders/solid_green.frag" -o "$out/shaders/solid_green.frag.spv"
"$glslc" --target-env=vulkan1.1 "$repo/android/tests/vk/shaders/solid_blue.frag" -o "$out/shaders/solid_blue.frag.spv"

inc=()
for d in android/tests/vkhost build/c883-ndk graphics/nvn graphics/nvn/replay graphics/nvn/gfx/nvn graphics/nvn/gfx/nvn/include android/native android/native/nvn android/native/direct runtime/include; do
    inc+=(-I "$repo/$d")
done
common=(
    "$repo/graphics/nvn/replay/nvn_unimpl.c"
    "$repo/android/native/nvn/nvn_vk_pipe_demand.c"
    "$repo/android/native/nvn/nvn_pipe_pend.c"
    "$repo/android/native/nvn/nvn_pipe_flight.c"
    "$repo/android/native/nvn/nvn_vk_pipe_once.c"
    "$repo/android/native/direct/vk_device.c"
    "$repo/android/native/direct/gs_path.c"
    "$repo/android/native/capprobe/capprobe_host.c"
    "$repo/android/native/nvn/nvn_vk_format.c"
    "$repo/graphics/nvn/gfx/nvn/nvn_fmt_expand.c"
    "$repo/android/native/nvn/nvn_vk_bcdec.c"
    "$repo/android/native/nvn/nvn_vk_driver_cache.c"
    "$repo/runtime/src/s2a_sha256.c"
)
build() {   # $1 = 后端源文件，$2 = 输出
    cc -D_POSIX_C_SOURCE=200809L -std=c11 -O1 -g -Wall -Wextra -Werror -Wno-unused-parameter \
        -ffunction-sections -fdata-sections -DS2A_ANDROID_VK_BACKEND_NVN_VK=1 \
        "${inc[@]}" "$repo/android/tests/vk/t_fatal_valve.c" "$1" "${common[@]}" \
        -Wl,--gc-sections -lvulkan -lpthread -lm -o "$2"
}
build "$repo/android/native/nvn/backend_vulkan.c" "$out/test"

export VK_ICD_FILENAMES="$S2A_LAVAPIPE_ICD" VK_LAYER_PATH="$S2A_VK_LAYER_DIR" VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation
. "$repo/android/tests/vk/profile_env.sh"

# 安全阀名单在缓存目录旁的 <缓存目录>.valve/（nvn_vk_fatal_mark.h）：同一 $out 连跑（模拟机型档逐档复用同一检出）要一起清，否则名单不空、第 1 局不注入
rm -rf "$out/cache" "$out/cache.valve" && mkdir -p "$out/cache"
timeout 120 "$out/test" "$out/shaders" "$out/cache" > "$out/run.log" 2>&1 || { cat "$out/run.log"; exit 1; }
if grep -qE 'Validation Error|VUID-' "$out/run.log"; then cat "$out/run.log"; exit 1; fi
grep -E '^fatal-valve ' "$out/run.log"

# 负对照：预热不查名单
echo '【负对照开始】'
old='    if (fm_li >= 0 && fm_warm) {'
[ "$(grep -cF "$old" "$repo/android/native/nvn/backend_vulkan.c")" = 1 ] || { echo '【红】负对照锚点不唯一' >&2; exit 1; }
mkdir -p "$out/negctl"
sed "s/^    if (fm_li >= 0 \&\& fm_warm) {/    if (0 \&\& fm_li >= 0 \&\& fm_warm) {/" "$repo/android/native/nvn/backend_vulkan.c" > "$out/negctl/backend_vulkan.c"
build "$out/negctl/backend_vulkan.c" "$out/negctl/test"
rm -rf "$out/negctl/cache" "$out/negctl/cache.valve" && mkdir -p "$out/negctl/cache"
set +e
timeout 120 "$out/negctl/test" "$out/shaders" "$out/negctl/cache" > "$out/negctl/run.log" 2>&1
rc=$?
set -e
if [ "$rc" = 0 ] || ! grep -q '^fatal-valve ③ 预热建 A 期望 UNSUPPORTED' "$out/negctl/run.log"; then
    cat "$out/negctl/run.log"
    echo "【红】负对照（预热不查名单）应在 ③ 红，实际 rc=${rc}" >&2
    exit 1
fi
echo "fatal-valve 负对照（预热不查名单）：红在 ③，rc=${rc}"
echo '【负对照结束】'
