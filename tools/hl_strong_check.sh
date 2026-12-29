#!/bin/bash
# 生产链接后核：宿主阻塞原语的慢路径（s2a_core_hl_begin / s2a_core_hl_end）落在 runtime/src/thread.c 的强定义上（D-E2KY 12-27）。
# runtime/include/s2a_hlock.h 给它们留了弱缺省（= 不放核，给不链线程层的单测用）。生产程序里要是弱缺省胜出，
#   游戏线程在宿主锁上又会持核阻塞（每核一条下停图），单测照样绿——所以每个宿主产物链完当场核，不是强定义就红。
# 用法：bash tools/hl_strong_check.sh <链好的程序>…   → 退出 0 过、1 红（找不到符号也红：要么没链进线程层、要么符号表被剥了，都核不了）
set -u
bad=0
for b in "$@"; do
  [ -f "$b" ] || { echo "🔴 hl_strong_check：没有这个产物 $b"; bad=1; continue; }
  t=$(nm -m "$b" 2>&1) || { echo "🔴 hl_strong_check：nm 读不了 ${b}：${t:0:200}"; bad=1; continue; }
  for s in _s2a_core_hl_begin _s2a_core_hl_end; do
    l=$(grep -E "[[:space:]]${s}\$" <<< "$t" | grep -v "(undefined)")
    if [ -z "$l" ]; then echo "🔴 hl_strong_check：$b 里没有 ${s} 的定义（没链进线程层，或符号表被剥）"; bad=1
    elif grep -q "weak" <<< "$l"; then echo "🔴 hl_strong_check：$b 的 ${s} 是弱缺省（s2a_hlock.h，不放核），没落到 thread.c 的强定义：${l}"; bad=1
    else echo "hl_strong_check：$b ${s} 强定义（${l}）"; fi
  done
done
exit $bad
