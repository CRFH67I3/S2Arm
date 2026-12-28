#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
# 全线程现场 Linux 版（runtime/src/tdump_linux.c）单测 + 负对照。只能在 Linux 上跑（/proc/self/task、tgkill）；x86_64 / aarch64 都行。
# 负对照：把被测文件改成典型错误写法后编，期望单测红——
#   no_pc     处理函数不抄 pc（按本机架构改对应那一支）→ ① 空转线程的 pc 落在 t_tdump_marker_spin 红
#   no_bound  等采样不设上限（没应答的一直等）          → 卡在屏蔽信号的线程上，10 秒外层超时 = 红
set -uo pipefail
[ "$(uname -s)" = Linux ] || { echo "tdump_linux_test：只能在 Linux 上跑，本机 $(uname -s) 没跑（环境未就绪）"; exit 75; }   # 75 = 门禁按「需 Linux」派台
repo="$(cd "$(dirname "$0")/../.." && pwd)"
cc="${CC:-cc}"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
build() {   # build <被测源> <输出>
    "$cc" -std=c11 -O1 -g -fno-omit-frame-pointer -Wall -Wextra -Werror -pthread -rdynamic \
        -I "$repo/runtime/src" -I "$repo/runtime/include" -o "$2" "$repo/runtime/tests/t_tdump_linux.c" "$1" -ldl
}
mut() {   # mut 目标 锚点 换成：锚点必须正好一处
    python3 - "$repo/runtime/src/tdump_linux.c" "$1" "$2" "$3" <<'PY'
import sys; src, dst, a, b = sys.argv[1:]; s = open(src).read()
if s.count(a) != 1: raise SystemExit('负对照锚点变了：' + a)
open(dst, 'w').write(s.replace(a, b))
PY
}
rc=0
build "$repo/runtime/src/tdump_linux.c" "$tmp/t" || { echo "【红】编不过"; exit 1; }
if timeout 20 "$tmp/t"; then echo "✓ 正向全通"; else echo "【红】正向不通"; rc=1; fi
neg() {   # neg 名字 锚点 换成
    mut "$tmp/m_$1.c" "$2" "$3" || { echo "【红】负对照 $1 锚点没找到"; rc=1; return; }
    build "$tmp/m_$1.c" "$tmp/m_$1" || { echo "【红】负对照 $1 编不过"; rc=1; return; }
    if timeout 10 "$tmp/m_$1" > "$tmp/m_$1.out" 2>&1; then echo "【红】负对照 $1 没红（判据抓不住这种写法）"; rc=1
    else echo '【负对照开始】'; echo "✓ 负对照 $1 红：$(grep -m1 '^✗' "$tmp/m_$1.out" || echo 超时)"; echo '【负对照结束】'; fi
}
case "$(uname -m)" in
    aarch64) neg no_pc 'e->pc = uc->uc_mcontext.pc;' 'e->pc = 0;' ;;
    x86_64)  neg no_pc 'e->pc = (uint64_t)uc->uc_mcontext.gregs[REG_RIP];' 'e->pc = 0;' ;;
esac
neg no_bound 'w < TD_WAIT_MS && atomic_load_explicit' 'atomic_load_explicit'
[ "$rc" = 0 ] && echo "tdump_linux_test: GREEN" || echo "tdump_linux_test: RED"
exit $rc
