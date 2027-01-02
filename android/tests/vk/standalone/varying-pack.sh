#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
# 门禁间接：android/tests/vk/run.sh 默认档按 standalone/*.sh 通配逐个跑，单独跑用 run.sh --varying-pack
# 顶点 → 片元接口打包（android/native/nvn/nvn_vk_varying_pack.h）的静态核对 + 负对照：spirv-as 合成模块，核对槽数、两端分量对位、spirv-val。
#   不建设备。负对照每档改坏源码一处，必须红。
set -euo pipefail
repo=$(cd "$(dirname "$0")/../../../.." && pwd)
[ -z "${1:-}" ] || exit 64
args=(--cc "${CC:-cc}")
if [ -n "${SPIRV_VAL:-}" ] && [ -x "$SPIRV_VAL" ]; then args+=(--shader-tools "$(dirname "$SPIRV_VAL")"); fi
t="$repo/android/tests/varying_pack_test.py"
python3 "$t" "${args[@]}"
neg() {   # $1 名字 $2 原文 $3 改成 $4 期望红行里出现的字
  if out=$(python3 "$t" "${args[@]}" --mutate "$2" "$3" 2>&1); then echo "【红】负对照 $1 没变红"; exit 1; fi
  grep -qF "$4" <<<"$out" || { echo "【红】负对照 $1 没红在「$4」：$(tail -2 <<<"$out")"; exit 1; }
  echo "负对照 $1 红（预期）：$4"
}
echo '【负对照开始】'
neg 下标不重排 'uint32_t idx = 0; for (uint32_t c = 0; c < ci; c++) idx += (p->mask >> c) & 1u;
            if (p->n == 1)' 'uint32_t idx = ci;
            if (p->n == 1)' '片元读到的不是顶点对应分量'
neg 不分插值 'if (scls[s] == cls[L] && fill[s] + pl[L].n <= 4) break;' 'if (fill[s] + pl[L].n <= 4) break;' '插值修饰分组：槽数 期望 10'
neg 不省槽也打包 'if (ns >= nread) { *why = "打包不省槽"; goto out; }' '' '全满不省槽：槽数 期望 -1'
neg 放过整变量用法 'return "通用 varying 有整变量用法";' ';' '整变量读'
echo '【负对照结束】'
