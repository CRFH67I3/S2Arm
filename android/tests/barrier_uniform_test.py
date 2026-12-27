#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
# 门禁间接：android/tests/vk/standalone/barrier-uniform.sh 调它（vk 车道 run.sh 默认档按 standalone/*.sh 逐个跑）
"""Static check of the compute "barrier inside a branch" rewrite; NOT a GPU gate.

  android/native/nvn/nvn_vk_barrier_uniform.h
    audit：数「所在块不支配任一出口块」的 OpControlBarrier（-1 = 结构不认识）。
    mode 1：把这条 barrier 的 4 个字挪到包住它的最外层 OpSelectionMerge 之前（字数不变、不加 id）。
    mode 2：原处 4 个字换成 4 条 OpNop（定因对照，不算修复）。

Modules are assembled word by word here (no shader compiler needed) and every expected
output is written out by hand from the SPIR-V layout, never by running the implementation.
另一侧守卫（维护方接手补）：wg_race 必须拒绝、wg_reads 照改；把头文件里的守卫判据改成 if (0) 另编一份，wg_race 必须被改写（守卫撤回负对照）。
负对照（默认流程内）：把 harness 以 -DS2A_BARRIER_UNIFORM_NEGCTL 再编一份——改写调用被拿掉（修复撤回），
同一条「audit=1 的模块必须被改写且 nfix==1」的正例断言必须变红；负对照不红即测试绿着失效。
Needs a C compiler (PATH, or --cc).
"""
import argparse
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
import sys
sys.path.insert(0, str(ROOT / 'tools'))
from mutate import need  # 全仓共用的变异锚点检查：锚点次数不对报「变异未打入」退 3
P = argparse.ArgumentParser(description=__doc__)
P.add_argument('--cc', default=shutil.which('cc') or shutil.which('clang'))
A = P.parse_args()
if not A.cc:
    P.error('missing C compiler; pass --cc')

MAGIC, VER = 0x07230203, 0x00010300
def op(wc, opcode, *operands): return [(wc << 16) | opcode, *operands]
NOP = (1 << 16)                              # OpNop 一字（wc=1 op=0）

# ---- 手拼模块（期望值全部手算；关键字下标在每段右边标出）----
def head(bound):
    # 公共头：入口 %4 = main（GLCompute=5）；%1 void %2 functype %3 uint %4 const0 %5 bool %6 undef %7 sless(%6<%4)
    return [MAGIC, VER, 0, bound, 0,
            *op(2, 17, 1),                   # OpCapability Shader
            *op(3, 14, 0, 1),                # OpMemoryModel Logical GLSL450
            *op(5, 15, 5, 4, 0x6e69616d, 0), # OpEntryPoint GLCompute %4 "main"（"main\0" 占 2 字；无 interface，5 字）
            *op(2, 21, 1),                   # %1 = OpTypeVoid
            *op(3, 33, 2, 1),                # %2 = OpTypeFunction %1
            *op(4, 21, 3, 32, 0),            # %3 = OpTypeInt 32 0
            *op(3, 43, 3, 0),                # %4 = OpConstant %3 0
            *op(2, 20, 5),                   # %5 = OpTypeBool
            *op(3, 13, 3, 6),                # %6 = OpUndef %3
            *op(5, 16, 5, 7, 6, 4)]          # %7 = OpSLessThan %5 %6 %4（5 字）
FUN = op(5, 54, 1, 4, 0, 2)                  # %4 = OpFunction %void None %2（5 字；结果 id 复用入口点 %4）
BAR = op(4, 224, 3, 3, 4)                    # ★ OpControlBarrier %3 %3 %4（4 字）

# pos_hoist：barrier 在选择真分支 %9，不支配唯一出口 %10 → audit=1；
#   H=%8 支配全部出口、A 区只碰 %6/%4 → mode1 把 4 字挪到 OpSelectionMerge（下标 44）之前。
# 下标：头 37 字（0..36）+ FUN 5（37..41）+ %8 label 2（42,43）+ selmerge 3（44..46）
#       + branchcond 4（47..50）+ %9 label 2（51,52）+ barrier 4（53..56）+ branch 2（57,58）
#       + %10 label 2（59,60）+ return 1（61）+ end 1（62）；总 63 字。
POS = [*head(11), *FUN,
       *op(2, 248, 8), *op(3, 247, 10, 0), *op(4, 250, 7, 9, 10),
       *op(2, 248, 9), *BAR, *op(2, 249, 10),
       *op(2, 248, 10), *op(1, 253), *op(1, 56)]
assert len(POS) == 63 and POS[44] == (3 << 16 | 247) and POS[53:57] == BAR
POS_HOIST = POS[:44] + BAR + POS[44:53] + POS[57:]      # mode1 期望（4 字前移，字数不变）
POS_NOP = POS[:53] + [NOP] * 4 + POS[57:]               # mode2 期望（原处 4 条 OpNop）

# uni_barrier：barrier 在入口块、支配唯一出口 → audit=0，不改写。
UNI = [*head(11), *FUN, *op(2, 248, 8), *BAR, *op(1, 253), *op(1, 56)]
# no_barrier：没有 barrier → audit=0，不改写。
NOB = [*head(11), *FUN, *op(2, 248, 8), *op(1, 253), *op(1, 56)]
# in_loop：barrier 在循环体 %9（循环头 %8 带 OpLoopMerge 并 BranchCond 进体/出循环，体里的 barrier 才不支配出口）
# → audit=1，改写拒绝（why 含「循环」）。
LOOP = [*head(11), *FUN,
        *op(2, 248, 8), *op(3, 246, 10, 8), *op(4, 250, 7, 9, 10),
        *op(2, 248, 9), *BAR, *op(2, 249, 10),
        *op(2, 248, 10), *op(1, 253), *op(1, 56)]
# wg_write：pos_hoist 的 then 里、barrier 之前有共享内存访问链 + 写 → audit=1，改写拒绝（A 区不许碰共享内存）。
WGWRITE = [*head(14)[:27],                # 头 0..26（到 %4 常量为止）
           *op(4, 32, 11, 4, 3),            # %11 = OpTypePointer Workgroup %3
           *op(4, 59, 11, 12, 4),           # %12 = OpVariable %11 Workgroup（result type 在前、result id 在后）
           *head(14)[27:],                  # %5 bool %6 undef %7 sless（原 27..36）
*FUN,
           *op(2, 248, 8), *op(3, 247, 10, 0), *op(4, 250, 7, 9, 10),
           *op(2, 248, 9),
           *op(5, 65, 11, 13, 12, 4),       # %13 = OpAccessChain %11 %12 %4（A 区共享访问链）
           *op(3, 62, 13, 4),               # OpStore %13 %4（A 区共享写）
           *BAR, *op(2, 249, 10),
           *op(2, 248, 10), *op(1, 253), *op(1, 56)]
# two_nonuni：先后两个选择、两个真分支里各一条 barrier → audit=2，改写拒绝（多条不支配出口）。
TWO = [*head(13), *FUN,
       *op(2, 248, 8), *op(3, 247, 10, 0), *op(4, 250, 7, 9, 10),
       *op(2, 248, 9), *BAR, *op(2, 249, 10),
       *op(2, 248, 10), *op(3, 247, 12, 0), *op(4, 250, 7, 11, 12),
       *op(2, 248, 11), *BAR, *op(2, 249, 12),
       *op(2, 248, 12), *op(1, 253), *op(1, 56)]

# 另一侧（维护方接手补）：原机上条件为假的线程先跑完「合并块起到下一条 barrier」，真分支线程才越过屏障；提前后两段并发。
# wg_race：真分支屏障之后读共享（%14 = load），合并块 %10 里写共享 → audit=1，改写拒绝（why 含「原机先后不同」）。
def wg_mod(merge_tail):
    return [*head(17)[:27], *op(4, 32, 11, 4, 3), *op(4, 59, 11, 12, 4), *head(17)[27:], *FUN,
            *op(2, 248, 8), *op(3, 247, 10, 0), *op(4, 250, 7, 9, 10),
            *op(2, 248, 9), *BAR,
            *op(5, 65, 11, 13, 12, 4),       # %13 = OpAccessChain（C 区：屏障之后）
            *op(4, 61, 3, 14, 13),           # %14 = OpLoad %3 %13（C 区读共享）
            *op(2, 249, 10),
            *op(2, 248, 10), *op(5, 65, 11, 15, 12, 4), *merge_tail, *op(1, 253), *op(1, 56)]
WGRACE = wg_mod(op(3, 62, 15, 4))           # 合并块：OpStore %15 %4（F 区写共享）
WGREADS = wg_mod(op(4, 61, 3, 16, 15))      # 合并块：%16 = OpLoad %3 %15（F 区只读）→ 读读不冲突，照改
_sm = WGREADS.index(3 << 16 | 247); _bar = next(i for i in range(len(WGREADS)) if WGREADS[i:i + 4] == BAR)
assert WGREADS[_sm:_sm + 3] == op(3, 247, 10, 0) and _bar == _sm + 3 + 4 + 2   # selmerge 3 + branchcond 4 + %9 label 2
WGREADS_HOIST = WGREADS[:_sm] + BAR + WGREADS[_sm:_bar] + WGREADS[_bar + 4:]

TRUNCATED = [[], [MAGIC, VER, 0, 11, 0], [0x11111111, VER, 0, 11, 0]]

HARNESS = r"""
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "nvn_vk_barrier_uniform.h"
int main(int argc, char **argv) {           /* <mode> <in> <out>；mode: rw1 / rw2 / audit */
    if (argc != 4) return 2;
    FILE *f = fopen(argv[2], "rb");
    if (!f) return 3;
    fseek(f, 0, SEEK_END); long z = ftell(f); rewind(f);
    if (z < 0 || z % 4) return 4;
    uint32_t *w = malloc((size_t)z + 4), *copy = malloc((size_t)z + 4);
    if (!w || !copy) return 4;
    if (fread(w, 1, (size_t)z, f) != (size_t)z) return 4;
    fclose(f);
    memcpy(copy, w, (size_t)z);
    uint32_t nw = (uint32_t)(z / 4), onw = nw, nfix = 0;
    const char *why = "";
    int audit = nvn_vk_barrier_uniform_audit(w, nw);
    uint32_t *o = NULL;
#ifdef S2A_BARRIER_UNIFORM_NEGCTL
    /* 负对照：修复撤回——改写调用整段拿掉，模块原样透传（仍引用改写函数，免 -Wunused-function）。 */
    (void)nvn_vk_barrier_uniform;
#else
    if (!strcmp(argv[1], "rw1") || !strcmp(argv[1], "rw2"))
        o = nvn_vk_barrier_uniform(w, nw, !strcmp(argv[1], "rw2") ? 2 : 1, &onw, &nfix, &why);
#endif
    if (memcmp(w, copy, (size_t)z)) return 5;   /* 输入必须原样 */
    f = fopen(argv[3], "wb");
    if (!f) return 7;
    fwrite(o ? o : w, 4, o ? onw : nw, f);
    fclose(f);
    printf("%d %u %u %s\n", audit, o ? nfix : 0, o ? onw : nw, why);
    free(o); free(copy); free(w);
    return 0;
}
"""

def compile_harness(d, out, negctl):
    args = [A.cc, '-std=c11', '-Wall', '-Wextra', '-Werror',
            '-I' + str(ROOT / 'android/native/nvn')]
    if negctl:
        args.append('-DS2A_BARRIER_UNIFORM_NEGCTL')
    subprocess.run(args + [str(d / 'check.c'), '-o', str(out)], check=True)

def run(exe, mode, words, d):
    spv, out = d / 'in.spv', d / 'out.spv'
    spv.write_bytes(b''.join(struct.pack('<I', w) for w in words))
    r = subprocess.run([str(exe), mode, str(spv), str(out)], capture_output=True, text=True, encoding='utf-8')
    if r.returncode != 0:
        return None, None, None, None, r.returncode
    parts = r.stdout.split()
    audit, nfix, onw = int(parts[0]), int(parts[1]), int(parts[2])
    why = r.stdout.split(maxsplit=3)[3].rstrip('\n') if len(parts) > 3 else ''
    got = list(struct.unpack('<%dI' % (out.stat().st_size // 4), out.read_bytes()))
    return audit, nfix, onw, why, 0, got

def fail(msg):
    print('FAIL: ' + msg)

fails = 0
with tempfile.TemporaryDirectory(prefix='s2a-barrier-uniform-') as tmp:
    d = Path(tmp)
    (d / 'check.c').write_text(HARNESS)
    exe = d / 'check.exe'
    compile_harness(d, exe, negctl=False)

    # 正例：audit 红 → mode1 改写绿（逐字对上手算期望）→ 输入原样。
    audit, nfix, onw, why, rc, got = run(exe, 'rw1', POS, d)
    if rc or (audit, nfix, onw) != (1, 1, 63) or why != '非均匀 barrier 提到选择头之前' or got != POS_HOIST:
        fail('pos rw1: rc=%s audit=%s nfix=%s onw=%s why=%s 输出逐字比对=%s' % (rc, audit, nfix, onw, why, got == POS_HOIST))
        for i in range(min(len(got), len(POS_HOIST))):
            if got[i] != POS_HOIST[i]:
                print('  首个差异 字 %d: got %#x want %#x' % (i, got[i], POS_HOIST[i])); break
        fails += 1

    # 改写结果必须 audit 归零（非均匀 barrier 已消失）。
    audit2, nfix2, onw2, why2, rc2, _g = run(exe, 'audit', POS_HOIST, d)
    if rc2 or audit2 != 0:
        fail('pos rw1 后 audit 未归零: rc=%s audit=%s' % (rc2, audit2)); fails += 1

    # mode2：定因对照，原处 4 条 OpNop，逐字对上手算期望。
    audit, nfix, onw, why, rc, got = run(exe, 'rw2', POS, d)
    if rc or (audit, nfix, onw) != (1, 1, 63) or why != '非均匀 barrier 换成 OpNop（定因）' or got != POS_NOP:
        fail('pos rw2: rc=%s audit=%s nfix=%s onw=%s why=%s 输出逐字比对=%s' % (rc, audit, nfix, onw, why, got == POS_NOP)); fails += 1

    # 负例：不改写的保持原样（audit/拒绝原因/输出=输入）。
    for name, words, want_audit, want_why in (
            ('uni_barrier', UNI, 0, 'barrier 都支配所有出口'),
            ('no_barrier', NOB, 0, '没有 barrier'),
            ('barrier_in_loop', LOOP, 1, '循环'),
            ('wg_write_before_barrier', WGWRITE, 1, '共享内存'),
            ('two_nonuni_barriers', TWO, 2, '多条 barrier 不支配出口'),
            ('wg_race_after_merge', WGRACE, 1, '原机先后不同')):
        audit, nfix, onw, why, rc, got = run(exe, 'rw1', words, d)
        if rc or audit != want_audit or nfix != 0 or onw != len(words) or want_why not in why or got != words:
            fail('%s: rc=%s audit=%s(want %d) nfix=%s onw=%s(want %d) why=%s 原样=%s' % (name, rc, audit, want_audit, nfix, onw, len(words), why, got == words)); fails += 1

    # 读读不冲突：屏障之后读共享、合并块也只读 → 照常提前（逐字对上手算期望）
    audit, nfix, onw, why, rc, got = run(exe, 'rw1', WGREADS, d)
    if rc or (audit, nfix) != (1, 1) or got != WGREADS_HOIST:
        fail('wg_reads_both_sides: rc=%s audit=%s nfix=%s why=%s 输出逐字比对=%s' % (rc, audit, nfix, why, got == WGREADS_HOIST)); fails += 1

    # 负对照（另一侧守卫撤回）：头文件里把这条判据改成 if (0) 另编一份，wg_race 必须被改写（=守卫拿掉就红）
    hdr = (ROOT / 'android/native/nvn/nvn_vk_barrier_uniform.h').read_text(encoding='utf-8')
    guard = 'if ((cacc == 2 && facc) || (facc == 2 && cacc)) {'
    need(hdr, guard, '另一侧守卫判据')
    if True:
        print('【负对照开始】', flush=True)   # 按设计红的反证输出不进门禁红步摘要（tools/test_wired_lint.py 负对照标记）
        gd = d / 'noguard'; gd.mkdir()
        (gd / 'nvn_vk_barrier_uniform.h').write_text(hdr.replace(guard, 'if (0) {'), encoding='utf-8')
        (gd / 'check.c').write_text(HARNESS)
        exe_ng = gd / 'check.exe'
        subprocess.run([A.cc, '-std=c11', '-Wall', '-Wextra', '-Werror', '-Wno-unused-variable', '-Wno-unused-but-set-variable',
                        '-I' + str(gd), str(gd / 'check.c'), '-o', str(exe_ng)], check=True)
        audit, nfix, onw, why, rc, got = run(exe_ng, 'rw1', WGRACE, d)
        if rc or nfix != 1 or got == WGRACE:
            fail('另一侧守卫负对照不红：判据拿掉后 wg_race 仍没被改写（rc=%s nfix=%s why=%s），测法看不出守卫' % (rc, nfix, why)); fails += 1
        else:
            print('负对照：另一侧守卫拿掉后 wg_race 被改写（nfix=1），带守卫拒绝——守卫有效')
        print('【负对照结束】', flush=True)

    # 截断输入不炸（不建设备、不跑驱动）。
    for i, words in enumerate(TRUNCATED):
        audit, nfix, onw, why, rc, got = run(exe, 'rw1', words, d)
        if rc:
            fail('truncated[%d]: harness rc=%s' % (i, rc)); fails += 1

    # ---- 负对照：修复撤回（-DS2A_BARRIER_UNIFORM_NEGCTL），同一条正例断言必须变红 ----
    print('【负对照开始】', flush=True)
    exe_neg = d / 'check_neg.exe'
    compile_harness(d, exe_neg, negctl=True)
    audit, nfix, onw, why, rc, got = run(exe_neg, 'rw1', POS, d)
    if rc == 0 and nfix == 1 and got == POS_HOIST:
        fail('负对照不红：撤回修复后正例断言仍通过，测试绿着失效'); fails += 1
    else:
        print('负对照：撤回修复（NEGCTL 编译）后，正例断言「nfix==1 且输出=改写结果」红（实测 rc=%s nfix=%s audit=%s 模块未被改写=%s）' % (rc, nfix, audit, got == POS))
    print('【负对照结束】', flush=True)

print('barrier_uniform: %s' % ('FAIL %d' % fails if fails else 'all checks passed'))
raise SystemExit(1 if fails else 0)
