#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
# 门禁间接：android/tests/vk/standalone/varying-pack.sh 调它（vk 车道 run.sh 默认档按 standalone/*.sh 逐个跑）
"""顶点 → 片元接口打包（android/native/nvn/nvn_vk_varying_pack.h）的静态核对，不建设备。

合成 11 个 vec4 varying 的顶点 / 片元（spirv-as 汇编），顶点每个分量写独有常量 100*L+c，片元按掩码经访问链读。
核对：打包后槽数等于手算值；两端过 spirv-val；片元每个读到的 (原 Location, 分量) 落在顶点写同一常量的 (新 Location, 新分量)；
认不出的形状（整变量读）与不省槽的情况返回 -1。--mutate 给负对照用（改坏源码一处，必须红）。
"""
import argparse
import atexit
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
SRC = ROOT / 'android/native/nvn/nvn_vk_varying_pack.h'
sys.path.insert(0, str(ROOT / 'tools'))
from mutate import need  # 全仓共用的变异锚点检查：锚点次数不对报「变异未打入」退 3
P = argparse.ArgumentParser(description=__doc__)
P.add_argument('--cc', default=shutil.which('cc') or shutil.which('clang'))
P.add_argument('--shader-tools', type=Path)
P.add_argument('--mutate', nargs=2, metavar=('原文', '改成'), help='负对照：源码里唯一一处原文换成改成')
A = P.parse_args()


def tool(name):
    if A.shader_tools:
        for suffix in ('', '.exe'):
            p = A.shader_tools / (name + suffix)
            if p.is_file():
                return str(p)
    p = shutil.which(name)
    if not p:
        P.error('missing ' + name)
    return p


SAS, VAL, DIS = tool('spirv-as'), tool('spirv-val'), tool('spirv-dis')
# 手算用的掩码：5 个满 vec4 各占一槽；两个 3 分量各占一槽；四个 2 分量两两合槽 → 9
MASKS = {0: 0b0011, 1: 0b1111, 2: 0b0111, 3: 0b1111, 4: 0b0110, 5: 0b0011, 6: 0b1011, 7: 0b0110, 8: 0b1111, 9: 0b1111, 10: 0b1111}

DRIVER = r'''
#include "nvn_vk_varying_pack.h"
#include <stdio.h>
#include <stdlib.h>
static uint32_t *rd(const char *p, uint32_t *n) { FILE *f = fopen(p, "rb"); if (!f) exit(2); fseek(f, 0, SEEK_END); long s = ftell(f); fseek(f, 0, SEEK_SET);
    uint32_t *w = malloc((size_t)s); if (fread(w, 1, (size_t)s, f) != (size_t)s) exit(2); fclose(f); *n = (uint32_t)(s / 4); return w; }
static void wr(const char *p, const uint32_t *w, uint32_t n) { FILE *f = fopen(p, "wb"); if (!f || fwrite(w, 4, n, f) != n) exit(2); fclose(f); }
int main(int c, char **v) {
    if (c != 5) return 2;
    uint32_t vn, fn, on = 0, pn = 0, *ov, *of; int before = 0; const char *why = "";
    uint32_t *vs = rd(v[1], &vn), *fs = rd(v[2], &fn);
    int r = nvn_vk_vpack_link(vs, vn, fs, fn, &ov, &on, &of, &pn, &before, &why);
    printf("%d %d %d %d %s\n", nvn_vk_vpack_count(vs, vn, 1), before, r, nvn_vk_vpack_count(fs, fn, 0), why);
    if (r > 0) { wr(v[3], ov, on); wr(v[4], of, pn); }
    free(vs); free(fs); free(ov); free(of); return 0;
}
'''


def common_head(model):
    return f'''OpCapability Shader
%glsl = OpExtInstImport "GLSL.std.450"
OpMemoryModel Logical GLSL450
OpEntryPoint {model} %main "main" IFACE
{'OpExecutionMode %main OriginUpperLeft' if model == 'Fragment' else ''}
DECOS
%void = OpTypeVoid
%fn = OpTypeFunction %void
%f32 = OpTypeFloat 32
%v4 = OpTypeVector %f32 4
%u32 = OpTypeInt 32 0
%c0 = OpConstant %u32 0
%c1 = OpConstant %u32 1
%c2 = OpConstant %u32 2
%c3 = OpConstant %u32 3
'''


def vertex(n=11):
    ids = [f'%o{L}' for L in range(n)]
    deco = ''.join(f'OpDecorate %o{L} Location {L}\n' for L in range(n)) + 'OpDecorate %pos BuiltIn Position\n'
    t = common_head('Vertex').replace('IFACE', ' '.join(ids + ['%pos'])).replace('DECOS', deco)
    t += '%po = OpTypePointer Output %v4\n%pf = OpTypePointer Output %f32\n'
    t += ''.join(f'%k{L}_{c} = OpConstant %f32 {100 * L + c}\n' for L in range(n) for c in range(4))
    t += '%one = OpConstant %f32 1\n%z = OpConstantComposite %v4 %one %one %one %one\n'
    t += ''.join(f'%o{L} = OpVariable %po Output\n' for L in range(n)) + '%pos = OpVariable %po Output\n'
    t += '%main = OpFunction %void None %fn\n%e = OpLabel\nOpStore %pos %z\n'
    for L in range(n):   # 顶点写满 4 个分量（片元不读的分量要被改写到垃圾变量）
        for c in range(4):
            t += f'%a{L}_{c} = OpAccessChain %pf %o{L} %c{c}\nOpStore %a{L}_{c} %k{L}_{c}\n'
    return t + 'OpReturn\nOpFunctionEnd\n'


def fragment(masks, flat=(), whole=None):
    locs = sorted(masks)
    deco = ''.join(f'OpDecorate %i{L} Location {L}\n' for L in locs) + ''.join(f'OpDecorate %i{L} Flat\n' for L in flat)
    deco += 'OpDecorate %out Location 0\n'
    t = common_head('Fragment').replace('IFACE', ' '.join([f'%i{L}' for L in locs] + ['%out'])).replace('DECOS', deco)
    t += '%pi = OpTypePointer Input %v4\n%pf = OpTypePointer Input %f32\n%po = OpTypePointer Output %f32\n'
    t += ''.join(f'%i{L} = OpVariable %pi Input\n' for L in locs) + '%out = OpVariable %po Output\n'
    t += '%main = OpFunction %void None %fn\n%e = OpLabel\n'
    acc = None
    for L in locs:
        for c in range(4):
            if masks[L] >> c & 1:
                t += f'%r{L}_{c} = OpAccessChain %pf %i{L} %c{c}\n%x{L}_{c} = OpLoad %f32 %r{L}_{c}\n'
                if acc:
                    t += f'%s{L}_{c} = OpFAdd %f32 {acc} %x{L}_{c}\n'; acc = f'%s{L}_{c}'
                else:
                    acc = f'%x{L}_{c}'
    if whole is not None:
        t += f'%w = OpLoad %v4 %i{whole}\n'
    return t + f'OpStore %out {acc}\nOpReturn\nOpFunctionEnd\n'


def asm(text, path):
    p = subprocess.run([SAS, '--target-env', 'vulkan1.1', '-o', str(path), '-'], input=text, text=True, capture_output=True)
    if p.returncode:
        raise SystemExit('spirv-as 失败：' + p.stderr[:400])


def dis(path):
    return subprocess.run([DIS, '--raw-id', str(path)], capture_output=True, text=True, check=True).stdout.splitlines()


def effective(lines, sc):
    """访问链结果 id → 有效 (Location, 分量)：变量的 Location/Component + 链下标（无下标 = 0）。垃圾 / 私有变量不计。"""
    loc, comp, const, var = {}, {}, {}, set()
    for l in lines:
        if m := re.match(r'\s*OpDecorate (%\d+) Location (\d+)$', l): loc[m[1]] = int(m[2])
        if m := re.match(r'\s*OpDecorate (%\d+) Component (\d+)$', l): comp[m[1]] = int(m[2])
        if m := re.match(r'\s*(%\d+) = OpConstant %\d+ (\d+)$', l): const[m[1]] = int(m[2])
        if m := re.match(rf'\s*(%\d+) = OpVariable %\d+ {sc}$', l): var.add(m[1])
    out = {}
    for l in lines:
        if m := re.match(r'\s*(%\d+) = OpAccessChain %\d+ (%\d+)(?: (%\d+))?$', l):
            if m[2] in var and m[2] in loc:
                out[m[1]] = (loc[m[2]], comp.get(m[2], 0) + (const[m[3]] if m[3] else 0))
    return out


def stored_consts(lines):
    """顶点：访问链结果 id → 存进去的常量值。"""
    fval = {m[1]: float(m[2]) for l in lines if (m := re.match(r'\s*(%\d+) = OpConstant %\d+ ([0-9.]+)$', l))}
    return {m[1]: fval.get(m[2]) for l in lines if (m := re.match(r'\s*OpStore (%\d+) (%\d+)$', l))}


def raw_reads(lines):
    """原片元：访问链结果 id → (原 Location, 分量)。"""
    loc = {m[1]: int(m[2]) for l in lines if (m := re.match(r'\s*OpDecorate (%\d+) Location (\d+)$', l))}
    const = {m[1]: int(m[2]) for l in lines if (m := re.match(r'\s*(%\d+) = OpConstant %\d+ (\d+)$', l))}
    return {m[1]: (loc[m[2]], const[m[3]]) for l in lines if (m := re.match(r'\s*(%\d+) = OpAccessChain %\d+ (%\d+) (%\d+)$', l)) and m[2] in loc}


fails = []
with tempfile.TemporaryDirectory() as d:
    d = Path(d)
    src = SRC.read_text()
    if A.mutate:
        need(src, A.mutate[0], '接口打包负对照')
        src = src.replace(A.mutate[0], A.mutate[1])
        print('【负对照开始】（--mutate 改坏源码一处，以下按设计红）')
        atexit.register(print, '【负对照结束】')
    (d / 'nvn_vk_varying_pack.h').write_text(src)   # 驱动按 -I 临时目录取这份（负对照改过的）头
    (d / 'drv.c').write_text(DRIVER)
    cc = subprocess.run([A.cc, '-std=gnu11', '-O1', '-g', '-Wall', '-Wextra', '-fsanitize=address,undefined', '-fno-omit-frame-pointer',
                         '-I', str(d), '-o', str(d / 'drv'), str(d / 'drv.c')], capture_output=True, text=True)
    if cc.returncode:
        raise SystemExit('编译失败：' + cc.stderr[:600])

    def case(name, fs_text, expect_slots, expect_why=''):
        asm(vertex(), d / 'v.spv'); asm(fs_text, d / 'f.spv')
        r = subprocess.run([str(d / 'drv'), str(d / 'v.spv'), str(d / 'f.spv'), str(d / 'v2.spv'), str(d / 'f2.spv')], capture_output=True, text=True)
        if r.returncode:
            fails.append(f'{name}：驱动异常退出 {r.returncode} {r.stderr[-300:]}'); return
        nv, before, slots, nf, *why = r.stdout.split(maxsplit=4) + ['']
        slots = int(slots); why = (why[0] if why else '').strip()
        print(f'{name}：顶点 {nv} 片元 {nf} 读到 {before} 槽 → {slots} {why}')
        if slots != expect_slots:
            fails.append(f'{name}：槽数 期望 {expect_slots} 实得 {slots}（{why}）'); return
        if expect_why and expect_why not in why:
            fails.append(f'{name}：原因 期望含「{expect_why}」实得「{why}」')
        if slots < 0:
            return
        for f in ('v2.spv', 'f2.spv'):
            q = subprocess.run([VAL, '--target-env', 'vulkan1.1', str(d / f)], capture_output=True, text=True)
            if q.returncode:
                fails.append(f'{name}：{f} 没过 spirv-val：{q.stderr[:300]}')
        vlines, flines = dis(d / 'v2.spv'), dis(d / 'f2.spv')
        vpos, vval = effective(vlines, 'Output'), stored_consts(vlines)
        written = {vpos[a]: vval.get(a) for a in vpos}                 # (新 Location, 新分量) → 顶点写进去的常量
        fpos, orig = effective(flines, 'Input'), raw_reads(dis(d / 'f.spv'))
        bad = [(orig[a], fpos.get(a), written.get(fpos.get(a))) for a in orig if written.get(fpos.get(a)) != 100 * orig[a][0] + orig[a][1]]
        if bad:
            fails.append(f'{name}：{len(bad)} 处片元读到的不是顶点对应分量：{bad[:3]}')
        used = {p[0] for p in fpos.values()}
        if len(used) != slots:
            fails.append(f'{name}：片元实际用了 {len(used)} 个 Location，报 {slots}')

    case('混合掩码', fragment(MASKS), 9)
    # L0 带 Flat：不能和别的 2 分量合槽 → L4+L5 一槽、L7 单独、L0 单独，满 5 + 3 分量 2 + 3 = 10
    case('插值修饰分组', fragment(MASKS, flat=(0,)), 10)
    case('片元少读一个位置', fragment({k: v for k, v in MASKS.items() if k != 10}), 8)
    case('整变量读', fragment(MASKS, whole=3), -1, '整变量用法')
    case('全满不省槽', fragment({k: 0b1111 for k in MASKS}), -1, '不省槽')

if fails:
    print('【红】接口打包核对失败：\n  ' + '\n  '.join(fails))
    sys.exit(1)
print('接口打包核对全绿：5 个用例')
