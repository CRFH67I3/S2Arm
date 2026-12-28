#!/bin/bash
# 门禁覆盖：tools/public_repo_scan.py
# 私有规则按目标仓生效（repos 字段）：bash tests/public_repo_scan_repo_scope_test.sh
#   规则行写了 "repos": [仓名…] → 只在被扫仓库的 origin 远端仓名（地址最后一段去掉 .git，不分大小写）在列表里时判；
#   不写 repos 的规则照旧对所有仓判；读不到 origin 远端（没配远端）→ 照判（宁拦不漏）。
#   期望按规则手写：同一条提交（说明 + 新增行都带词）在 origin=…/S2Arm.git 的仓里说明扫描、增量扫描都退 1；
#   在 origin=…/Other.git 的仓里两种都退 0；没有远端的仓照拦；不带 repos 的规则在 Other 仓里照拦
set -u; H=$(cd "$(dirname "$0")/.." && pwd); T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; bad=0
ck() { if eval "$2"; then echo "通 $1"; else echo "不通 $1"; bad=1; fi; }
PRIV=$T/private_rules.json; export S2A_PRIVATE_SCAN_RULES=$PRIV
python3 - "$PRIV" <<'PYX'
import json, sys
json.dump({"version": 1, "content_rules": [
    {"id": "scoped_word", "category": "internal_name", "regex": "Zqxwv", "repos": ["S2Arm"]},
    {"id": "global_word", "category": "internal_name", "regex": "Kjhgq"}]}, open(sys.argv[1], "w", encoding="utf-8"))
PYX
mk() {   # mk <目录> <origin 地址，空=不配远端> <词>
  local r=$T/$1
  git init -q -b main "$r"; mkdir -p "$r/tools"; cp "$H/tools/public_repo_scan_rules.json" "$r/tools/"; echo a > "$r/a"
  git -C "$r" -c user.name=t -c user.email=t@t add -A; git -C "$r" -c user.name=t -c user.email=t@t commit -qm base
  [ -n "$2" ] && git -C "$r" remote add origin "$2"
  printf 'x = "%s"\n' "$3" > "$r/b.py"
  git -C "$r" -c user.name=t -c user.email=t@t add -A; git -C "$r" -c user.name=t -c user.email=t@t commit -qm "feat: $3 接入"
}
M() { python3 "$H/tools/public_repo_scan.py" --repo "$T/$1" --ref HEAD --path . --messages HEAD~1 > /dev/null 2>&1; echo $?; }
B() { python3 "$H/tools/public_repo_scan.py" --repo "$T/$1" --ref HEAD --path . --base HEAD~1 --format gate > /dev/null 2>&1; echo $?; }
mk arm https://github.com/someone/S2Arm.git Zqxwv
mk other https://github.com/someone/Other.git Zqxwv
mk bare '' Zqxwv
mk otherg https://github.com/someone/Other Kjhgq
m=$(M arm); b=$(B arm); ck "目标仓 S2Arm：说明扫描退 1、增量扫描退 1（读到 ${m} / ${b}）" '[ "$m" = 1 ] && [ "$b" = 1 ]'
m=$(M other); b=$(B other); ck "目标仓 Other：限 S2Arm 的规则不判，说明 / 增量都退 0（读到 ${m} / ${b}）" '[ "$m" = 0 ] && [ "$b" = 0 ]'
m=$(M bare); b=$(B bare); ck "没配远端：照判，说明 / 增量都退 1（读到 ${m} / ${b}）" '[ "$m" = 1 ] && [ "$b" = 1 ]'
m=$(M otherg); b=$(B otherg); ck "不带 repos 的规则在 Other 仓照判，说明 / 增量都退 1（读到 ${m} / ${b}）" '[ "$m" = 1 ] && [ "$b" = 1 ]'
exit $bad
