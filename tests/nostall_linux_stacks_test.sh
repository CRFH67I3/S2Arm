#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
# 门禁覆盖：tools/nostall.py
# 无进展看门狗 Linux 取证（tools/nostall.py linux_stacks，真 /proc，约 1 秒）：bash tests/nostall_linux_stacks_test.sh
# 期望（手写）：起「sh -c 'sleep 30; :'」→ 它的 sleep 子进程那段 ① 有「命令行: sleep 30」② 有「PPid: <sh 的号>」③ 有「State:」
#   （12-29：test_cache_test 嵌套门禁卡死，栈里三个 bash 都停在 wait4、没有父子与命令行，分不出谁是门禁主进程 / 心跳 / 步）
# 反证：改前的 nostall.py ①② 不通
set -u; H=$(cd "$(dirname "$0")/.." && pwd); T=$(mktemp -d); bad=0
[ -d /proc/self ] && [ "$(uname -s)" = Linux ] || { echo "未跑：不是 Linux（没有 /proc）"; rm -rf "$T"; exit 75; }
ck() { if eval "$2"; then echo "通 $1"; else echo "不通 $1"; bad=1; fi; }
NS=${S2A_NOSTALL_PY:-$H/tools/nostall.py}
sh -c 'sleep 30; :' & SH=$!; trap 'kill $SH 2> /dev/null; pkill -P $SH 2> /dev/null; rm -rf "$T"' EXIT
for i in $(seq 50); do C=$(pgrep -P $SH sleep | head -1); [ -n "$C" ] && break; sleep 0.1; done
python3 - "$NS" "$C" "$T/st.log" <<'PY'
import importlib.util, sys
sp = importlib.util.spec_from_file_location('ns', sys.argv[1]); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m)
m.linux_stacks({int(sys.argv[2]): (0.0, 'sleep')}, sys.argv[3])
PY
o=$(cat "$T/st.log" 2> /dev/null)
ck "① 记命令行（sleep 号 ${C:-没找到}）" 'grep -qx "命令行: sleep 30" <<< "$o"'
ck "② 记父进程号 ${SH}" 'grep -qE "^PPid:[[:space:]]+$SH\$" <<< "$o"'
ck "③ 状态行照旧" 'grep -q "^State:" <<< "$o"'
[ $bad = 0 ] && echo "nostall Linux 取证单测全过" || { echo "nostall Linux 取证单测有不通"; sed 's/^/    /' <<< "$o" | head -12; exit 1; }
