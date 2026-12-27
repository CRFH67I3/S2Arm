# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""测试变异（负对照改源码副本）的全仓唯一锚点检查：各目录 import 这一份，不复制。

锚点必须在源码里恰好出现 1 次才替换；0 次（源码改过、锚点漂移）或多次（打到哪处说不清）一律打
「【红】变异未打入：<标签>：锚点出现 N 次」并以退出码 3 结束，不拿原码接着跑。
12-26 起因：vk/run.sh 有 5 个负对照的锚点随源码改动漂移，变异根本没打进去，又没人跑，一直没发现。
要替换多处就写明次数 need(text, anchor, label, times=N)，不另写检查。
接入方式：Python 文件 sys.path 加仓库的 tools/ 后 from mutate import need；shell 里的 heredoc 由入口脚本把 tools/ 放进 PYTHONPATH
（android/tests/vk/run.sh 开头）。检查器 python3 tools/mutate.py --lint [仓库根] 按 LINT_DIRS 查：已接入的目录里对源码的
.replace( 都要先过 need()（tests/mutate_test.sh 跑）；新目录接入后加进 LINT_DIRS。
"""
import re
import sys

UNAPPLIED = '变异未打入'


def need(text, anchor, label='', times=1):
    """anchor 在 text 里恰好出现 times 次（缺省 1），否则报「变异未打入」退出 3。
    times=None：至少 1 次——只给「同一个锚点要在多份文件里全替换、各份出现次数不一」的通用改写（如逐个 build.sh 改同一处），
    次数固定的写死 times=N"""
    n = text.count(anchor)
    if (n < 1) if times is None else (n != times):
        head = anchor if len(anchor) <= 100 else anchor[:100] + '…'
        want = '至少 1' if times is None else times
        print(f'【红】{UNAPPLIED}：{label or "?"}：锚点出现 {n} 次（要 {want} 次）：{head!r}', file=sys.stderr, flush=True)
        sys.exit(3)
    return anchor


def swap(text, pairs, label=''):
    """按 (锚点, 替换) 逐对 need 后替换，返回变异后的文本"""
    for a, b in pairs:
        need(text, a, label)
        text = text.replace(a, b)
    return text


# ---- 检查器：python3 tools/mutate.py --lint [仓库根]
#   LINT_DIRS 里的 .py 与 .sh 里的 Python heredoc：对读进来的源码文本（read_text() / .read() 得到的变量，及由它 .replace 派生的变量）
#   做 .replace(锚点, …)，同一块里前面必须有 need(同一变量, 同一锚点 …)，或走 swap()。没有 → 报红（锚点漂移会静默跑原码）。
TEST_PATH = re.compile(r'test|mutant|negative', re.I)   # 路径（目录或文件名）带这些词的才是单测 / 变异脚本
LINT_DIRS = ('android',)   # 已接入的目录（整个 android/；其余目录各属主接入后加）


def _blocks(path, text):
    import re
    lines = text.split('\n')
    if path.endswith('.py'):
        yield 1, lines
        return
    i = 0
    while i < len(lines):
        m = re.search(r"python3?\b[^<\n]*<<-?\s*'?(\w+)'?", lines[i])
        if m and not lines[i].lstrip().startswith('#'):
            tag, j = m.group(1), i + 1
            while j < len(lines) and lines[j].strip() != tag:
                j += 1
            yield i + 2, lines[i + 1:j]
            i = j
        i += 1


def _args(s, i):
    """s[i] == '('：返回 (第一个实参文本, 右括号后的下标)"""
    d, q, j, first = 0, None, i, None
    while j < len(s):
        c = s[j]
        if q:
            if c == '\\':
                j += 2
                continue
            if c == q:
                q = None
        elif c in '\'"':
            q = c
        elif c in '([{':
            d += 1
        elif c in ')]}':
            d -= 1
            if d == 0:
                return (first if first is not None else s[i + 1:j]).strip(), j + 1
        elif c == ',' and d == 1 and first is None:
            first = s[i + 1:j]
        j += 1
    return None, len(s)


def lint(root):
    import os, re, subprocess
    out = subprocess.run(['git', '-C', root, 'ls-files', *LINT_DIRS], capture_output=True, text=True).stdout.split()
    bad = []
    for f in out:
        # 只查单测 / 变异脚本（目录或文件名带 test、mutant、negative）；构建 / 抽取脚本里对文本的 .replace 是正常处理，不是变异
        if not f.endswith(('.py', '.sh')) or not TEST_PATH.search(f):
            continue
        try:
            text = open(os.path.join(root, f), encoding='utf-8', errors='replace').read()
        except OSError:
            continue
        for base, lines in _blocks(f, text):
            src, guarded = set(), set()
            for k, line in enumerate(lines):
                code = line.split('#', 1)[0] if not re.search(r'["\'][^"\']*#', line) else line
                m = re.match(r'\s*(\w+)\s*=\s*(.*)$', code)
                if m and re.search(r'\.read_text\(|\.read\(\)', m.group(2)):
                    src.add(m.group(1))
                for g in re.finditer(r'\bneed\(', code):
                    a, e = _args(code, g.end() - 1)
                    rest = code[g.end():].split(',', 2)
                    if len(rest) >= 2:
                        guarded.add((rest[0].strip(), rest[1].strip().rstrip(')').strip()))
                for r in re.finditer(r'(\w+)((?:\[[^\]]*\])?)\.replace\(', code):
                    recv = r.group(1) + r.group(2)
                    if r.group(1) not in src:
                        continue
                    a, _ = _args(code, r.end() - 1)
                    after = code[r.end():].strip() or (lines[k + 1].strip() if k + 1 < len(lines) else '')
                    if after.startswith('need('):   # 内联写法 x.replace(need(x, 锚点, 说明), 新)：need 返回锚点（参数可另起一行）
                        continue
                    if (recv, a) not in guarded:
                        bad.append(f'{f}:{base + k}: {recv}.replace({a[:60] if a else "?"}, …) 之前没有 need({recv}, {a[:40] if a else "?"}, …)')
                if m and re.search(r'\b(' + '|'.join(map(re.escape, src)) + r')\b.*\.replace\(', m.group(2) or '') if src else False:
                    src.add(m.group(1))
    return bad


if __name__ == '__main__' and sys.argv[1:2] == ['--lint']:
    import os
    root = sys.argv[2] if len(sys.argv) > 2 else os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')
    bad = lint(root)
    for b in bad:
        print('【红】' + b)
    print(f'变异锚点检查（{" ".join(LINT_DIRS)}）：{"有 " + str(len(bad)) + " 处对源码的替换没过 need()" if bad else "对源码的替换全部先过 need()"}')
    sys.exit(1 if bad else 0)
