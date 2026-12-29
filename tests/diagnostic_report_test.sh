#!/bin/bash
# 门禁覆盖：tools/redact.py tools/diagnostic_report.py tools/beta_intake.py tests/diagnostic_report_test.py tests/redact_cases_test.py tests/fixtures/redact_cases.tsv tests/hostlog_names_test.py graphics/nvn/gfx/nvn/hle_nvn.c graphics/nvn/gfx/nvn/nvn_mtl.m android/native/gfx_plat/nvk_shader.c android/native/direct/selection.c android/native/nvn/backend_vulkan.c compat/tree/src/Ryujinx.Graphics.Vulkan/S2APipelineDiagnostics.cs android/cs/video/McVp9Backend.cs platform/apple/cs/video/VideoToolboxVp9Backend.cs graphics/tools/direct/compiler/DirectShaderCompiler.cs compat/tree/src/ARMeilleure/Translation/PTC/Ptc.cs compat/tree/src/ARMeilleure/Translation/PTC/PtcProfiler.cs ios/cert_import.m android/native/nvn/backend_vulkan_device_lost.inc android/native/gfx_plat/nvk_gfx_canon_warm.inc runtime/src/thread_wait_diag.inc
# Synthetic diagnostics; tools/score_cells.py and pack/jobs/library.py compatibility.
set -eu
H=$(cd "$(dirname "$0")/.." && pwd)
python3 -B "$H/tests/diagnostic_report_test.py" -v
cd "$H"
python3 -B "$H/tests/redact_cases_test.py" -v
# 宿主日志里不是密钥的键（着色器键 / 管线键 / 缓存键）源头改了名：格式串原文过安卓口径的脱敏、整行原样保留
python3 -B "$H/tests/hostlog_names_test.py" -v
