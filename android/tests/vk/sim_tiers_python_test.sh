#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
# 门禁：sim_tiers.sh 建 profiles 层时查模块和建层用同一个解释器（/usr/bin/python3），不跟 PATH 走。不要 Vulkan，任何系统都能跑。
# 起因：重活分流的远端 PATH 把一个不带系统包的 venv 排在最前，sim_tiers 按 PATH 找的 python3 里没有 pyparsing，报「环境不齐」，
#   可系统 python（apt 装了 python3-jsonschema python3-pyparsing）是齐的。期望手写：
# ① PATH 最前是缺模块的 venv、建层解释器有模块 → 查模块这段过（退 0）
# ② 建层解释器缺模块 → 退 75，提示里点名这个解释器；③ 建层解释器不存在 → 退 75
# ④ 建层的 cmake 用的是同一个解释器（-D Python3_EXECUTABLE="$layer_py"），且缺省就是 /usr/bin/python3
# ⑤ 负对照：改回旧写法（python3 -c … 按 PATH 找）→ ① 的环境退 75（venv 排在前面时的原现象），说明单测抓得住
set -u
here=$(cd "$(dirname "$0")" && pwd); src=$here/sim_tiers.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; bad=0
ck() { if eval "$2"; then echo "通 $1"; else echo "不通 $1"; bad=1; fi; }
# 假解释器：只认查模块那一句；有模块 → 0，没有 → 1
mkpy() { mkdir -p "$(dirname "$1")"; printf '#!/bin/sh\n[ "$1" = -c ] && case "$2" in *"import jsonschema, pyparsing"*) exit %s;; esac\nexit 0\n' "$2" > "$1"; chmod +x "$1"; }
mkpy "$T/venv/bin/python3" 1; mkpy "$T/sys/python3" 0; mkpy "$T/sysbad/python3" 1
# 从 sim_tiers 抽「建层解释器」这一段：layer_py= 那行到查模块那行
blk=$(sed -n '/^    layer_py=/,/import jsonschema, pyparsing/p' "$src")
ck "抽到查模块段（$(printf '%s\n' "$blk" | grep -c .) 行）" '[ -n "$blk" ] && grep -q "\"\$layer_py\" -c" <<< "$blk"'
run() { PATH="$T/venv/bin:$PATH" S2A_VK_LAYER_PYTHON="$1" bash -c 'env_missing() { echo "【环境不齐】$*" >&2; exit 75; }; '"${2:-$blk}"'; echo 查模块过' 2>&1; }
o=$(run "$T/sys/python3"); r=$?; ck "① venv 在 PATH 最前缺模块、建层解释器齐 → 过（退 ${r}：${o}）" '[ $r = 0 ] && grep -q 查模块过 <<< "$o"'
o=$(run "$T/sysbad/python3"); r=$?; ck "② 建层解释器缺模块 → 退 75、点名它（退 ${r}：${o}）" '[ $r = 75 ] && grep -qF "$T/sysbad/python3" <<< "$o"'
o=$(run "$T/nope/python3"); r=$?; ck "③ 建层解释器不存在 → 退 75（退 ${r}：${o}）" '[ $r = 75 ]'
ck "④ 缺省解释器是 /usr/bin/python3" 'grep -qF "layer_py=\${S2A_VK_LAYER_PYTHON:-/usr/bin/python3}" "$src"'
ck "④ 建层 cmake 带 -D Python3_EXECUTABLE=\"\$layer_py\"" 'grep "cmake -S . -B build" "$src" | grep -qF -- "-D Python3_EXECUTABLE=\"\$layer_py\""'
echo '【负对照开始】'
old="python3 -c 'import jsonschema, pyparsing' 2>/dev/null || env_missing \"构建 profiles 层缺 Python 模块\""
o=$(run "$T/sys/python3" "$old"); r=$?
echo '【负对照结束】'
ck "⑤ 负对照：旧写法按 PATH 找到缺模块的 venv → 退 75（退 ${r}）" '[ $r = 75 ]'
[ $bad = 0 ] && echo "sim_tiers 建层解释器单测全过" || { echo "sim_tiers 建层解释器单测有不通"; exit 1; }
