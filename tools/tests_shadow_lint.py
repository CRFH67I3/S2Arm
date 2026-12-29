#!/usr/bin/env python3
"""扫「按模块名跑仓根 tests/ 下的单测，却被别处同名 tests 包遮住」：仓根 tests/ 没有 __init__.py（命名空间包），
sys.path 上任何一处有 tests/__init__.py 的常规包都会先被选中（常规包压过命名空间包，与路径先后无关），
python3 -m unittest tests.X 就去那个包里找 X、找不到即 rc=1 退出、一个用例都没跑（12-26 clonedir_exfat_test：
PYTHONPATH=pack/jobs:tools 撞上 12-15 起的 pack/jobs/tests/__init__.py，红了 0 秒、门禁签名抽不出子项）。

做法：git ls-files 里的 *.sh / *.py / *.yml / Makefile，找按模块名调仓根单测的行（-m unittest … tests.X、-m tests.X），
取同一行上的 PYTHONPATH=…（相对仓根；$X/ 前缀去掉），用真的 importlib 在「仓根 + 这些目录」上解析 tests.X：
落到的文件不是仓根 tests/X.py 就报。解析不到（仓根也没有 X，例如夹具字符串里的假名）不归本扫描管（接线扫描管）。
用法：tests_shadow_lint.py [仓根]  → 每处一行「【红】文件:行: tests.X 解析到 <别的文件>（PYTHONPATH=…）」，末行计数；有红退 1"""
import os, re, subprocess, sys

CALL = re.compile(r'-m\s+(?:unittest\s+(?:-\S+\s+)*)?((?:tests\.\w+\s*)+)')
PP = re.compile(r'''PYTHONPATH=["']?([^"'\s;]+)''')

def files(root):
    out = subprocess.run(['git', 'ls-files', '-z'], cwd=root, capture_output=True, text=True, check=True).stdout
    return [f for f in out.split('\0') if f and (f.endswith(('.sh', '.py', '.yml', '.yaml')) or os.path.basename(f) == 'Makefile')]

def entries(line):
    m = PP.search(line)
    if not m: return []
    out = []
    for e in m.group(1).split(':'):
        e = re.sub(r'^\$\{?\w+\}?/?', '', e)   # "$R/pack/jobs" / ${H}/tools → 相对仓根
        if e and not e.startswith('$'): out.append(e)
    return out

RESOLVE = r'''
import importlib.util, json, sys
root, extra, mods = sys.argv[1], json.loads(sys.argv[2]), json.loads(sys.argv[3])
sys.path[:] = [root] + [p if p.startswith("/") else root + "/" + p for p in extra] + [p for p in sys.path[1:] if "site-packages" in p or "/lib/python" in p]
res = {}
for m in mods:
    for k in [k for k in sys.modules if k == "tests" or k.startswith("tests.")]: del sys.modules[k]
    importlib.invalidate_caches()
    try:
        s = importlib.util.find_spec(m)
        if s: res[m] = s.origin
        else:   # 子模块找不到：报是哪个 tests 包抢先被选中（遮挡就是它）
            p = importlib.util.find_spec(m.rsplit(".", 1)[0]); loc = list(p.submodule_search_locations or []) if p else []
            res[m] = "?" + (loc[0] if len(loc) == 1 else "|".join(loc))
    except Exception as e:
        res[m] = "!" + type(e).__name__
print(json.dumps(res))
'''

def resolve(root, extra, mods):
    import json
    r = subprocess.run([sys.executable, '-I', '-c', RESOLVE, root, json.dumps(extra), json.dumps(mods)],
                       cwd=root, capture_output=True, text=True, timeout=60)
    return json.loads(r.stdout) if r.returncode == 0 else {m: '!解析进程失败 ' + r.stderr[-200:] for m in mods}

def scan(root):
    root = os.path.realpath(root); bad = []; n = 0
    for f in files(root):
        try:
            lines = open(os.path.join(root, f), encoding='utf-8', errors='replace').read().split('\n')
        except OSError:
            continue
        for i, line in enumerate(lines, 1):
            if line.lstrip().startswith('#'): continue
            for m in CALL.finditer(line):
                mods = m.group(1).split()
                extra = entries(line)
                for mod, origin in resolve(root, extra, mods).items():
                    want = os.path.join(root, *mod.split('.')) + '.py'
                    if not os.path.exists(want): continue          # 仓根没有这个单测：不归本扫描
                    n += 1
                    if origin is None or origin[:1] in '!?' or os.path.realpath(origin) != os.path.realpath(want):
                        if origin and origin[:1] == '?':   # 包被选中、里面没有 X
                            got = '、'.join(os.path.relpath(x, root) for x in origin[1:].split('|') if x) + f"（那里没有 {mod.rsplit('.', 1)[1]}）"
                        else:
                            got = origin if origin is None or origin.startswith('!') else os.path.relpath(origin, root)
                        bad.append(f"【红】{f}:{i}: {mod} 解析到 {got}，不是 {os.path.relpath(want, root)}（PYTHONPATH={':'.join(extra) or '无'}）")
    return bad, n

if __name__ == '__main__':
    bad, n = scan(sys.argv[1] if len(sys.argv) > 1 else '.')
    for b in bad: print(b)
    print(f"按模块名调仓根单测 {n} 处，被同名 tests 包遮住 {len(bad)} 处")
    sys.exit(1 if bad else 0)
