#!/bin/bash
# 门禁覆盖：*.sh *.py *.yml Makefile
# 同名 tests 包遮挡扫描（tools/tests_shadow_lint.py，约 1 秒）：bash tests/tests_shadow_lint_test.sh
# 12-26 clonedir_exfat_test：PYTHONPATH=pack/jobs:tools 下 python3 -m unittest tests.clonedir_exfat_test 解析到 pack/jobs/tests（12-15 起是常规包），
#   找不到模块、rc=1、0 秒、一个用例没跑，12-15 到 12-26 没人发现。期望（按导入规则手写，不跑被测实现算）：
#   ① 全仓：按模块名调仓根单测的地方 ≥ 1 处（射程），被遮住 0 处
#   ② 正对照：夹具仓（仓根 tests/ 无 __init__.py，pack/jobs/tests/__init__.py 是常规包）里 PYTHONPATH=pack/jobs 的那行报红、退 1
#   ③ 负对照：同一夹具不带 PYTHONPATH 的那行、注释行、调仓根没有的模块名，都不报
#   ④ 真实旧写法：修复前的 clonedir_exfat_test.sh 那一行（0b8178c54 的父提交）放进本仓工作区副本里，必须报红
set -u; H=$(cd "$(dirname "$0")/.." && pwd) || exit 1
T=$(mktemp -d "${TMPDIR:-/tmp}/tshadow.XXXXXX") || exit 1; trap 'rm -rf "$T"' EXIT
F=0; ck() { if eval "$2"; then echo "  通 $1"; else echo "  不通 $1"; F=1; fi; }
o=$(cd "$H" && python3 tools/tests_shadow_lint.py . 2>&1); r=$?
n=$(sed -n 's/^按模块名调仓根单测 \([0-9]*\) 处.*/\1/p' <<< "$o")
ck "① 全仓 rc=0、射程 ${n:-?} 处 ≥ 1（${o##*$'\n'}）" '[ $r = 0 ] && [ "${n:-0}" -ge 1 ]'
[ $r = 0 ] || printf '%s\n' "$o"
echo "【负对照开始】"
R=$T/repo; mkdir -p $R/tests $R/pack/jobs/tests $R/tools; cp "$H/tools/tests_shadow_lint.py" $R/tools/
printf 'import unittest\nclass A(unittest.TestCase):\n    def test_a(self): pass\n' > $R/tests/foo_test.py
: > $R/pack/jobs/tests/__init__.py
printf '#!/bin/bash\ncd "$R" && PYTHONPATH=pack/jobs:tools python3 -m unittest tests.foo_test\n' > $R/tests/bad_test.sh
printf '#!/bin/bash\npython3 -B -m unittest tests.foo_test\n# PYTHONPATH=pack/jobs python3 -m unittest tests.foo_test\npython3 -m unittest tests.nope_test\n' > $R/tests/good_test.sh
(cd $R && git init -q && git add -A) || exit 1
o=$(cd $R && python3 tools/tests_shadow_lint.py . 2>&1); r=$?
ck "② 正对照 bad_test.sh:2 报红、rc=1（rc=${r}）" '[ $r = 1 ] && grep -Fq "【红】tests/bad_test.sh:2: tests.foo_test 解析到 pack/jobs/tests" <<< "$o"'
ck "③ 负对照 good_test.sh 一处不报（共 $(grep -c "【红】" <<< "$o") 处红）" '! grep -Fq "good_test.sh" <<< "$o" && [ "$(grep -c "【红】" <<< "$o")" = 1 ]'
# ④ 真实旧写法：本仓 tracked 文件的副本（clone --shared 到 T），把修复前那一行写回 clonedir_exfat_test.sh
if git -C "$H" cat-file -e 0b8178c54~1 2> /dev/null; then
  git clone -q --shared "$H" $T/real 2> /dev/null && git -C $T/real checkout -q --detach "$(git -C "$H" rev-parse HEAD)" \
    && git -C "$H" show 0b8178c54~1:tests/clonedir_exfat_test.sh > $T/real/tests/clonedir_exfat_test.sh
  o=$(cd $T/real && python3 tools/tests_shadow_lint.py . 2>&1); r=$?
  ck "④ 修复前 clonedir 那行报红（rc=${r}）" '[ $r = 1 ] && grep -Fq "tests/clonedir_exfat_test.sh:7: tests.clonedir_exfat_test 解析到 pack/jobs/tests" <<< "$o"'
else
  echo "  略过 ④：本检出没有 0b8178c54（浅克隆）"
fi
echo "【负对照结束】"
[ $F = 0 ] && echo "同名 tests 包遮挡扫描单测全过" || { echo "【红】同名 tests 包遮挡扫描单测不通"; exit 1; }
