#!/usr/bin/env python3
"""Synthetic NSO for the on-device rewrite self-test (native/selftest.c).
Usage: selftest_nso.py <output.nso>

Code starts at module offset 0x100; each function is `<instruction>; ret`:
  0x100 mrs x0, tpidr_el0     0x108 msr tpidr_el0, x0     0x110 mrs x0, tpidrro_el0
  0x118 mov x18, x0           0x120 add x0, x18, #8       0x128 svc #1
Module skeleton as in tests/rewrite_target_test.sh: text[4] = MOD0 offset, MOD0 + 16 =
eh_frame_hdr with one FDE covering the code. Contains no game code or data."""
import argparse
import struct
import sys

RET = 0xd65f03c0
CODE = [0xd53bd040, RET, 0xd51bd040, RET, 0xd53bd060, RET,
        0xaa0003f2, RET, 0x91002240, RET, 0xd4000021, RET]

text = bytearray(0x1000)
struct.pack_into('<II', text, 0, 0x14000040, 0x1000)
struct.pack_into('<%dI' % len(CODE), text, 0x100, *CODE)
ro = bytearray(0x1000)
EH, EF = 0x100, 0x200
struct.pack_into('<4sIIIii', ro, 0, b'MOD0', 0, 0, 0, EH, EH + 0x20)
struct.pack_into('<BBBBiIii', ro, EH, 1, 0x1B, 0x03, 0x3B, (0x1000 + EF) - (0x1000 + EH + 4), 1,
                 0x100 - (0x1000 + EH), (0x1000 + EF + 0x18) - (0x1000 + EH))
cie = struct.pack('<II', 0x14, 0) + bytes([1]) + b'zR\0' + bytes([4, 0x78, 30, 1, 0x1B]) + bytes(7)
ro[EF:EF + 0x18] = cie
f = 0x1000 + EF + 0x18
struct.pack_into('<IIii', ro, EF + 0x18, 0x10, (f + 4) - (0x1000 + EF), 0x100 - (f + 8), 4 * len(CODE))
data = bytes(0x1000)
h = bytearray(0x100)
h[:4] = b'NSO0'
for k, (mo, seg) in enumerate(((0, text), (0x1000, ro), (0x2000, data))):
    struct.pack_into('<III', h, 0x10 + 0x10 * k, 0x100 + 0x1000 * k, mo, len(seg))
    struct.pack_into('<I', h, 0x60 + 4 * k, len(seg))
h[0x40:0x50] = b'S2A-selftest\0\0\0\0'
SDK_ENTRIES = ['_init_libc0', 'nnosInitialize', '_init_libc1', 'nninitInitializeSdkModule',
               'nninitStartup', '_init_libc2', 'nnMain']


def with_sdk_entries(module, names=SDK_ENTRIES):
    """同一份合成模块，额外导出运行时要求的 7 个 SDK 入口（各一条 ret；nnMain 返回 0）。
    names 为空 = 只有空符号的动态符号表（非 SDK 程序，--homebrew）。

    loader 的口径（runtime/src/loader.c parse_dynamic）：
      MOD0+4 = dynamic 表相对 MOD0 的偏移；DT_SYMTAB/DT_STRTAB 的 d_ptr 相对模块基址；
      符号数 = (strtab - symtab) / 24，所以 .dynstr 必须紧跟在 .dynsym 后面、不能有填充。
    """
    # 文件偏移（段在文件里从 0x100 起，每段 0x1000）：text 0x100、ro 0x1100、data 0x2100；
    # 段内偏移与 vaddr 一致（ro 的 vaddr 是 0x1000），所以 MOD0/符号表用段内偏移即可。
    text_loc, ro_loc, data_loc = 0x100, 0x1100, 0x2100
    base = bytearray(module)
    text = bytearray(base[text_loc:text_loc + 0x1000])
    ro = bytearray(base[ro_loc:ro_loc + 0x1000])
    # 入口桩放在 text 的 0x400 起：ret 一格；nnMain 用 mov w0,#0; ret
    stubs = [(0x400, [RET]), (0x408, [0x52800000, RET])]
    for offset, code in stubs:
        struct.pack_into('<%dI' % len(code), text, offset, *code)
    # eh_frame_hdr 在 ro+0x100、FDE 在 ro+0x200（基类模块已经写好、且是相对编码，不能搬），
    # 所以动态表和字符串表放到 0x300 之后。
    dyn_off, sym_off = 0x300, 0x340
    str_off = sym_off + 24 * (1 + len(names))       # 7 个入口时 = 0x400（.dynstr 紧跟 .dynsym）
    ro_va = 0x1000                                  # ro 段的模块内地址：DT_* 的 d_ptr 用它做基
    dyn = struct.pack('<QQQQQQ', 6, ro_va + sym_off, 5, ro_va + str_off, 0, 0)   # DT_SYMTAB, DT_STRTAB, DT_NULL
    strings = bytearray(b'\0')                                       # 索引 0 保留空名，真名从 1 起
    symbols = [struct.pack('<IBBHQQ', 0, 0, 0, 0, 0, 0)]           # 索引 0：空符号（24 字节）
    for index, name in enumerate(names):
        encoded = name.encode() + b'\0'
        st_name = len(strings)
        strings += encoded
        stub = 0x400 if index != len(names) - 1 else 0x408
        symbols.append(struct.pack('<IBBHQQ', st_name, 0x12, 0, 1, stub, 0))   # STB_GLOBAL|STT_FUNC
    symtab = b''.join(symbols)
    if len(symtab) != (str_off - sym_off):
        raise SystemExit(f'dynsym size {len(symtab)} does not fit 0x{str_off - sym_off:x}')
    struct.pack_into('<4sIIIii', ro, 0, b'MOD0', dyn_off, 0, 0, 0x100, 0x120)
    ro[dyn_off:dyn_off + len(dyn)] = dyn
    ro[sym_off:str_off] = symtab
    ro[str_off:str_off + len(strings)] = strings
    out = bytearray(base)
    out[text_loc:text_loc + 0x1000] = text
    out[ro_loc:ro_loc + 0x1000] = ro
    return bytes(out)


# 编出下面指令字的编译器（homebrew_fixture_build.py --emit 打印）：别的版本编出的字节不同，单测只在版本相同时逐字节比
HOMEBREW_CC = 'Apple clang version 21.0.0 (clang-2100.4.1.1)'
HOMEBREW_CODE = bytes.fromhex(
    'ffc302d16a0a8052500680522b088052af0580520d0980524e0880524c078052a80c8052eac30139f0c70139c90d8052'
    'e0c30191ebcb01398101805212068052efcf0139710c8052edd30139eed70139ecdb0139e8df0139880e8052e9e30139'
    '490e8052e8e70139280f8052e9eb0139e8ef0139e10400d481008052c2ff8f12e3031faa210500d4e90300aa02000010'
    'e0030191e1031faac10000d4e80300aa320d0033c10300d4eac30139ca0e8052f0c70139700e8052e0c30191ebcb0139'
    '0b048052c1038052efcf01392f0d0012edd30139ed5d0111ff290071eed701392e1d0453ecdb01394c328d1a0d068052'
    '2d1d0433cf5d0111df2900712e2d0853f0df0139ad318f1a0f068052eae301392f2d0833d05d0111df2900712e3d0c53'
    'f1e70139ef31901a10068052ebeb0139303d0c33ebef0139df290071ec130239cc5d01110e068052ed0f02392d4d1053'
    '0c328c1a2e4d1033ec070239307d1d53ac5d0111bf2900712d5d1453cc318c1a0e068052ef0b0239ec0302392e5d1433'
    '2c6d1853af5d0111bf2900710d068052ce318f1a2d6d18338f5d01119f2900712c7d1c53eeff0139ad318f1a1f160071'
    'ebf301398e051c328c5d0111edfb0139cc318c1a0d068052eb170239ecf701390c0d00120d0d00338b5d01119f290071'
    '0c1d0453ab318b1a0d0680520f068052eb3702390d1d04330b2d08538e5d01119f2900710c068052ad318e1a0c2d0833'
    '6e5d01117f2900710b3d0c530f3d0c33ed3302398c318e1a0e0680526d5d01117f2900710b4d1053ec2f0239ec318d1a'
    '0d0680520d4d1033ec2b02396c5d01117f2900710b5d14530e5d1433ac318c1a0d6d185309068052ec2702396c5d0111'
    '7f290071cb318c1a096d1833ac5d0111bf2900710d7d1c53087d1d53eb23023929318c1aab051c32ac5d01111f150071'
    '68318c1ae91f02392b008052e81b023968ae8d524807a072e10400d4e81300f9880080d2e18300914801c0f2e10300d4'
    'e02f00b90800f0f269d03bd53f1100b9282d00a96bca8852e803012a6b28a9723f1900f9e00308aa2b7d02a969ca8852'
    '69e8a972210400d4e03300b9200300356cd03bd58d0540b96d00f8378d0080520c0000148d0940b970008052ae110153'
    'af210553bf010072ad0080520d028d1aee010e0bcd010d0bad0d0011ad111e128c090d8b8d0140b9bf01096b61000054'
    '8c0940b902000014acd59b52ec3300b98d0080d26cd03bd58b1100b94d01c0f28a2500b9e00308aa8d0100f92d00c0d2'
    '8d4101f8cdcdced28d4ceef28dc101f8210400d4e03700b960000034e8031faa1e0000146ad03bd5480540b98800f837'
    'e8031faa8c00805210000014480940b96c0080520d1101530e2105531f010072a80080528c01881aad010e2b60000054'
    '48596cb802000014e8031faaac010c0b8c0d00118c111e124a090c8b4c0140b99f01096b610000544a0940b902000014'
    'aad59b52ea3700b96a0a80524c068052efc30191eac301392a088052ed031faaecc701394c0180520e048052eacb0139'
    'aa0580520c00b072eacf01390a098052ef510091ead301394a088052f0b30091ead701394a078052eadb01396a0e8052'
    'eadf0139aa0d8052eae301390a00b452eee70139eeeb0139eeef0139116a6db81206805200068052ad110091ee811f38'
    '210e0012320e0033221e0453235c01113f28007101068052201e04335232831a232e08535f280071425c0111212e0833'
    'f20100391230821a605c01117f280071f2f11f38030680523230801a203e0c5301068052f2e11f38213e0c33324e1053'
    '025c01111f280071000680522130821a204e1033425e01115f2a0071325e1453235e1433e1d11f380030821a02068052'
    '415e01115f2a0071326e1853e0c11f386030811a01068052e0b11f38216e1833405e01115f2a0071327e1c53227e1c33'
    '2030801a3f020a6b525e0111e0a11f385130921abf3100f1f1911f38ef25009161f8ff54e0c30191e1048052e10400d4'
    '0104a052210000d460000034e1031f2a040000140202a052e3031faaa10200d48e0080526dd03bd5a11100b9ae310029'
    '8e0080d26c00c0d22e00d0f2ac4102f80c02e0d2eefffff2ab2100b9ae0500f9acc102f8bf3500b9a0000034ec031f2a'
    'e02f00b9ec3300b905000014e00308aa210400d4e0ff052940080034e00308aaec058052880c8052ec230039ad0c8052'
    '8e0e8052e8270039c80e80526f0c8052ed2b00390d0d8052900080d2e82f00391002a0f2ec330039cc0d80521001c0f2'
    'ec370039e83b0039ed3f0039ed0d8052ed4300396d0e8052ed470039ad058052ee4b0039ed4f0039ef530039ef230091'
    'ee5700394e0e8052f1fd62d3f2fd44d3ee5b00398e0d8052ee5f0039310a1e12ff630039520e0412ff670039ff6b0039'
    'ff6f0039ff730039ff770039ff7b0039ff7f00396ed03bd5d00100f910028052d03d01292f02122acf1100b9cb2100b9'
    '0b008012df4102f8df2d00b9210400d4e03700b9eb8303f8000400356bd03bd56e0540b90e01f8378e00805211000014'
    '6cd03bd58d0540b90d0ef8378d008052790000146e0940b971008052cf110153d0210553df010072ae0080522e028e1a'
    '0f020f0bee010e0bce0d0011ce111e126b090e8b6e0140b9df01096b61000054690940b902000014a9d59b526e2d4229'
    'e9bb0629eb3f00b9690a80528b028052e9c3013949068052e9c7013929088052e9cb013909098052edcf0139e9d30139'
    '49088052e9d7013949078052e9db0139e9b30091ecdf0139ecc30191e8e3013908048052e8e70139e8eb0139e8ef0139'
    '2e4540b80f068052100680528d010b8b6b250091d10d0012cf0d0033d21d0453205e01113f2a0071d01d0433d12d0853'
    'ef31801a405e01115f2a007112068052af010039d22d08330f32801a305e01113f2a0071aff11f38110680524f32901a'
    'd03d0c53d13d0c33afe11f38cf4d105300068052125e01111f2a0071100680523132921ad04d1033f25d0111ff290071'
    'cf5d1453c05d1433b1d11f381032921a12068052f15d0111ff290071cf6d1853b0c11f381030911a11068052b0b11f38'
    'd16d1833f05d0111ff290071cf7d1c53d27d1c333032901adf010a6ba8811f38ef5d0111b0a11f384e328f1a7f0501f1'
    'ae911f3861f8ff54e0c3019121078052e10400d4e10000d48d0940b970008052ae110153af210553bf010072ad008052'
    '0d028d1aee010e0bcd010d0bad0d0011ad111e128c090d8b8d0140b9bf01096b610000548d0940b902000014add59b52'
    '8c1140b9ed2f00b933ffff17'
)


def homebrew(module):
    """非 SDK 程序夹具（#3631，源码 android/tools/homebrew_fixture.c，指令字由 homebrew_fixture_build.py 编出）。

    骨架同上：text[0] = b 0x100、text[4] = MOD0 偏移（同 libnx crt0 的头两个字），入口函数从 0x100 起；
    FDE 改成覆盖整个入口函数（改写器按它找代码）；动态符号表只有空符号，7 个 SDK 入口一个都没有。
    模块 ID 换成 S2A-homebrew，不与改写自检模块撞缓存。"""
    out = bytearray(with_sdk_entries(module, names=[]))
    text_loc, ro_loc = 0x100, 0x1100
    if 0x100 + len(HOMEBREW_CODE) > 0x1000:
        raise SystemExit('homebrew fixture code does not fit the text segment')
    out[text_loc + 0x100:text_loc + 0x100 + len(HOMEBREW_CODE)] = HOMEBREW_CODE
    fde = ro_loc + 0x200 + 0x18                     # FDE：长度、CIE 指针、起点（相对）、范围
    struct.pack_into('<I', out, fde + 12, len(HOMEBREW_CODE))
    out[0x40:0x60] = b'S2A-homebrew'.ljust(0x20, b'\0')
    return bytes(out)


parser = argparse.ArgumentParser(description='synthetic NSO for the rewrite self-test / synthetic packages')
parser.add_argument('output')
parser.add_argument('--sdk-entries', action='store_true',
                    help='also export the SDK entries the game runtime requires (synthetic package chain)')
parser.add_argument('--homebrew', action='store_true',
                    help='a program built without the official SDK (#3631): entry code at 0x100, no SDK entries')
args = parser.parse_args()
module = bytes(h) + bytes(text) + bytes(ro) + data
if args.sdk_entries and args.homebrew:
    raise SystemExit('--sdk-entries and --homebrew are exclusive')
if args.sdk_entries:
    module = with_sdk_entries(module)
if args.homebrew:
    module = homebrew(module)
with open(args.output, 'wb') as out:
    out.write(module)
