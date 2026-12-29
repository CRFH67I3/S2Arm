#!/bin/bash
# 原生层单测组之间不许互为先决目标（12-28）：bash tests/runtime_group_deps_test.sh
# 门禁覆盖：runtime/gate.sh runtime/tests/mk/*.mk runtime/build.mk Makefile */build.mk
# runtime/gate.sh 每组单独起一个 make native-test-<组>、多组并行在同一棵树里跑。某组目标把别的组的目标列成先决（12-24 起
#   native-test-nvn_replay: native-test-rp_xqueue），那组的配方就会在两个 make 里同时跑：一边重链 build/tests/t_rp_xqueue、另一边正要执行它，
#   报「timeout: build/tests/t_rp_xqueue: No such file or directory」、make Error 127（12-26 进不稳定隔离表、12-28 又退回一支只改头文件守卫的支）。
#   每组都单独进门禁，组目标之间的依赖只会让同一配方并行跑两遍。核法：
#   ① Linux / Mac 两边 make 数据库（make -pn S2A_UNAME=…）里，native-test-<组> 的先决目标没有别的 native-test-<组>
#   ② 判法自己的对照：另加一份临时分片写进 native-test-zz_a: native-test-zz_b → 点名这一条
# 期望值不跑被测实现：直接取 make 数据库里的规则行
set -u; H=$(cd "$(dirname "$0")/.." && pwd); cd "$H" || exit 1; bad=0
ck() { if eval "$2"; then echo "通 $1"; else echo "不通 $1"; bad=1; fi; }
edges() {   # edges <平台> [额外 make 参数…]：打每一条「组目标 → 别的组目标」，一行一条
  local u=$1; shift
  make -pn S2A_UNAME="$u" "$@" 2> /dev/null | awk '/^native-test-[a-z_0-9]+:/ { t = $1; sub(/:.*/, "", t); for (i = 2; i <= NF; i++) if ($i ~ /^native-test-[a-z_0-9]+$/ && $i != t) print t " → " $i }' | sort -u
}
n=$(make -pn S2A_UNAME=Darwin 2> /dev/null | grep -cE '^native-test-[a-z_0-9]+:')
ck "make 数据库取得到（Mac 组目标规则 ${n} 条）" '[ "$n" -gt 100 ]'
for u in Linux Darwin; do
  e=$(edges "$u")
  ck "① ${u}：组目标之间没有先决依赖（$(grep -c . <<< "$e") 条${e:+：$(tr '\n' ' ' <<< "$e")}）" '[ -z "$e" ]'
done
T=$(mktemp -d) || exit 1; trap 'rm -rf "$T"' EXIT
printf '.PHONY: native-test-zz_a native-test-zz_b\nnative-test-zz_b:\n\t@true\nnative-test-zz_a: native-test-zz_b\n\t@true\n' > "$T/neg.mk"
e=$(edges Darwin -f Makefile -f "$T/neg.mk")
ck "② 对照：临时分片里的 native-test-zz_a → native-test-zz_b 被点名" 'grep -qx "native-test-zz_a → native-test-zz_b" <<< "$e"'
[ $bad = 0 ] && echo "期望 全部通 → 真结果 全部通" || echo "期望 全部通 → 真结果 有不通"
exit $bad
