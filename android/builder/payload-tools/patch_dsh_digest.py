#!/usr/bin/env python3
"""Payload-copy patch: make dsh_batch.src_digest() survive the builder payload's pruned tree.

The payload archives pack/runtime/android/tools/launchers/graphics/translator/services — NOT
compat/ — so the ProjectReference closure of S2A.DshVkLib.csproj (→ S2A.Dsh → the compat Ryujinx
sources) names files the guest never has. Upstream src_digest() unconditionally opens every
referenced csproj, so in the payload dsh_vklib.py's prebuilt() would always miss
(FileNotFoundError → OSError → None → need_prebuilt() red) and the prebuilt tool could never
hit, red on every direct stage. The guard skips missing projects; the shipped .src_digest
sidecar is computed over the SAME pruned file set (prebuilt_vklib.sh extracts the same archive
list and applies this same patch first), so packager and guest still agree: the digest pins
exactly the sources the payload carries. Upstream engines (bundle_engine.py) compute over full
snapshots and never need this.

    python3 patch_dsh_digest.py <dsh_batch.py>
"""
import sys

p = sys.argv[1]
s = open(p, encoding='utf-8').read()
old = "                if kind == 'ProjectReference': todo.append(f)\n"
new = ("                # builder 载荷副本：compat 闭包不随包（裁剪），缺的工程跳过——发版侧 .src_digest\n"
       "                #   按同一裁剪集算（prebuilt_vklib.sh 的 archive 树，同一补丁），两边同一函数同一文件集\n"
       "                if kind == 'ProjectReference' and os.path.isfile(f): todo.append(f)\n")
assert old in s, 'src_digest ProjectReference marker not found'
assert 'and os.path.isfile(f): todo.append' not in s, 'digest guard already applied'
open(p, 'w', encoding='utf-8').write(s.replace(old, new, 1))
print('patched dsh_batch.src_digest for the pruned payload tree')
