#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
# 门禁间接：android/tests/vk/run.sh 默认按 standalone/*.sh 通配执行，单跑用 --bc-desc-pool。
set -euo pipefail
repo=$(cd "$(dirname "$0")/../../../.." && pwd)
out="$repo/build/vk-bc-desc-pool"
mkdir -p "$out"
: "${S2A_LAVAPIPE_ICD:?lavapipe required}" "${S2A_VK_LAYER_DIR:?validation required}"
[ -f "$repo/build/c883-ndk/vulkan/vulkan_core.h" ] || { echo 'NDK 29 headers missing' >&2; exit 2; }
inc=()
for d in build/c883-ndk android/tests/vkhost graphics/nvn graphics/nvn/replay graphics/nvn/gfx/nvn \
         graphics/nvn/gfx/nvn/include android/native android/native/nvn android/native/direct runtime/include; do
    inc+=(-I "$repo/$d")
done
src=("$repo/android/tests/vk/t_bc_desc_pool.c" "$repo/graphics/nvn/replay/nvn_unimpl.c")
for f in android/native/nvn/backend_vulkan.c android/native/nvn/nvn_pipe_flight.c android/native/nvn/nvn_vk_pipe_once.c \
         android/native/direct/vk_device.c android/native/direct/gs_path.c android/native/capprobe/capprobe_host.c \
         android/native/nvn/nvn_vk_format.c graphics/nvn/gfx/nvn/nvn_fmt_expand.c \
         android/native/nvn/nvn_vk_driver_cache.c runtime/src/s2a_sha256.c; do
    src+=("$repo/$f")
done
wrap=()
for fn in vkCreateDescriptorPool vkDestroyDescriptorPool vkAllocateDescriptorSets vkFreeDescriptorSets vkResetDescriptorPool vkGetDeviceProcAddr; do
    wrap+=(-Wl,--wrap="$fn")
done
bc_src="$repo/android/native/nvn/nvn_vk_bcdec.c"
build() {
    cc -D_POSIX_C_SOURCE=200809L -std=c11 -O1 -g -Wall -Wextra -Werror -Wno-unused-parameter \
        -ffunction-sections -fdata-sections -DS2A_ANDROID_VK_BACKEND_NVN_VK=1 -DS2A_BCDEC_HOST_TEST \
        "${inc[@]}" "${src[@]}" "$1" "${wrap[@]}" -Wl,--gc-sections -lvulkan -lpthread -lm -o "$2"
}
build "$bc_src" "$out/test"
export VK_DRIVER_FILES="$S2A_LAVAPIPE_ICD" VK_LAYER_PATH="$S2A_VK_LAYER_DIR"
export VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation
unset VK_LAYER_ENABLES
export VK_LAYER_VALIDATE_SYNC=1
export S2A_VK_BC_DECODE=force
cat > "$out/vk_layer_settings.txt" <<'SETTINGS'
khronos_validation.syncval_shader_accesses_heuristic = true
SETTINGS
export VK_LAYER_SETTINGS_PATH="$out/vk_layer_settings.txt"

failed=0
for mode in fragmented out-of-pool fresh-failure destroy-borrowed; do
    log="$out/$mode.log"
    rc=0
    timeout 180 "$out/test" "$mode" > "$log" 2>&1 || rc=$?
    errors=$(grep -cE 'Validation (Error|Warning)|VUID-|SYNC-HAZARD-' "$log" || true)
    if [ "$mode" = destroy-borrowed ]; then
        expected='【红】bcdec: descriptor pool destroyed with 2 borrowed sets'
        if [ "$(grep -Fxc "$expected" "$log")" != 1 ]; then
            echo 'BC borrowed destroy must report exactly two sets' >&2
            rc=1
        fi
        echo '【负对照开始】'
        grep -Fx "$expected" "$log" || true
        echo '【负对照结束】'
    fi
    sed '/^【红】bcdec: descriptor pool destroyed with 2 borrowed sets$/d' "$log"
    printf 'bc-desc-pool mode=%s rc=%s VVL+SyncVal=%s\n' "$mode" "$rc" "$errors"
    [ "$rc" = 0 ] && [ "$errors" = 0 ] || failed=1
done
[ "$failed" = 0 ] || exit 1

failed=0
for dq in 0 1; do
    unset S2A_TEST_NVK_DQ
    if [ "$dq" = 1 ]; then export S2A_TEST_NVK_DQ=1; fi
    log="$out/dq$dq.log"
    rc=0
    timeout 180 "$out/test" > "$log" 2>&1 || rc=$?
    cat "$log"
    errors=$(grep -cE 'Validation (Error|Warning)|VUID-|SYNC-HAZARD-' "$log" || true)
    printf 'bc-desc-pool dq=%s rc=%s VVL+SyncVal=%s\n' "$dq" "$rc" "$errors"
    if [ "$rc" != 0 ] || [ "$errors" != 0 ] || ! grep -q '^device: llvmpipe' "$log"; then
        failed=1
    fi
done
[ "$failed" = 0 ] || exit 1

# Mutate only copies of the decoder, with the same real driver and validation settings.
python3 - "$bc_src" "$out" <<'PY'
from pathlib import Path
import sys

src = Path(sys.argv[1]).read_text()
out = Path(sys.argv[2])
for name, anchor, replacement in [
    ("one-set", "BC_REC_SETS_PER_POOL = 256", "BC_REC_SETS_PER_POOL = 1"),
    ("no-free", "if (!block) return;", "if (!block || rec->ds) return;"),
    ("no-retry", "block->alloc_failed = 1;", "goto done;"),
    ("no-decrement", "if (--block->used == 0) block->alloc_failed = 0;",
     "if (block->used == 0) block->alloc_failed = 0;"),
    ("no-destroy-log", "if (block->used)\n            fprintf", "if (0)\n            fprintf"),
]:
    if src.count(anchor) != 1:
        raise SystemExit(f"{name}: mutation anchor changed")
    (out / f"{name}.c").write_text(src.replace(anchor, replacement))
PY

for mut in one-set no-free no-retry no-decrement no-destroy-log; do
    build "$out/$mut.c" "$out/$mut"
    log="$out/$mut.log"
    rc=0
    args=()
    case "$mut" in
        one-set) expected='BC cold chunk count' ;;
        no-free) expected='BC retirement must individually free evicted sets' ;;
        no-retry) args=(fragmented); expected='BC exhausted existing block must fall back' ;;
        no-decrement) args=(out-of-pool); expected='BC drained failed block is available again' ;;
        no-destroy-log) args=(destroy-borrowed); expected='【红】bcdec: descriptor pool destroyed with 2 borrowed sets' ;;
    esac
    timeout 180 "$out/$mut" "${args[@]}" > "$log" 2>&1 || rc=$?
    if [ "$mut" = no-destroy-log ]; then
        if [ "$rc" != 0 ] || grep -Fxq "$expected" "$log"; then
            cat "$log"
            echo "【红】BC descriptor pool mutation $mut missed its expected assertion" >&2
            exit 1
        fi
        echo '【负对照开始】'
        echo 'BC borrowed destroy must report exactly two sets'
    else
        if [ "$rc" != 1 ] || ! grep -Fq "$expected" "$log"; then
            cat "$log"
            echo "【红】BC descriptor pool mutation $mut missed its expected assertion" >&2
            exit 1
        fi
        echo '【负对照开始】'
        grep -F "$expected" "$log"
        grep -E '^bc-desc-pool (cold sets|retired frees|fault=)' "$log"
    fi
    echo '【负对照结束】'
    printf 'bc-desc-pool mutation %s caught\n' "$mut"
done
