#!/bin/bash
# 门禁覆盖：tools/hl_strong_check.sh runtime/include/s2a_hlock.h runtime/build.mk
# 生产链接核（tools/hl_strong_check.sh，D-E2KY 12-27）：bash tests/hl_strong_check_test.sh
# 合成三个小程序，都包含真的 runtime/include/s2a_hlock.h（带弱缺省）并调 hl_mutex_lock。期望按规则手写：
#   ① 同一次链接里还有强定义（= 宿主链进 thread.c）→ 退出 0，两个符号都报「强定义」
#   ② 只有头里的弱缺省（= 没链进线程层）→ 退出 1，点名 _s2a_core_hl_begin 是弱缺省
#   ③ ① 的程序被 strip 剥了符号表 → 退出 1（核不了也红）
#   ④ 强定义的程序跑一次争用：放核走强定义（返回值 7 可见），弱缺省的同样跑法返回 0
set -u; [ "$(uname -s)" = Darwin ] || { echo "hl_strong_check：要 macOS（nm -m），本机 $(uname -s) 没跑（环境未就绪）"; exit 75; }
H=$(cd "$(dirname "$0")/.." && pwd); T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; bad=0
ck() { if eval "$2"; then echo "通 $1"; else echo "不通 $1"; bad=1; fi; }
cat > $T/use.c <<'C'
#include "s2a_hlock.h"
#include <stdio.h>
static pthread_mutex_t m = PTHREAD_MUTEX_INITIALIZER;
int main(void) { int r = s2a_core_hl_begin(); s2a_core_hl_end(r); printf("%d\n", r); hl_mutex_lock(&m); pthread_mutex_unlock(&m); return 0; }
C
printf 'int s2a_core_hl_begin(void) { return 7; }\nvoid s2a_core_hl_end(int r) { (void)r; }\n' > $T/strong.c
clang -I$H/runtime/include -o $T/strong $T/use.c $T/strong.c && clang -I$H/runtime/include -o $T/weak $T/use.c || { echo "✗ hl_strong_check：合成程序编不出"; exit 1; }
cp $T/strong $T/stripped && strip $T/stripped
o=$(bash $H/tools/hl_strong_check.sh $T/strong); r=$?; ck "① 有强定义：退出 ${r}（期望 0），强定义 $(grep -c 强定义 <<< "$o") / 2" '[ $r = 0 ] && [ "$(grep -c 强定义 <<< "$o")" = 2 ]'
o=$(bash $H/tools/hl_strong_check.sh $T/weak); r=$?; ck "② 只有弱缺省：退出 ${r}（期望 1、点名 _s2a_core_hl_begin 弱缺省）" '[ $r = 1 ] && grep -q "_s2a_core_hl_begin 是弱缺省" <<< "$o"'
o=$(bash $H/tools/hl_strong_check.sh $T/stripped); r=$?; ck "③ 剥了符号表：退出 ${r}（期望 1）" '[ $r = 1 ]'
a=$($T/strong); b=$($T/weak); ck "④ 实跑：强定义返回 ${a}（期望 7）、弱缺省返回 ${b}（期望 0）" '[ "$a" = 7 ] && [ "$b" = 0 ]'
[ $bad = 0 ] && echo "✓ hl_strong_check" || echo "✗ hl_strong_check"
exit $bad
