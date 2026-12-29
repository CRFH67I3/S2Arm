#!/bin/bash
# 门禁覆盖：runtime/src/*.c runtime/src/*.h runtime/src/*.inc runtime/include/*.h graphics/nvn/*.c graphics/nvn/*.h graphics/nvn/*.inc android/native/*.c android/native/*.h android/native/*.inc android/native/*.cpp platform/*.h tools/linux_host_lint.py tools/linux_host_baseline.tsv
# Linux 手机宿主分支守卫单测（tools/linux_host_lint.py，约 1 秒）：bash tests/linux_host_lint_test.sh
# 期望（按规则手写）：
#   ① 全仓共用代码 0 处新写的裸 __ANDROID__ 条件、0 个用 S2A_LINUX_HOST 却没包含头的文件
#   ② 正对照：#ifdef / defined() && / !defined() / 两个平台宏手写并列四种写法 4 行全报；S2A_LINUX_HOST（带头）、
#      标了「只给安卓」、注释里的、非条件行共 4 行不报
#   ③ 用 S2A_LINUX_HOST 没包含头的文件报 1 条；包含了报 0 条
set -u; H=$(cd "$(dirname "$0")/.." && pwd); T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; bad=0
ck() { if eval "$2"; then echo "通 $1"; else echo "不通 $1"; bad=1; fi; }
cd "$H" || exit 1
o=$(python3 tools/linux_host_lint.py 2>/dev/null); r=$?
ck "① 全仓新写的裸 __ANDROID__ 条件 0 处（rc=${r}，命中：${o:0:300}）" '[ "$r" = 0 ] && [ -z "$o" ]'
cat > "$T/bad.c" <<'X'
#ifdef __ANDROID__
#endif
#if defined(__ANDROID__) && defined(__aarch64__)
#elif !defined(__ANDROID__)
#endif
#if defined(__ANDROID__) || defined(__linux__)
#endif
X
cat > "$T/good.c" <<'X'
#include "../runtime/include/s2a_linux_host.h"
#if S2A_LINUX_HOST
#endif
#ifdef __ANDROID__   // 只给安卓：NDK 日志接口
#endif
// #ifdef __ANDROID__
static const int k = __ANDROID__;
X
printf '#if S2A_LINUX_HOST\n#endif\n' > "$T/noinc.c"
nb=$(python3 tools/linux_host_lint.py "$T/bad.c" | grep -c .); ng=$(python3 tools/linux_host_lint.py "$T/good.c" | grep -c .)
ck "② 正对照：裸写法 4 行全报（报 ${nb}）、合规写法 0 行报（报 ${ng}）" '[ "$nb" = 4 ] && [ "$ng" = 0 ]'
ni=$(python3 tools/linux_host_lint.py "$T/noinc.c" | grep -c "没直接 #include"); nj=$(python3 tools/linux_host_lint.py "$T/good.c" | grep -c "没直接 #include")
ck "③ 用 S2A_LINUX_HOST 没包含头报 1 条（报 ${ni}）、包含了报 0 条（报 ${nj}）" '[ "$ni" = 1 ] && [ "$nj" = 0 ]'
[ $bad = 0 ] && echo "linux_host_lint 单测全过" || { echo "linux_host_lint 单测有不通"; exit 1; }
