#!/bin/bash
# 门禁覆盖：graphics/nvn/gfx/nvn/* graphics/nvn/host/* graphics/nvn/*.c graphics/nvn/*.m graphics/nvn/*.inc runtime/include/s2a_hlock.h tools/hlock_lint.py
# 游戏线程路径上的宿主阻塞原语门禁（tools/hlock_lint.py，D-E2KY 12-27）：bash tests/hlock_lint_test.sh
# A 段（合成文件，期望按规则手写）：
#   ① 苹果直连路径里直接调 pthread_mutex_lock / os_unfair_lock_lock / pthread_cond_wait / usleep / dispatch_sync / [cb waitUntilCompleted] → 退出 1，6 处全点名
#   ② 同样的写法改成 hl_* → 退出 0
#   ③ 注释里、字符串里出现原语名 → 不报；pthread_mutex_unlock / pthread_mutex_trylock / sched_yield 不是阻塞原语 → 不报
#   ④ 原样调的行写「hl:raw 理由」→ 不报；只写「hl:raw」没理由 → 报
#   ⑤ 范围：gfx/vk、gfx/gl、replay、tests 下的同样写法不扫（不在苹果直连路径上）
# B 段：真仓库扫一遍，退出 0 才过
set -u; H=$(cd "$(dirname "$0")/.." && pwd); T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; bad=0
ck() { if eval "$2"; then echo "通 $1"; else echo "不通 $1"; bad=1; fi; }
L="python3 $H/tools/hlock_lint.py"
R=$T/r; mkdir -p $R/graphics/nvn/gfx/nvn $R/graphics/nvn/gfx/vk $R/graphics/nvn/replay $R/graphics/nvn/tests; git init -q -b main $R
cat > $R/graphics/nvn/gfx/nvn/bad.m <<'EOF'
static void f(void) {
    pthread_mutex_lock(&g_mu);
    os_unfair_lock_lock(&g_ul);
    while (!g_ok) pthread_cond_wait(&g_cv, &g_mu);
    usleep(1000);
    dispatch_sync(g_q, ^{ g_n++; });
    [cb commit]; [cb waitUntilCompleted];
}
EOF
cat > $R/graphics/nvn/gfx/nvn/good.m <<'EOF'
static void f(void) {
    hl_mutex_lock(&g_mu);
    hl_unfair_lock(&g_ul);
    while (!g_ok) hl_cond_wait(&g_cv, &g_mu);
    hl_usleep(1000);
    hl_dispatch_sync(g_q, ^{ g_n++; });
    [cb commit]; hl_cb_wait(cb);
}
EOF
cat > $R/graphics/nvn/gfx/nvn/text.c <<'EOF'
// 以前这里 pthread_mutex_lock(&m) 会持核阻塞
/* usleep(10) 也是
   pthread_cond_wait(&c, &m) 多行注释 */
static const char *k = "pthread_mutex_lock(&m)";
static void g(void) { pthread_mutex_unlock(&m); if (!pthread_mutex_trylock(&m)) pthread_mutex_unlock(&m); sched_yield(); }
EOF
cat > $R/graphics/nvn/gfx/nvn/raw.c <<'EOF'
static void h(void) { pthread_mutex_lock(&m);   // hl:raw 只在启动时的宿主线程上跑
}
static void i(void) { pthread_mutex_lock(&m);   // hl:raw
}
EOF
for d in gfx/vk replay tests; do printf 'static void f(void) { pthread_mutex_lock(&m); usleep(1); }\n' > $R/graphics/nvn/$d/x.c; done
git -C $R add -A
o=$(cd $R && $L graphics/nvn/gfx/nvn/bad.m); r=$?
ck "① 直接调 6 种原语：退出 ${r}（期望 1）、点名第 2–7 行（$(grep -c 'bad.m:' <<< "$o") 处）" '[ $r = 1 ] && for n in 2 3 4 5 6 7; do grep -q "bad.m:$n:" <<< "$o" || exit 1; done'
o=$(cd $R && $L graphics/nvn/gfx/nvn/good.m); r=$?; ck "② 改走 hl_*：退出 ${r}（期望 0）" '[ $r = 0 ]'
o=$(cd $R && $L graphics/nvn/gfx/nvn/text.c); r=$?; ck "③ 注释 / 字符串 / 非阻塞调用：退出 ${r}（期望 0；输出 ${o:0:200}）" '[ $r = 0 ]'
o=$(cd $R && $L graphics/nvn/gfx/nvn/raw.c); r=$?; ck "④ hl:raw 带理由放行、不带理由照报：退出 ${r}（期望 1、只点名第 3 行）" '[ $r = 1 ] && grep -q "raw.c:3:" <<< "$o" && ! grep -q "raw.c:1:" <<< "$o"'
o=$($L --repo $R); r=$?
ck "⑤ 全仓扫：vk / replay / tests 下的不扫，只点名 bad.m 6 处与 raw.c 第 3 行（输出 $(grep -c ':[0-9]*:' <<< "$o") 处）" \
   '[ $r = 1 ] && [ "$(grep -c ":[0-9]*:" <<< "$o")" = 7 ] && ! grep -q "gfx/vk\|replay/\|tests/x.c" <<< "$o"'
o=$($L --repo $H); r=$?; ck "B 真仓库：退出 ${r}（期望 0；$(tail -1 <<< "$o")）" '[ $r = 0 ]'
[ $bad = 0 ] && echo "✓ hlock_lint" || echo "✗ hlock_lint"
exit $bad
