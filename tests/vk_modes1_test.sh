#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
# 门禁预算：900
# 门禁只看：android/native/nvn/backend_vulkan.c android/native/nvn/backend_vulkan_clear.inc android/native/nvn/backend_vulkan_deswizzle.inc android/native/nvn/backend_vulkan_easu.inc graphics/nvn/replay/rp_draw.c graphics/nvn/gfx/tex/nvn_deswizzle.c android/native/direct/gs_path.c android/tests/vk/t_backend_vk.c android/tests/vk/t_replay_dispatch_barrier.c android/tests/vk/t_fsr_upscale.c android/tests/vk/shaders/fsr_easu.comp android/tests/vk/run_compute_read.sh android/tests/vk/run_shared_spill.sh graphics/tools/direct/compiler/DirectSharedSpill.cs android/tests/vk/t_shared_spill.c android/tests/vk/t_replay_shared_spill.c android/tests/vk/shaders/shared_spill.comp android/tests/vk/shaders/shared_spill_unsupported.comp tests/vk_modes_test.sh
# 门禁本机：Linux 直接执行；macOS 用本机 colima 中已准备的公共 Vulkan 镜像（同 tests/android_vk_test.sh），gate-host 不具备此环境
# 安卓 Vulkan 负对照与默认档不覆盖的用例：第 1 份（共 3 份，行表与选跑规则都在 tests/vk_modes_test.sh）
set -euo pipefail
S2A_VK_MODES_PART=1/3 exec bash "$(cd "$(dirname "$0")" && pwd)/vk_modes_test.sh"
