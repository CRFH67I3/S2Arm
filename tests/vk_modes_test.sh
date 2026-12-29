#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
# 门禁预算：900
# 预算说明：全量 35 行之和实测约 610 秒（12-26），按行序号取模分 3 份并行（本文件第 0 份，tests/vk_modes{1,2}_test.sh 第 1、2 份），每份全量约 170–230 秒；入车只跑改动碰到的行
# 门禁只看：android/native/nvn/backend_vulkan.c android/native/nvn/backend_vulkan_clear.inc android/native/nvn/backend_vulkan_deswizzle.inc android/native/nvn/backend_vulkan_easu.inc graphics/nvn/replay/rp_draw.c graphics/nvn/gfx/tex/nvn_deswizzle.c android/native/direct/gs_path.c android/tests/vk/t_backend_vk.c android/tests/vk/t_replay_dispatch_barrier.c android/tests/vk/t_fsr_upscale.c android/tests/vk/shaders/fsr_easu.comp android/tests/vk/run_compute_read.sh android/tests/vk/run_shared_spill.sh graphics/tools/direct/compiler/DirectSharedSpill.cs android/tests/vk/t_shared_spill.c android/tests/vk/t_replay_shared_spill.c android/tests/vk/shaders/shared_spill.comp android/tests/vk/shaders/shared_spill_unsupported.comp tests/vk_modes_test.sh
# 门禁本机：Linux 直接执行；macOS 用本机 colima 中已准备的公共 Vulkan 镜像（同 tests/android_vk_test.sh），gate-host 不具备此环境
# 安卓 Vulkan 的负对照与默认档不覆盖的用例（12-26）：android/tests/vk/run.sh 的这些 --模式 原先没有门禁调用方，从没在门禁里跑过——
#   9 个负对照的判据已失效（锚点随源码漂移、变异打在走不到的路径、夹具加臂后判据没跟上），一批正向用例只在模式里调得到。
# 每行：neg（负对照，必须红在它声明的断言上，run.sh 里判定后退 0）/ pos（正向用例）、脚本与模式（不带模式 = 整个脚本就是一个用例）、-- 后是它保护的源文件。
# 跑哪些（与 tools/gate_plan.sh gate_tier 同一份改动清单 GATE_CHANGED）：
#   GATE_CHANGED 给了 → 只跑保护文件被改到的行（改了本文件 = 全跑）；没给（手跑 / 夜间全量，gate2 合入后时段步）→ 全跑
#   文件头「门禁只看」= 各行保护文件的并集 + 本文件（下面的自检核对两者一致，新行的文件没进「门禁只看」路由就点不到它）
# 怎么跑：交给 tests/android_vk_test.sh 的 S2A_VK_MODES（与默认档同一套派台 / 容器 / 远端）
# 分份（S2A_VK_MODES_PART=k/3，缺省 0/3；all = 一份跑完 35 行，手跑用）：整份约 480 秒比不少短批次本身还长，
#   按近 7 天触发的 31 批算，整份会拉长 8 批（最多 458 秒），分 3 份后各份中位 188 秒，只拉长 2 批（最多 168 秒）
set -euo pipefail
H=$(cd "$(dirname "$0")/.." && pwd)
rows=()
neg() { rows+=("neg|$*"); }
pos() { rows+=("pos|$*"); }
BE=android/native/nvn/backend_vulkan.c
TB=android/tests/vk/t_backend_vk.c
neg android/tests/vk/run.sh --cmdpool-neg -- $BE
neg android/tests/vk/run.sh --gs-neg-stage -- $BE
neg android/tests/vk/run.sh --gs-neg-flags -- $BE
neg android/tests/vk/run.sh --gs-neg-cap -- $BE
neg android/tests/vk/run.sh --gs-occ-neg -- $BE
neg android/tests/vk/run.sh --msaa-neg-attachment -- $BE
neg android/tests/vk/run.sh --msaa-neg-pick -- $BE
neg android/tests/vk/run.sh --msaa-neg-pipe -- $BE
neg android/tests/vk/run.sh --msaa-neg-sampled -- $BE
neg android/tests/vk/run.sh --msaa-neg-up -- $BE
neg android/tests/vk/run.sh --pipe-creation-feedback-neg-valid -- $BE
neg android/tests/vk/run.sh --dispatch-barrier-neg -- $BE graphics/nvn/replay/rp_draw.c
neg android/tests/vk/run.sh --clear-capacity-neg -- android/native/nvn/backend_vulkan_clear.inc
neg android/tests/vk/run.sh --gpu-deswizzle-neg-height -- android/native/nvn/backend_vulkan_deswizzle.inc
neg android/tests/vk/run.sh --gpu-deswizzle-neg-stride -- android/native/nvn/backend_vulkan_deswizzle.inc
neg android/tests/vk/run.sh --gpu-deswizzle-neg-barrier -- android/native/nvn/backend_vulkan_deswizzle.inc
neg android/tests/vk/run.sh --tbuf-neg-resolve -- graphics/nvn/replay/rp_draw.c
neg android/tests/vk/run.sh --tbuf-neg-format -- graphics/nvn/replay/rp_draw.c
neg android/tests/vk/run.sh --tbuf-neg-elements -- graphics/nvn/replay/rp_draw.c
neg android/tests/vk/run.sh --separate-neg-sampler -- graphics/nvn/replay/rp_draw.c
pos android/tests/vk/run.sh --gpu-deswizzle -- android/native/nvn/backend_vulkan_deswizzle.inc graphics/nvn/gfx/tex/nvn_deswizzle.c $TB
pos android/tests/vk/run.sh --msaa-only -- $BE $TB
pos android/tests/vk/run.sh --gs-occ -- $BE $TB
pos android/tests/vk/run.sh --gs-no-cap -- $BE android/native/direct/gs_path.c $TB
pos android/tests/vk/run.sh --gs-compiler -- $BE android/native/direct/gs_path.c $TB
pos android/tests/vk/run.sh --high-binding -- $BE $TB
pos android/tests/vk/run.sh --pipe-call-lifetime -- $BE $TB
pos android/tests/vk/run.sh --land-readback -- $BE $TB
pos android/tests/vk/run.sh --shown-only -- $BE $TB
pos android/tests/vk/run.sh --present-upscale -- android/native/nvn/backend_vulkan_easu.inc $TB
pos android/tests/vk/run.sh --dispatch-barrier -- $BE graphics/nvn/replay/rp_draw.c android/tests/vk/t_replay_dispatch_barrier.c
pos android/tests/vk/run.sh --xfer-dispatch -- $BE graphics/nvn/replay/rp_draw.c android/tests/vk/t_replay_dispatch_barrier.c
pos android/tests/vk/run.sh --compute-read-core -- $BE graphics/nvn/replay/rp_draw.c android/tests/vk/run_compute_read.sh
pos android/tests/vk/run.sh --fsr -- android/tests/vk/t_fsr_upscale.c android/tests/vk/shaders/fsr_easu.comp
SP=android/tests/vk/run_shared_spill.sh
pos $SP -- $SP graphics/tools/direct/compiler/DirectSharedSpill.cs android/tests/vk/t_shared_spill.c android/tests/vk/t_replay_shared_spill.c android/tests/vk/shaders/shared_spill.comp android/tests/vk/shaders/shared_spill_unsupported.comp $BE graphics/nvn/replay/rp_draw.c

# 自检：每行保护的文件都在仓库里、都写进了文件头「门禁只看」（改名 / 新行漏登记 → 红，否则路由点不到这一行）
only=" $(sed -n 's/^# 门禁只看：//p' "$0") "
for r in "${rows[@]}"; do
  for f in ${r#*-- }; do
    [ -f "$H/$f" ] || { echo "【红】vk_modes：${r%% --*} 保护的 $f 不在仓库里（改名了要同笔改这一行）"; exit 1; }
    case $only in *" $f "*) ;; *) echo "【红】vk_modes：$f 没写进文件头「门禁只看」，改到它时路由不会跑这个单测"; exit 1;; esac
  done
done

# 三份入口的文件头必须与本文件一致（路由按各自文件头点名，一份漏改就会少跑）
for k in 1 2; do
  [ "$(sed -n 's/^# 门禁只看：//p' "$H/tests/vk_modes${k}_test.sh")" = "$(sed -n 's/^# 门禁只看：//p' "$0")" ] ||
    { echo "【红】vk_modes：tests/vk_modes${k}_test.sh 的「门禁只看」与 tests/vk_modes_test.sh 不一致"; exit 1; }
done
part=${S2A_VK_MODES_PART:-0/3}
changed=" ${GATE_CHANGED:-} "
all=; [ -z "${changed// /}" ] && all=1
case $changed in *" tests/vk_modes_test.sh "*) all=1;; esac
modes=(); i=-1
for r in "${rows[@]}"; do
  i=$((i + 1)); [ "$part" = all ] || [ $((i % ${part#*/})) = "${part%/*}" ] || continue
  set -- ${r#*|}; if [ "$1" = android/tests/vk/run.sh ]; then m=$2; else m=$1; fi; hit=$all
  for f in ${r#*-- }; do case $changed in *" $f "*) hit=1;; esac; done
  [ -z "$hit" ] || modes+=("$m")
done
echo "vk 模式（第 ${part} 份）：$([ -n "$all" ] && echo "全跑（没给改动清单或改了本文件）" || echo "按改动清单选")，跑 ${#modes[@]} 个（共 ${#rows[@]} 行）"
[ ${#modes[@]} -gt 0 ] || { echo "vk 模式：改动没碰到任何一行的保护文件，不跑"; exit 0; }
S2A_VK_MODES="${modes[*]}" exec bash "$H/tests/android_vk_test.sh"
