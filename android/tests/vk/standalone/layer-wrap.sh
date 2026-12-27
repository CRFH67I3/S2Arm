#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
# 门禁间接：android/tests/vk/run.sh 默认档跑 standalone/*.sh；单独运行 run.sh --layer-wrap
# 分层通道层号回绕（android/native/nvn/nvk_layer_wrap.h + graphics/nvn/replay/rp_draw.c 的保留特化常量 1027）：
#   真机 NVN 硬件把越界层号（≥ 附件层数 D）回绕进第 0 层；Vulkan 分层通道把它丢掉、第 0 层没人写（32 层 3D 调色 LUT 采到 0 的太阳黑盘）。
#   ① 改写器宿主单测：顶点模块（glslc 编译，gl_Layer = instance + 1）改写后 Layer 输出取模 D、原层号另写进新输出（给定位置号）；
#      片元模块（spirv-as，读 gl_Layer）改写后改从同位置号的 Flat 输入读原层号；不给位置号时片元不改；两份改写产物过
#      spirv-val --target-env vulkan1.1；depth < 2、不读写 Layer 的模块不改；位置号上界按用户输出占位算（vec4 + vec2[2] → 3）。
#   ② 真回放 + 真后端 + Lavapipe + VVL，32 层 3D 颜色附件、清屏 -1、逐层读回，两组：
#      写 instance+1：第 0 层 = 32（越界层回绕，片元读到写进去的原值 32），第 1..31 层 = 1..31；没有回绕时（main）第 0 层停在 -1 → 红。
#      写 instance（0..31，全在范围内，另带位置 0..2 的用户输出）：第 l 层 = l；「片元读到 0 就当 D」的补偿会把第 0 层读成 32 → 红。
set -euo pipefail
repo=$(cd "$(dirname "$0")/../../../.." && pwd)
out="$repo/build/vk-layer-wrap"
mkdir -p "$out"
: "${S2A_LAVAPIPE_ICD:?lavapipe required}"
: "${S2A_VK_LAYER_DIR:?validation required}"
glslc=${GLSLC:-glslc}
"$glslc" --target-env=vulkan1.1 "$repo/android/tests/vk/shaders/layer_wrap.vert" -o "$out/layer_wrap.vert.spv"
"$glslc" --target-env=vulkan1.1 "$repo/android/tests/vk/shaders/layer_wrap0.vert" -o "$out/layer_wrap0.vert.spv"
spirv-as --target-env vulkan1.1 "$repo/android/tests/vk/shaders/layer_wrap.frag.spvasm" -o "$out/layer_wrap.frag.spv"
spirv-val --target-env vulkan1.1 "$out/layer_wrap.vert.spv"
spirv-val --target-env vulkan1.1 "$out/layer_wrap.frag.spv"

# ① 改写器宿主单测
cc -D_POSIX_C_SOURCE=200809L -std=c11 -O1 -g -Wall -Wextra -Werror -I "$repo/android/native/nvn" "$repo/android/tests/t_nvk_layer_wrap.c" -o "$out/unit"
[ "$("$out/unit" role "$out/layer_wrap.vert.spv")" = 1 ] || { echo '【红】layer-wrap: 顶点模块角色不是 1（写 BuiltIn Layer）' >&2; exit 1; }
[ "$("$out/unit" role "$out/layer_wrap.frag.spv")" = 2 ] || { echo '【红】layer-wrap: 片元模块角色不是 2（读 BuiltIn Layer）' >&2; exit 1; }
[ "$("$out/unit" nextloc "$out/layer_wrap0.vert.spv" out)" = 3 ] || { echo '【红】layer-wrap: vec4 + vec2[2] 两个用户输出的位置号上界不是 3' >&2; exit 1; }
[ "$("$out/unit" nextloc "$out/layer_wrap.frag.spv" in)" = 0 ] || { echo '【红】layer-wrap: 只读 BuiltIn Layer 的片元用户输入位置号上界不是 0' >&2; exit 1; }
"$out/unit" patch "$out/layer_wrap.vert.spv" "$out/patched.vert.spv" 32 3
"$out/unit" patch "$out/layer_wrap.frag.spv" "$out/patched.frag.spv" 32 3
"$out/unit" patch "$out/layer_wrap.vert.spv" "$out/wraponly.vert.spv" 32
spirv-val --target-env vulkan1.1 "$out/patched.vert.spv"
spirv-val --target-env vulkan1.1 "$out/patched.frag.spv"
spirv-val --target-env vulkan1.1 "$out/wraponly.vert.spv"
spirv-dis "$out/patched.vert.spv" > "$out/patched.vert.dis"; spirv-dis "$out/patched.frag.spv" > "$out/patched.frag.dis"
grep -q 'OpSMod %int .* %int_32' "$out/patched.vert.dis" || { echo '【红】layer-wrap: 顶点模块改写后没有 Layer 取模' >&2; exit 1; }
grep -q 'OpDecorate %[0-9]* Location 3' "$out/patched.vert.dis" || { echo '【红】layer-wrap: 顶点模块没有位置 3 的原层号输出' >&2; exit 1; }
grep -q 'OpDecorate %[0-9]* Location 3' "$out/patched.frag.dis" && grep -q 'OpDecorate %[0-9]* Flat' "$out/patched.frag.dis" || { echo '【红】layer-wrap: 片元模块没有位置 3 的 Flat 原层号输入' >&2; exit 1; }
if spirv-dis "$out/wraponly.vert.spv" | grep -q 'Location'; then echo '【红】layer-wrap: 不给位置号时顶点不该加输出' >&2; exit 1; fi
if "$out/unit" patch "$out/layer_wrap.frag.spv" "$out/never.spv" 32; then echo '【红】layer-wrap: 不给位置号时片元不该改写' >&2; exit 1; fi
if "$out/unit" patch "$out/layer_wrap.vert.spv" "$out/never.spv" 1; then echo '【红】layer-wrap: depth < 2 不该改写' >&2; exit 1; fi
cat > "$out/plain.frag.spvasm" <<'SPV'
               OpCapability Shader
               OpMemoryModel Logical GLSL450
               OpEntryPoint Fragment %main "main" %out
               OpExecutionMode %main OriginUpperLeft
               OpDecorate %out Location 0
       %void = OpTypeVoid
         %fn = OpTypeFunction %void
      %float = OpTypeFloat 32
         %v4 = OpTypeVector %float 4
    %ptr_out = OpTypePointer Output %v4
        %out = OpVariable %ptr_out Output
         %f1 = OpConstant %float 1
       %main = OpFunction %void None %fn
      %entry = OpLabel
         %v1 = OpCompositeConstruct %v4 %f1 %f1 %f1 %f1
               OpStore %out %v1
               OpReturn
               OpFunctionEnd
SPV
spirv-as --target-env vulkan1.1 "$out/plain.frag.spvasm" -o "$out/plain.frag.spv"
[ "$("$out/unit" role "$out/plain.frag.spv")" = 0 ] || { echo '【红】layer-wrap: 不读 Layer 的片元模块角色应为 0' >&2; exit 1; }
if "$out/unit" patch "$out/plain.frag.spv" "$out/never.spv" 32; then echo '【红】layer-wrap: 不读 Layer 的模块不该改写' >&2; exit 1; fi

# ② 真回放 + 真后端 E2E（源码清单同 run_replay_xfb.sh）
inc=(); for d in android/tests/vkhost graphics/nvn/third_party/vulkan-headers/include graphics/nvn graphics/nvn/replay graphics/nvn/gfx/nvn graphics/nvn/gfx/nvn/include android/native android/native/nvn android/native/direct runtime/include graphics/nvn/gfx/tex; do inc+=(-I "$repo/$d"); done
src=("$repo/android/tests/vk/t_replay_layer_wrap.c")
for f in graphics/nvn/replay/rp_draw.c graphics/nvn/replay/rp_buf.c graphics/nvn/replay/rp_state.c graphics/nvn/replay/nvn_unimpl.c android/native/nvn/backend_vulkan.c android/native/nvn/nvn_pipe_flight.c android/native/nvn/nvn_vk_pipe_once.c android/native/direct/vk_device.c android/native/direct/gs_path.c android/native/capprobe/capprobe_host.c android/native/nvn/nvn_vk_format.c graphics/nvn/gfx/nvn/nvn_fmt_expand.c android/native/nvn/nvn_vk_bcdec.c android/native/nvn/nvn_vk_driver_cache.c runtime/src/s2a_sha256.c graphics/nvn/gfx/nvn/nvn_tex.c graphics/nvn/gfx/tex/nvn_deswizzle.c; do src+=("$repo/$f"); done
cc -D_POSIX_C_SOURCE=200809L -std=c11 -O1 -g -Wall -Wextra -Werror -Wno-unused-parameter -ffunction-sections -fdata-sections -DS2A_ANDROID_VK_BACKEND_NVN_VK=1 "${inc[@]}" "${src[@]}" -Wl,--gc-sections -lvulkan -lpthread -lm -o "$out/test"
export VK_ICD_FILENAMES="$S2A_LAVAPIPE_ICD" VK_DRIVER_FILES="$S2A_LAVAPIPE_ICD" VK_LAYER_PATH="$S2A_VK_LAYER_DIR" VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation
. "$repo/android/tests/vk/profile_env.sh"
set +e
for base in 1 0; do
timeout 120 "$out/test" "$out" "$base" > "$out/run${base}.log" 2>&1
rc=$?
if grep -qE 'Validation Error|VUID-' "$out/run${base}.log"; then echo "【红】layer-wrap: validation 报错（写 instance+${base}）" >&2; grep -m3 -E 'VUID-|Validation Error' "$out/run${base}.log" >&2; exit 1; fi
if [ "$rc" -ne 0 ] || ! grep -q 'PASS layer wrap' "$out/run${base}.log"; then echo "【红】layer-wrap E2E（写 instance+${base}，rc=${rc}）" >&2; tail -20 "$out/run${base}.log" >&2; exit 1; fi
grep 'PASS layer wrap' "$out/run${base}.log"
done
set -e
echo '【绿】layer-wrap：改写器单测（角色 / 位置号上界 / 改写后过 spirv-val / 不给位置号时片元不改 / depth<2 与无 Layer 模块不改）+ 真回放 Lavapipe 32 层 3D 附件逐层读回两组：写 instance+1 第 0 层 = 32（越界层回绕）、其余 = 层号；写 instance 每层 = 层号（第 0 层 = 0），validation 0 条'
