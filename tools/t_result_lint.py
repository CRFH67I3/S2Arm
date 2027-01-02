#!/usr/bin/env python3
"""原生 / 图形单测结论行静态检查（11-07 维护者：一晚两支——warm-bump、buf-reg-scalable——单测全过、只因没打「✓ t_」被原生门禁判红）。
本支新增或改动的 runtime/tests/**/t_*.c|m、graphics/nvn/tests/**/t_*.c|m，必须能静态看出会打结论行，任一即可：
  ① 源码里有字面「✓ t_<名>」；② 用共用宏 S2A_T_RESULT("t_<名>", …)（runtime/include/s2a_t_result.h）；
  ③ 源码里有「"✓"」字面（三元式 bad ? "✗" : "✓"）且格式串里有 t_<名>；④ runtime/ 或 graphics/ 下某个 .mk 里 echo「✓ t_<名>」
找不到 → 打「<文件>: 没有门禁结论行…」并退 1。没改到的老文件不查。
基准不存在 / 与 HEAD 找不到分叉点 → 当场退 1 并写明基准与 HEAD（不再退回去扫全仓，12-29）。
  python3 tools/t_result_lint.py [--base <提交>]（缺省 origin/main）；--files <文件…> 只查给的（单测用）"""
import os, re, subprocess, sys

PAT = re.compile(r'^(runtime/tests|graphics/nvn/tests)/(.*/)?t_[^/]*\.(c|m)$')


class NoBase(Exception):
    pass


def git(*a):
    return subprocess.run(['git', *a], capture_output=True, text=True)


def changed(base):
    """本支相对基准改到的单测。基准不存在、或与 HEAD 找不到分叉点 → NoBase（12-29：原先静默退回两点 diff，
    基准是别的历史时把全仓几百个老单测都当改动查、误报；基准不存在时查 0 个照样判过——基准错了要直说）"""
    head = git('rev-parse', '--short=10', 'HEAD').stdout.strip() or '?'
    b = git('rev-parse', '--verify', '-q', '--short=10', f'{base}^{{commit}}')
    if b.returncode:
        raise NoBase(f'基准 {base} 不存在（HEAD {head}），核不了本支改了哪些单测：先 git fetch 对齐公开仓 main，或 --base <main 提交>')
    if git('merge-base', base, 'HEAD').returncode:
        raise NoBase(f'基准 {base}（{b.stdout.strip()}）与 HEAD（{head}）找不到分叉点（不是同一段历史），核不了本支改了哪些单测：'
                     f'先把基准对齐公开仓 main（git fetch），或 --base <main 提交>')
    r = git('diff', '--name-only', '--diff-filter=AMR', f'{base}...HEAD')
    if r.returncode:
        raise NoBase(f'git diff {base}...HEAD 失败（HEAD {head}）：{r.stderr.strip()[:200]}')
    return [f for f in r.stdout.split('\n') if PAT.match(f)]


def mk_text():
    out = []
    for top in ('runtime', 'ios', 'graphics', 'translator'):
        for dp, _, fn in os.walk(top):
            for f in fn:
                if f.endswith('.mk'):
                    try: out.append(open(os.path.join(dp, f), encoding='utf-8', errors='replace').read())
                    except OSError: pass
    return '\n'.join(out)


def ok(path, mk):
    name = os.path.splitext(os.path.basename(path))[0]
    try: src = open(path, encoding='utf-8', errors='replace').read()
    except OSError: return True   # 删了 / 改名走掉的不查
    return (f'✓ {name}' in src or re.search(r'S2A_T_RESULT\(\s*"' + re.escape(name) + r'"', src) is not None
            or ('"✓' in src and name in src) or f'✓ {name}' in mk)


def main(a):
    base = a[a.index('--base') + 1] if '--base' in a else 'origin/main'
    try:
        fs = a[a.index('--files') + 1:] if '--files' in a else changed(base)
    except NoBase as e:
        print(f't_result_lint：🔴 {e}')
        return 1
    mk = mk_text(); bad = [f for f in fs if PAT.match(f) and not ok(f, mk)]
    for f in bad:
        n = os.path.splitext(os.path.basename(f))[0]
        print(f'{f}:1: 没有门禁结论行：原生门禁要「✓ {n}」（不通打「✗ {n}」），rc=0 没这行也判红。'
              f'写法：#include "s2a_t_result.h" 后 return S2A_T_RESULT("{n}", bad);，或 printf("%s {n}：…\\n", bad ? "✗" : "✓")')
    print(f't_result_lint：查 {len(fs)} 个改动单测，{len(bad)} 个没有结论行')
    return 1 if bad else 0


if __name__ == '__main__': sys.exit(main(sys.argv[1:]))
