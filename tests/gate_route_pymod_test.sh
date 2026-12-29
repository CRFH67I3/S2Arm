#!/bin/bash
# 门禁只看：tools/gate_route.py
# 门禁键「Python 模块解析」单测（tools/gate_route.py py_mod_cover，临时仓库、合成脚本，约 1 秒）：bash tests/gate_route_pymod_test.sh
# 12-26：单测 clonedir_exfat_test 的键只有 tests/clonedir_exfat_test.sh + tools/clonedir.py——它 -m unittest tests.clonedir_exfat_test 跑的 .py 不在，
#   PYTHONPATH=pack/jobs 引进的目录也不在；12-15 pack/jobs/tests 加了 __init__.py（常规包抢走 tests.X），键不变，旧绿沿用 11 天。
# 期望（按 Python 模块查找规则手写，不跑被测实现推；键 = 覆盖面里各文件内容的摘要）：
#   ① sh 里 PYTHONPATH=pack/jobs:tools python3 -m unittest tests.foo_test：tests/foo_test.py、pack/jobs/tests/__init__.py 都进键
#   ② 改 pack/jobs/tests/__init__.py 的内容 → 键变；按改动路由也选中这支单测
#   ③ 同一行不带 PYTHONPATH 的单测（y_test）：pack/jobs/tests/__init__.py 不进它的键（只按真搜索目录列，不是全仓 __init__.py）
#   ④ 今天不存在的候选也交出去：z_test 的 PYTHONPATH=lib 下没有 lib/tests 包，lib/tests/__init__.py 在通配里（以后有人加，增量探针命中重算）
#   ⑤ .py 里 sys.path.insert(0, str(ROOT / "lib/x")) 后 import mod、from pkg.sub import thing：lib/x/mod.py、pkg/__init__.py、pkg/sub.py 进键
#   ⑥ 标准库 import os / json 不列候选（不出 os.py、json/__init__.py）
set -u; H=$(cd "$(dirname "$0")/.." && pwd); T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; bad=0
ck() { if [ "$2" = "$3" ]; then echo "通 $1：期望 $3 → 真结果 $2"; else echo "不通 $1：期望 $3 → 真结果 $2"; bad=1; fi; }
R=$T/r; mkdir -p $R/tools $R/tests $R/pack/jobs/tests $R/lib/x $R/pkg; cd $R || exit 1; git init -q
cp "$H/tools/gate_route.py" tools/; printf '# 合成路由表\nios\truntime/\n' > tools/gate_route.tsv
printf 'import unittest\n' > tests/foo_test.py
printf '"""出包单测包"""\n' > pack/jobs/tests/__init__.py
printf 'X = 1\n' > lib/x/mod.py; : > pkg/__init__.py; printf 'thing = 1\n' > pkg/sub.py
printf '#!/bin/bash\ncd "$R" && PYTHONPATH=pack/jobs:tools python3 -m unittest tests.foo_test\n' > tests/x_test.sh
printf '#!/bin/bash\npython3 -m unittest tests.foo_test\n' > tests/y_test.sh
printf '#!/bin/bash\nPYTHONPATH="$H/lib" python3 -m unittest tests.foo_test\n' > tests/z_test.sh
printf 'import os, json, sys\nfrom pathlib import Path\nROOT = Path(__file__).resolve().parents[1]\nsys.path.insert(0, str(ROOT / "lib/x"))\nimport mod\nfrom pkg.sub import thing\n' > tests/p_test.py
git add -A && git -c user.email=t@t -c user.name=t commit -qm fixture
cov() {   # 单测 → 键文件（一行一个）/ 通配（--globs）/ 键摘要（--key）
  python3 - "$@" <<'PY'
import hashlib, sys
sys.path.insert(0, "tools"); import gate_route as gr
files, by_name = gr.index(); seen, globs, _ = gr.test_cover(sys.argv[1], files, by_name, full=True)
mode = sys.argv[2] if len(sys.argv) > 2 else ""
if mode == "--key": print(hashlib.sha1(b"".join(f.encode() + b"\0" + open(f, "rb").read() for f in sorted(seen))).hexdigest())
else: print("\n".join(sorted(globs if mode == "--globs" else seen)))
PY
}
has() { grep -qxF "$2" <<< "$1" && echo 有 || echo 无; }
c=$(cov tests/x_test.sh)
ck "① x_test 的键里有 tests/foo_test.py" "$(has "$c" tests/foo_test.py)" 有
ck "① x_test 的键里有 PYTHONPATH 上的 pack/jobs/tests/__init__.py" "$(has "$c" pack/jobs/tests/__init__.py)" 有
k0=$(cov tests/x_test.sh --key); printf 'import os\n' >> pack/jobs/tests/__init__.py; k1=$(cov tests/x_test.sh --key)
ck "② 改 pack/jobs/tests/__init__.py 后 x_test 的键变了" "$([ "$k0" != "$k1" ] && echo 变 || echo 没变)" 变
git checkout -q -- pack/jobs/tests/__init__.py
sel=$(python3 tools/gate_route.py tests pack/jobs/tests/__init__.py | tr '\n' ' ' | sed 's/ $//')
ck "② 按改动路由：改 pack/jobs/tests/__init__.py 选中 x_test（不选 y_test）" "$sel" "tests/x_test.sh"
ck "③ y_test（不带 PYTHONPATH）的键里没有 pack/jobs/tests/__init__.py" "$(has "$(cov tests/y_test.sh)" pack/jobs/tests/__init__.py)" 无
ck "④ z_test：今天不存在的 lib/tests/__init__.py 在通配里" "$(has "$(cov tests/z_test.sh --globs)" lib/tests/__init__.py)" 有
c=$(cov tests/p_test.py)
ck "⑤ p_test 键里有 sys.path 引进的 lib/x/mod.py" "$(has "$c" lib/x/mod.py)" 有
ck "⑤ p_test 键里有 pkg/__init__.py" "$(has "$c" pkg/__init__.py)" 有
ck "⑤ p_test 键里有 pkg/sub.py" "$(has "$c" pkg/sub.py)" 有
g=$(cov tests/p_test.py --globs)
ck "⑥ 标准库不列候选（os.py / json/__init__.py 都不在通配里）" "$(has "$g" os.py)$(has "$g" json/__init__.py)$(has "$g" tests/os.py)" 无无无
[ $bad = 0 ] && echo "门禁键 Python 模块解析单测全过" || { echo "【红】门禁键 Python 模块解析单测不通"; exit 1; }
