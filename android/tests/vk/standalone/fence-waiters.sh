#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# 门禁间接：android/tests/vk/run.sh 默认逐个执行 standalone/*.sh，也可用 --fence-waiters 单跑。
set -euo pipefail
cd "$(dirname "$0")/../../../.."
# 产物放仓内固定目录（同 aniso-clamp 等）：编译缓存按预处理结果判命中，里面带 fence_subject.inc 的路径。
#   原先 mktemp -d 在仓外、每次换名 → 模拟机型档 16 档每档 6 次编译全不命中（单个夹具每档约 94 秒，别的夹具第二档起约 1 秒），
#   这一片被它一个拖到 35 分钟（12-28 android-vk fixtures-2of8）
#   目录深度必须与 android/native/nvn 相同（3 层）：被测源里的 "../../../graphics/…" 按 fence_subject.inc 所在目录解析，
#   浅一层就跑到仓外（有同名副本时撞类型重定义）
out="$PWD/build/vk-fence-waiters/subject"
mkdir -p "$out"
inc=()
for d in android/tests/vkhost build/c883-ndk graphics/nvn graphics/nvn/replay graphics/nvn/gfx/nvn graphics/nvn/gfx/nvn/include android/native android/native/nvn android/native/direct runtime/include; do inc+=("-I$d"); done
for case in base threshold minimum failure device stop; do
    python3 - "$case" > "$out/fence_subject.inc" <<'PY'
from pathlib import Path
from mutate import need
import sys
s = Path("android/native/nvn/backend_vulkan.c").read_text()
cases = {
    "stop": ("!g_open || g.closing || g.stop", "!g_open || g.closing"),
    "threshold": ("g.completed >= g.min_waiter_target", "1"),
    "minimum": ("if (!timeout_ns || wait_rc == ETIMEDOUT) {", "if (!timeout_ns || wait_rc == ETIMEDOUT) { g.min_waiter_target = 0;"),
    "failure": ("vk->failed = signal;\n    terminal_notify_locked();", "vk->failed = signal;\n    pthread_cond_broadcast(&g_cv);"),
    "device": ("g.device_lost = 1;\n    terminal_notify_locked();", "g.device_lost = 1;\n    fence_notify_locked(1);"),
}
if sys.argv[1] != "base":
    old, new = cases[sys.argv[1]]
    need(s, old, 'fence-waiters.sh')
    s = s.replace(old, new)
    if sys.argv[1] == "stop":
        need(s, "if (g.closing || g.stop) {", 'fence-waiters.sh stop')
        s = s.replace("if (g.closing || g.stop) {", "if (g.closing) {")
print(s)
PY
    cc -std=c11 -O1 -Wall -Wextra -Werror -Wno-unused-parameter -ffunction-sections -fdata-sections \
        -DS2A_ANDROID_VK_BACKEND_NVN_VK=1 "-I$out" "${inc[@]}" android/tests/vk/t_fence_waiters.c \
        -Wl,--gc-sections,--wrap=pthread_cond_broadcast,--wrap=pthread_cond_timedwait -lvulkan -lpthread -lm -o "$out/test"
    if [ "$case" = base ]; then
        timeout 20 "$out/test"
        echo '【负对照开始】'
    else
        rc=0
        timeout 20 "$out/test" >"$out/log" 2>&1 || rc=$?
        if [ "$rc" != 1 ] || ! grep -Fxq "RED $case" "$out/log"; then cat "$out/log"; exit 1; fi
        echo "变异 $case 命中对应断言"
    fi
done
echo '【负对照结束】'
