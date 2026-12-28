#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
# 门禁间接：android/tests/vk/standalone/sg-inline.sh 调它（vk 车道 run.sh 默认档按 standalone/*.sh 逐个跑）
"""Static check of the subgroup-helper inlining (android/native/nvn/nvn_vk_sg_inline.h); NOT a GPU gate.

A called function that contains a subgroup operation is inlined into every caller and removed. Expected values are
written by hand from that rule (per-opcode count changes), never derived by running the rewrite:
  - an inlined module passes spirv-val, has one function left (the entry point), no OpFunctionCall, and every subgroup
    operation sits in the entry point; the helper's body appears once per call site, the call result is an OpCopyObject;
  - every function that holds a subgroup operation, or calls one that does, is inlined: helpers with branches and
    several returns, extended instructions, a void subroutine with OpCompositeExtract that calls another helper (the
    D-Y6PJ shape, nested two levels); the subgroup operation count after = what each copy contributes, by hand;
  - decorations on a helper's ids are copied per call site (precise -> NoContraction);
  - a module with no such function comes back unchanged (status 0); a return inside a loop of a helper would need a
    two-level break and is rejected (status -1, reason named); truncated input is rejected.
Requires a C compiler, spirv-val and glslc or glslangValidator (PATH, or --shader-tools).
"""
import argparse
from collections import Counter
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
P = argparse.ArgumentParser(description=__doc__)
P.add_argument('--cc', default=shutil.which('cc') or shutil.which('clang'))
P.add_argument('--shader-tools', type=Path)
P.add_argument('--keep', type=Path, help='copy each rewritten compute case (<name>.spv, <name>.out.spv) here (sg-inline-exec.sh)')
A = P.parse_args()


def tool(*names):
    for name in names:
        if A.shader_tools:
            for suffix in ('', '.exe'):
                p = A.shader_tools / (name + suffix)
                if p.is_file():
                    return str(p)
        p = shutil.which(name)
        if p:
            return p
    P.error('missing ' + ' / '.join(names))


if not A.cc:
    P.error('missing C compiler; pass --cc')
VAL = tool('spirv-val')
ASM = tool('spirv-as')
GLSL = tool('glslc', 'glslangValidator')

HEAD = '#version 450\n#extension GL_KHR_shader_subgroup_vote : require\n#extension GL_KHR_shader_subgroup_ballot : require\n' \
       '#extension GL_KHR_shader_subgroup_shuffle : require\n'
CS = 'layout(local_size_x = 32) in;\nlayout(std430, binding = 0) buffer B { float v[]; };\n'
FS = 'layout(location = 0) in vec4 a;\nlayout(location = 0) out vec4 o;\n'

ASM_LOOP_HEADER = '''OpCapability Shader
OpCapability GroupNonUniform
OpCapability GroupNonUniformShuffle
OpMemoryModel Logical GLSL450
OpEntryPoint GLCompute %main "main"
OpExecutionMode %main LocalSize 32 1 1
%void = OpTypeVoid
%fnv = OpTypeFunction %void
%uint = OpTypeInt 32 0
%bool = OpTypeBool
%fnu = OpTypeFunction %uint %uint
%u0 = OpConstant %uint 0
%u1 = OpConstant %uint 1
%u3 = OpConstant %uint 3
%u4 = OpConstant %uint 4
%helper = OpFunction %uint None %fnu
%x = OpFunctionParameter %uint
%h0 = OpLabel
%c = OpULessThan %bool %x %u4
OpSelectionMerge %hm None
OpBranchConditional %c %ht %hm
%ht = OpLabel
%s = OpGroupNonUniformShuffle %uint %u3 %x %u1
OpBranch %hm
%hm = OpLabel
%r = OpPhi %uint %s %ht %x %h0
OpReturnValue %r
OpFunctionEnd
%main = OpFunction %void None %fnv
%m0 = OpLabel
OpBranch %hdr
%hdr = OpLabel
%i = OpPhi %uint %u0 %m0 %inext %cont
%v = OpFunctionCall %uint %helper %i
%cc = OpULessThan %bool %v %u4
OpLoopMerge %exit %cont None
OpBranchConditional %cc %body %exit
%body = OpLabel
OpBranch %cont
%cont = OpLabel
%inext = OpIAdd %uint %i %u1
OpBranch %hdr
%exit = OpLabel
OpReturn
OpFunctionEnd
'''

# Compute failure note (nvn_vk_cs_note.h): workgroup size and storage classes as the module declares them.
NOTE_CS = HEAD + 'layout(local_size_x = 8, local_size_y = 4) in;\nlayout(std430, binding = 0) buffer B { float v[]; };\n' \
          'shared float sh[32];\nvoid main() { uint i = gl_LocalInvocationIndex; sh[i] = v[i]; barrier(); v[i] = sh[31u - i]; }\n'

# name: (stage, glsl, expected status, expected sites, {opcode: count change}[, expected reason]).
# Sites are the calls inlined into the entry point (a helper's own calls are inlined into it first).
# Opcodes: 54 Function, 57 FunctionCall, 71 Decorate, 83 CopyObject, 245 Phi, 246 LoopMerge, 345 GroupNonUniformShuffle,
#          334 GroupNonUniformAll, 339 GroupNonUniformBallot.
CASES = {
    # Helper called twice: body copied twice (1 -> 2 shuffles), helper gone, 2 calls -> 2 copies.
    'cs_shuffle_x2': ('comp', HEAD + CS +
                      'float shf(float x, uint id) { return subgroupShuffle(x, id); }\n'
                      'void main() { uint i = gl_LocalInvocationID.x; v[i] = shf(v[i], i ^ 1u) + shf(v[i], i ^ 2u); }\n',
                      1, 2, {54: -1, 57: -2, 83: +2, 345: +1}),
    # 200 call sites in one caller (shipped compute shaders have up to 541): no bound on the number of sites.
    'cs_shuffle_x200': ('comp', HEAD + CS +
                        'float shf(float x, uint id) { float y = x; return subgroupShuffle(y, id); }\n'
                        'void main() { uint i = gl_LocalInvocationID.x; float s = 0.0;\n' +
                        ''.join('s += shf(v[i + %du], i ^ %du);\n' % (k, k % 32) for k in range(200)) + 'v[i] = s; }\n',
                        1, 200, {54: -1, 57: -200, 83: +200, 345: +199}),
    # Three calls of a vote helper in a fragment shader.
    'fs_all_x3': ('frag', HEAD + FS +
                  'bool all3(float x) { return subgroupAll(x > 0.0); }\n'
                  'void main() { o = vec4(all3(a.x) ? 1.0 : 0.0, all3(a.y) ? 1.0 : 0.0, all3(a.z) ? 1.0 : 0.0, 1.0); }\n',
                  1, 3, {54: -1, 57: -3, 83: +3, 334: +2}),
    # Two different helpers (shuffle, ballot), one call each.
    'cs_two_helpers': ('comp', HEAD + CS +
                       'float shf(float x, uint id) { return subgroupShuffle(x, id); }\n'
                       'uvec4 bal(float x) { return subgroupBallot(x > 0.5); }\n'
                       'void main() { uint i = gl_LocalInvocationID.x; v[i] = shf(v[i], 0u) + float(bal(v[i]).x); }\n',
                       1, 2, {54: -2, 57: -2, 83: +2}),
    # A helper without subgroup operations is not touched.
    'cs_plain_helper': ('comp', HEAD + CS +
                        'float twice(float x) { return x + x; }\n'
                        'void main() { uint i = gl_LocalInvocationID.x; v[i] = twice(v[i]) + subgroupShuffle(v[i], 0u); }\n',
                        0, 0, {}),
    # No functions besides the entry point.
    'fs_no_helper': ('frag', HEAD + FS + 'void main() { o = vec4(subgroupAll(a.x > 0.0) ? 1.0 : 0.0); }\n', 0, 0, {}),
    # Helper with a branch and two returns, called twice: run-once loop per site (+2 LoopMerge), result through OpPhi
    # (+2), one shuffle per copy (1 -> 2).
    'cs_branchy_helper': ('comp', HEAD + CS +
                          'float shf(float x, uint id) { if (x > 0.0) return subgroupShuffle(x, id); return x; }\n'
                          'void main() { uint i = gl_LocalInvocationID.x; v[i] = shf(v[i], 1u) + shf(v[i], 2u); }\n',
                          1, 2, {54: -1, 57: -2, 246: +2, 245: +2, 345: +1}),
    # Helper using an extended instruction (abs): body spliced, OpExtInst renumbered.
    'cs_extinst_helper': ('comp', HEAD + CS +
                          'float shf(float x, uint id) { return abs(subgroupShuffle(x, id)); }\n'
                          'void main() { uint i = gl_LocalInvocationID.x; v[i] = shf(v[i], 1u); }\n',
                          1, 1, {54: -1, 57: -1, 83: +1}),
    # D-Y6PJ shape: a void subroutine with a ballot (OpCompositeExtract, literal index) that calls the shuffle helper 3
    # times, called once from main, which also calls the helper once. Both functions go; shuffles 1 -> 4 (3 copies in
    # the subroutine's copy + 1), ballot stays 1 (one copy of the subroutine).
    'cs_void_sub_nested': ('comp', HEAD + CS +
                           'float shf(float x, uint id) { return subgroupShuffle(x, id); }\n'
                           'void sub(inout float a, inout uint m) { m = subgroupBallot(a > 0.0).x;\n'
                           '  a = shf(a, 1u) + shf(a, 2u) + shf(a, 3u); }\n'
                           'void main() { uint i = gl_LocalInvocationID.x; float a = v[i]; uint m = 0u; sub(a, m);\n'
                           '  v[i] = a + shf(a, 4u) + float(m); }\n',
                           1, 2, {54: -2, 57: -5, 345: +3, 339: 0}),
    # precise in a helper called twice: its NoContraction decorations are copied per site (n -> 2n).
    'cs_precise_helper': ('comp', HEAD + CS +
                          'float shf(float x, uint id) { precise float y = x * x + x; return subgroupShuffle(y, id); }\n'
                          'void main() { uint i = gl_LocalInvocationID.x; v[i] = shf(v[i], 1u) + shf(v[i], 2u); }\n',
                          1, 2, {54: -1, 57: -2, 345: +1}),
    # Several blocks, one return after the selection: no run-once loop (246 / 245 unchanged); each site splits the
    # block: 3 cloned labels + 1 for the rest, x2 sites, minus the helper's 3 -> +5 labels.
    'cs_if_helper': ('comp', HEAD + CS +
                     'float shf(float x, uint id) { float y = x; if (x > 0.0) y = subgroupShuffle(x, id); return y; }\n'
                     'void main() { uint i = gl_LocalInvocationID.x; v[i] = shf(v[i], 1u) + shf(v[i], 2u); }\n',
                     1, 2, {54: -1, 57: -2, 83: +2, 246: 0, 245: 0, 248: +5, 345: +1}),
    # The call sits in a loop header (before OpLoopMerge) and the helper has several blocks: the header keeps its OpPhi
    # and OpLoopMerge and branches to a new block with the rest; helper's OpPhi follows its cloned blocks.
    # Labels: main 5 -> 5 + 1 (rest of the header) + 3 (cloned) + 1 (after the call) = 10; helper's 3 go: 8 -> 10.
    'asm_loop_header_call': ('spvasm', ASM_LOOP_HEADER, 1, 1, {54: -1, 57: -1, 83: +1, 245: 0, 246: 0, 248: +2, 345: 0}),
    # A return inside a loop of the helper: rejected, module unchanged, reason named.
    'cs_return_in_loop': ('comp', HEAD + CS +
                          'float shf(float x, uint id) { for (int k = 0; k < 4; k++) { if (x > float(k)) return subgroupShuffle(x, id); }\n'
                          '  return x; }\n'
                          'void main() { uint i = gl_LocalInvocationID.x; v[i] = shf(v[i], 1u); }\n',
                          -1, 0, {}, 'return inside a loop of a function to inline'),
}

DRIVER = r'''
#include <stdio.h>
#include "nvn_vk_sg_inline.h"
#include "nvn_vk_cs_note.h"
int main(int argc, char **argv) {
    if (argc < 3) return 2;
    FILE *f = fopen(argv[1], "rb"); if (!f) return 2;
    fseek(f, 0, SEEK_END); long sz = ftell(f); fseek(f, 0, SEEK_SET);
    uint32_t *w = malloc(sz > 0 ? (size_t)sz : 4); if (sz > 0 && fread(w, 1, (size_t)sz, f) != (size_t)sz) return 2; fclose(f);
    uint32_t ow = 0, sites = 0, detail = 0; int st = 9, why = 0;
    uint32_t *o = nvn_vk_sg_inline_ex(w, (uint32_t)(sz / 4), &ow, &sites, &st, &why, &detail);
    if (argc > 3) {   // note mode: the compute failure note's module part
        struct nvk_cs_note cn; char line[200];
        nvk_cs_note_scan(&cn, w, (size_t)(sz / 4)); nvk_cs_note_line(line, sizeof line, &cn, 0);
        printf("%s\n", line); free(w); return 0;
    }
    printf("%d %u %u %s\n", st, sites, o ? ow : 0, nvk_sgi_why_name(why));
    if (o) { FILE *g = fopen(argv[2], "wb"); fwrite(o, 4, ow, g); fclose(g); }
    return 0;
}
'''


def words(p):
    b = Path(p).read_bytes()
    return struct.unpack('<%dI' % (len(b) // 4), b[:len(b) // 4 * 4])


def ops(w):
    c = Counter(); i = 5
    while i < len(w):
        wc = w[i] >> 16
        if not wc:
            break
        c[w[i] & 0xffff] += 1; i += wc
    return c


def decorations(w):
    i = 5
    while i < len(w):
        wc, op = w[i] >> 16, w[i] & 0xffff
        if not wc:
            break
        if op == 71 and wc >= 3:
            yield w[i + 2]
        i += wc


def subgroup_outside_entry(w):
    i = 5; entry = None; cur = None; bad = 0
    while i < len(w):
        wc, op = w[i] >> 16, w[i] & 0xffff
        if not wc:
            break
        if op == 15:
            entry = w[i + 2]
        elif op == 54:
            cur = w[i + 2]
        elif op == 56:
            cur = None
        elif 333 <= op <= 366 and cur != entry:
            bad += 1
        i += wc
    return bad


fails = 0
checks = 0


def check(cond, what):
    global fails, checks
    checks += 1
    if not cond:
        fails += 1
        print('不通', what)


with tempfile.TemporaryDirectory() as t:
    t = Path(t)
    (t / 'd.c').write_text(DRIVER)
    subprocess.run([A.cc, '-O2', '-Wall', '-Wextra', '-Werror', '-I', str(ROOT / 'android/native/nvn'), '-o', str(t / 'd'), str(t / 'd.c')], check=True)
    for name, case in CASES.items():
        stage, src, want_st, want_sites, delta = case[:5]
        want_why = case[5] if len(case) > 5 else None
        s = t / (name + '.' + stage); s.write_text(src); spv = t / (name + '.spv'); out = t / (name + '.out.spv')
        if stage == 'spvasm':
            cmd = [ASM, '--target-env', 'vulkan1.1', '-o', str(spv), str(s)]
        else:
            cmd = [GLSL, '--target-env=vulkan1.1', '-o', str(spv), str(s)] if GLSL.endswith(('glslc', 'glslc.exe')) else \
                  [GLSL, '-V', '--target-env', 'vulkan1.1', '-o', str(spv), str(s)]
        subprocess.run(cmd, check=True, capture_output=True)
        line = subprocess.run([str(t / 'd'), str(spv), str(out)], check=True, capture_output=True, text=True).stdout.strip()
        r = line.split(' ', 3)
        st, sites = int(r[0]), int(r[1])
        if want_why:
            check(r[3] == want_why, '%s：原因期望「%s」，实为「%s」' % (name, want_why, r[3]))
        check(st == want_st and sites == want_sites, '%s：状态 / 调用处 期望 %d / %d，实为 %d / %d' % (name, want_st, want_sites, st, sites))
        if want_st != 1:
            check(not out.exists(), '%s：没改写却写出了模块' % name)
            continue
        if not out.exists():
            check(False, '%s：改写结果没写出' % name)
            continue
        before, after = ops(words(spv)), ops(words(out))
        got = {k: after[k] - before[k] for k in set(before) | set(after) if after[k] != before[k]}
        for k, v in delta.items():
            check(got.get(k, 0) == v, '%s：操作码 %d 期望增减 %+d，实为 %+d' % (name, k, v, got.get(k, 0)))
        check(after[54] == 1 and after[57] == 0, '%s：期望只剩入口 1 个函数、0 个调用，实为 %d / %d' % (name, after[54], after[57]))
        check(subgroup_outside_entry(words(out)) == 0, '%s：入口外还有子组运算' % name)
        v = subprocess.run([VAL, '--target-env', 'vulkan1.1', str(out)], capture_output=True, text=True)
        check(v.returncode == 0, '%s：spirv-val 不过：%s' % (name, (v.stdout + v.stderr).strip()[:300]))
        if name == 'cs_precise_helper':
            nc = lambda w: sum(1 for k in decorations(w) if k == 42)   # Decoration NoContraction
            check(nc(words(out)) == 2 * nc(words(spv)) and nc(words(spv)) > 0,
                  '%s：NoContraction 期望 %d → %d，实为 %d' % (name, nc(words(spv)), 2 * nc(words(spv)), nc(words(out))))
        if A.keep and stage == 'comp':
            A.keep.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(spv, A.keep / (name + '.spv')); shutil.copyfile(out, A.keep / (name + '.out.spv'))
        print('通', name, '状态 1 调用处', sites, '增减', dict(sorted(got.items())))
    # Compute failure note: 8x4x1, spec 0; Workgroup (shared) and StorageBuffer (SSBO) present, no PushConstant.
    s = t / 'note.comp'; s.write_text(NOTE_CS); spv = t / 'note.spv'
    subprocess.run([GLSL, '--target-env=vulkan1.1', '-o', str(spv), str(s)] if GLSL.endswith(('glslc', 'glslc.exe')) else
                   [GLSL, '-V', '--target-env', 'vulkan1.1', '-o', str(spv), str(s)], check=True, capture_output=True)
    note = subprocess.run([str(t / 'd'), str(spv), str(t / 'note.out'), 'note'], check=True, capture_output=True, text=True).stdout.strip()
    sc = note.split(' sc=')[-1].split(',')
    check(note.startswith('local=8x4x1 spec=0 sc=') and 'Workgroup' in sc and 'StorageBuffer' in sc and 'PushConstant' not in sc,
          '计算失败注记：期望 local=8x4x1 spec=0、含 Workgroup / StorageBuffer、无 PushConstant，实为「%s」' % note)
    print('通 计算失败注记', note)
    # Truncated / bad inputs: rejected, nothing written.
    base = (t / 'cs_shuffle_x2.spv').read_bytes()
    for name, data in (('空', b''), ('只有头 4 字', base[:16]), ('截断一半', base[:len(base) // 2 // 4 * 4]), ('魔数错', b'\0\0\0\0' + base[4:])):
        f = t / 'bad.spv'; f.write_bytes(data); o = t / 'bad.out.spv'
        if o.exists():
            o.unlink()
        r = subprocess.run([str(t / 'd'), str(f), str(o)], check=True, capture_output=True, text=True).stdout.split()
        check(int(r[0]) == -1 and not o.exists(), '坏输入 %s：期望状态 -1 且不写出，实为 %s' % (name, r[0]))
print('sg_inline：%d 项检查，%d 项不通' % (checks, fails))
raise SystemExit(1 if fails else 0)
