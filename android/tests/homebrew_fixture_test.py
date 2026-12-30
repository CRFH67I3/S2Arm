#!/usr/bin/env python3
"""非 SDK 程序夹具（#3631，android/tools/homebrew_fixture.c → selftest_nso.py --homebrew）。

期望值都是手写的，不跑起局层：
  ① 源码在本机 clang 上编得出只有 .text、没有重定位的代码（homebrew_fixture_build.py 自己拒别的）；本机 clang 与嵌入时的
     编译器版本相同时，再逐字节比嵌进 selftest_nso.py 的指令字（版本不同编出的字节本来就不同，只说明不比）。没有能出 aarch64 ELF 的 clang 整项跳过；
  ② 打出来的 NSO：text[0] = b 0x100、text[4] = MOD0 偏移，入口函数在 0x100，FDE 覆盖整个函数，模块 ID 是 S2A-homebrew，
     动态符号表只有空符号、整份文件里没有任何一个 SDK 入口名；
  ③ 夹具发的系统调用正好是手列的这几个，而且每个都在 runtime/src/gate.c 的已实现表里——第②层（系统调用）不用为它补号。
"""
import pathlib
import re
import shutil
import struct
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[2]
NSO_TOOL = ROOT / 'android/tools/selftest_nso.py'
BUILD_TOOL = ROOT / 'android/tools/homebrew_fixture_build.py'
SDK_ENTRIES = ['_init_libc0', 'nnosInitialize', '_init_libc1', 'nninitInitializeSdkModule', 'nninitStartup', '_init_libc2', 'nnMain']
# 手列：OutputDebugString 0x27、GetInfo 0x29、QueryMemory 0x06、GetSystemTick 0x1E、ConnectToNamedPort 0x1F、
#       SendSyncRequest 0x21、SetHeapSize 0x01、CreateTransferMemory 0x15、ExitProcess 0x07
EXPECTED_SVCS = {0x27, 0x29, 0x06, 0x1E, 0x1F, 0x21, 0x01, 0x15, 0x07}

failures = []


def check(ok, what):
    print(('ok   ' if ok else 'FAIL ') + what)
    if not ok:
        failures.append(what)


def embedded_cc():
    m = re.search(r"^HOMEBREW_CC = '([^']*)'$", NSO_TOOL.read_text(), re.M)
    return m.group(1) if m else None


def embedded_code():
    text = NSO_TOOL.read_text()
    m = re.search(r"HOMEBREW_CODE = bytes\.fromhex\(\n((?:    '[0-9a-f]+'\n)+)\)", text)
    if not m:
        raise SystemExit('FAIL selftest_nso.py 里找不到 HOMEBREW_CODE')
    return bytes.fromhex(''.join(re.findall(r"'([0-9a-f]+)'", m.group(1))))


def clang_for_aarch64_elf():
    cc = shutil.which('clang')
    if not cc:
        return None
    with tempfile.TemporaryDirectory() as tmp:
        src = pathlib.Path(tmp) / 'p.c'
        src.write_text('int f(void) { return 0; }\n')
        r = subprocess.run([cc, '-target', 'aarch64-none-elf', '-c', str(src), '-o', str(src.with_suffix('.o'))],
                           capture_output=True)
        return cc if r.returncode == 0 else None


code = embedded_code()

# ① 嵌入的指令字与源码一致
cc = clang_for_aarch64_elf()
if cc:
    built = subprocess.run([sys.executable, str(BUILD_TOOL), '--cc', cc], capture_output=True, text=True)
    check(built.returncode == 0, f'① 本机 clang 编得出只有 .text、没有重定位的夹具代码（{built.stderr.strip()[-200:] or cc}）')
    version = subprocess.run([cc, '--version'], capture_output=True, text=True).stdout.splitlines()[0]
    if built.returncode == 0 and version == embedded_cc():
        check(bytes.fromhex(built.stdout.strip()) == code, f'① 嵌入的 {len(code)} 字节与现编一致（同一编译器 {version}）')
    else:
        print(f'skip ① 逐字节比：本机「{version}」≠ 嵌入时「{embedded_cc()}」')
else:
    print('skip ① 本机 clang 出不了 aarch64 ELF，不比对嵌入指令字（②③照跑）')

# ② NSO 结构
with tempfile.TemporaryDirectory() as tmp:
    nso = pathlib.Path(tmp) / 'main'
    subprocess.run([sys.executable, str(NSO_TOOL), '--homebrew', str(nso)], check=True)
    data = nso.read_bytes()
text = data[0x100:0x1100]
ro = data[0x1100:0x2100]
b0, mod0 = struct.unpack_from('<II', text, 0)
check(b0 == 0x14000040 and mod0 == 0x1000, 'text[0] = b 0x100、text[4] = MOD0 偏移 0x1000')
check(text[0x100:0x100 + len(code)] == code, '入口函数在 text+0x100')
check(ro[:4] == b'MOD0', 'ro 段开头是 MOD0')
dyn_rel, = struct.unpack_from('<i', ro, 4)
tags = {}
for i in range(8):
    tag, val = struct.unpack_from('<qQ', ro, dyn_rel + 16 * i)
    if tag == 0:
        break
    tags[tag] = val
check(6 in tags and 5 in tags and tags[5] - tags[6] == 24, '动态段有 DT_SYMTAB / DT_STRTAB，符号表只有 1 个（空符号）')
fde = 0x200 + 0x18
check(struct.unpack_from('<I', ro, fde + 12)[0] == len(code), 'FDE 覆盖整个入口函数')
check(data[0x40:0x4c] == b'S2A-homebrew', '模块 ID 是 S2A-homebrew')
check(not any(name.encode() in data for name in SDK_ENTRIES), '整份 NSO 里没有任何一个 SDK 入口名')

# ③ 系统调用：AArch64 svc #imm = 0xd4000001 | imm << 5
svcs = {(w >> 5) & 0xffff for (w,) in struct.iter_unpack('<I', code) if w & 0xffe0001f == 0xd4000001}
check(svcs == EXPECTED_SVCS, f'夹具发的系统调用正好是手列的 {len(EXPECTED_SVCS)} 个（读到 {sorted(hex(x) for x in svcs)}）')
gate = (ROOT / 'runtime/src/gate.c').read_text()
m = re.search(r'k_svc_impl\[3\] = \{0x([0-9a-f]+)ull, 0x([0-9a-f]+)ull, 0x([0-9a-f]+)ull\}', gate)
impl = [int(x, 16) for x in m.groups()] if m else None
missing = sorted(hex(n) for n in EXPECTED_SVCS if not impl or not (impl[n >> 6] >> (n & 63)) & 1)
check(impl is not None and not missing, f'夹具用到的系统调用都在 gate.c 已实现表里（缺 {missing or "无"}）')

if failures:
    raise SystemExit(f'FAIL homebrew_fixture: {len(failures)} 项')
print('PASS homebrew_fixture')
