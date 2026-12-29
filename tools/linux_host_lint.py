#!/usr/bin/env python3
"""共用代码的 Linux 手机宿主分支守卫（规则见 runtime/include/s2a_linux_host.h 开头）。
  ① 共用代码（runtime/src、runtime/include、graphics/nvn、android/native、platform，单测目录除外）里的预处理条件行
     提到 __ANDROID__、却没写 S2A_LINUX_HOST、也没在同一行标「只给安卓：<理由>」→ 报红（新代码不再手写两个平台宏并列）。
     存量按 tools/linux_host_baseline.tsv 放行（文件 + 次数 + 去首尾空白后原行的 SHA-256 前 16 位；行挪位置不影响，改了文字就要重判）。
  ② 预处理条件里用了 S2A_LINUX_HOST 的文件必须直接 #include 本头（没包含时 #if S2A_LINUX_HOST 按 0 算，不报错）。
用法：python3 tools/linux_host_lint.py [文件 ...]          不给文件 = 扫全仓共用代码；有命中打印并退出 1
      python3 tools/linux_host_lint.py --write-baseline     按当前树重写基线（只该在收窄存量时用）"""
import hashlib, os, re, subprocess, sys
from collections import Counter

R = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
BASELINE = os.path.join(R, 'tools', 'linux_host_baseline.tsv')
ROOTS = ('runtime/src/', 'runtime/include/', 'graphics/nvn/', 'android/native/', 'platform/')
EXT = ('.c', '.h', '.inc', '.cpp', '.m', '.mm', '.S')
COND = re.compile(r'^\s*#\s*(if|elif|ifdef|ifndef)\b')
MARK = '只给安卓'
HEADER = 's2a_linux_host.h'

def shared_files():
    out = subprocess.run(['git', '-C', R, 'ls-files', '--', *ROOTS], capture_output=True, text=True, check=True).stdout.split('\n')
    return [f for f in out if f.endswith(EXT) and '/tests/' not in f and 'runtime-tests' not in f]

def code(line):   # 只看注释之前（标记写在注释里，规则 ① 另查整行）
    return line.split('//', 1)[0].split('/*', 1)[0]

def scan(path, text):
    bare, uses, has_inc = [], False, False
    for n, line in enumerate(text.split('\n'), 1):
        if re.match(r'^\s*#\s*include\s*[<"][^>"]*' + re.escape(HEADER) + r'[>"]', line): has_inc = True
        if not COND.match(line): continue
        c = code(line)
        if 'S2A_LINUX_HOST' in c: uses = True
        if '__ANDROID__' in c and 'S2A_LINUX_HOST' not in c and MARK not in line:
            bare.append((n, line.strip()))
    return bare, uses and not has_inc and not path.endswith(HEADER)

def fp(line):
    return hashlib.sha256(line.encode('utf-8')).hexdigest()[:16]

def load_baseline():
    b = Counter()
    if os.path.exists(BASELINE):
        for row in open(BASELINE, encoding='utf-8'):
            if row.startswith('#') or not row.strip(): continue
            f, cnt, line = row.rstrip('\n').split('\t', 2)
            b[(f, line)] += int(cnt)
    return b

def main(argv):
    write = '--write-baseline' in argv
    args = [a for a in argv if a != '--write-baseline']
    explicit = bool(args)
    files = args or shared_files()
    base = Counter() if explicit else load_baseline()
    seen, red = Counter(), []
    for f in files:
        p = f if os.path.isabs(f) or explicit else os.path.join(R, f)
        try: text = open(p, encoding='utf-8', errors='replace').read()
        except OSError as e: red.append(f'{f}: 读不了（{e}）'); continue
        bare, no_inc = scan(f, text)
        if no_inc: red.append(f'{f}: 条件里用了 S2A_LINUX_HOST 却没直接 #include "{HEADER}"（没包含时按 0 算、不报错）')
        for n, line in bare:
            seen[(f, fp(line))] += 1
            if seen[(f, fp(line))] > base[(f, fp(line))]:
                red.append(f'{f}:{n}: 共用代码新写的只给安卓条件：Linux 手机宿主共用的写 #if S2A_LINUX_HOST；确实只给安卓的同一行标「{MARK}：<理由>」｜{line}')
    if write:
        with open(BASELINE, 'w', encoding='utf-8') as o:
            o.write('# tools/linux_host_lint.py 存量基线：共用代码里没写 S2A_LINUX_HOST 的 __ANDROID__ 预处理条件（文件\t次数\t原行指纹）。只减不加：\n'
                    '#   新代码写 S2A_LINUX_HOST 或标「只给安卓：<理由>」；收窄存量后跑 --write-baseline 重写\n')
            for (f, line), c in sorted(seen.items()): o.write(f'{f}\t{c}\t{line}\n')
        print(f'基线写好：{sum(seen.values())} 行，{len({f for f, _ in seen})} 个文件')
        return 0
    if not explicit:
        stale = sum(max(0, c - seen[k]) for k, c in base.items())
        if stale: print(f'提示：基线里有 {stale} 行已不在树里（改好了或删了），跑 --write-baseline 收窄', file=sys.stderr)
    for r in red: print(r)
    return 1 if red else 0

if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
