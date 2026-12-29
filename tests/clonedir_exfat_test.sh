#!/bin/bash
# 门禁覆盖：tools/clonedir.py
# clonedir 在 exFAT 上（外部 PR #395）：跳过 AppleDouble「._*」、RENAME_EXCL 不支持时「目标不存在才改名」；见 tests/clonedir_exfat_test.py
set -eu
R=$(cd "$(dirname "$0")/.." && pwd)
PY=${S2A_PYTHON:-${S2A_PY:-python3}}
# 不设 PYTHONPATH：用例按文件路径找 tools/clonedir.py，不导入 pack/jobs、tools 里的模块。原先带 PYTHONPATH=pack/jobs:tools，
#   pack/jobs/tests/ 是带 __init__.py 的普通包，压过仓库根的 tests/（无 __init__.py 的命名空间包），tests.clonedir_exfat_test 导入失败；
#   输出又整段丢进 /dev/null，门禁红格只有「0 秒（rc=1）」、没有一行原因。红了打出末尾，别再静默
cd "$R" || exit 1
out=$(PYTHONWARNINGS=ignore::ResourceWarning "$PY" -m unittest tests.clonedir_exfat_test 2>&1) || { printf '%s\n' "$out" | tail -30; echo "✗ clonedir exFAT 单测不通"; exit 1; }
echo "✓ clonedir exFAT 单测全过"
