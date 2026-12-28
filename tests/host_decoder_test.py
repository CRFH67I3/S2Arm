#!/usr/bin/env python3
"""pack/orch/host_decoder.py（要不要游戏自带解码器 Oodle / LZ5）单测：python3 tests/host_decoder_test.py
夹具按各格式公开布局手写最小文件头（不跑被测实现推期望），期望按头注判法手写：
  ① Unreal pak 版本 11、尾部方法名表有 Oodle → 要；同版本只有 Zlib → 不要
  ② Unreal pak 版本 4（旧版，方法在逐条目标志里）→ 要（11-05 勇者斗恶龙 XI S pakchunk0/1-Switch.pak 是版本 4）
  ③ IoStore .utoc 方法名表有 Oodle → 要；只有 Zlib → 不要
  ④ Trinity：data.trpfs（ONEPACK）+ data.trpfd → 要；只有 .trpfs 没有 .trpfd → 不要
  ⑤ PKZ 一个 OodleKraken 成员 → 要；只有 None 成员 → 不要
  ⑨ HGPAK（无人深空）：压缩档案、末块存储长 ≠ 原长 0x80 也 ≠ 0x20000 → 要；末块存储长 = 原长（原样存）→ 不要；不压缩的档案 → 不要
  ⑩ id Tech 资源包（IDCL 12）：着色器条目压缩方式 2 → 要；着色器条目不压缩 → 不要；压缩的是非着色器条目 → 不要
  ⑥ 追加内容目录里的也算；空目录 / 不存在的目录 → 不要
  ⑮ UE3 式包（12-17 #3288）：压缩段链走到文件尾 → 要；不压缩的 UE3 包 → 不要；同标签的 UE4 .uasset → 不要
  ⑯ Frostbite 数据卷（12-21 #3315）：*.cas 块链里有 Oodle 块 → 要；全是不压缩块 → 不要；同样字节不叫 .cas → 不要（Windows 判定与 Mac decoder_need 同判）
  ⑦ 本模块的 ONEPACK = shader_split.py 的 ONEPACK（同一魔数两处，钉住不漂）
  ⑧ Windows 一键出包：解包后要游戏解码器 → 编 gamedec、设 DM_OODLE_HOST / DM_OODLE_MODULES 往下走；gamedec 编不出 → 打黄照常往下、不设 DM_OODLE_HOST（12-28 起不再退 75，oneclick_win.host_decoder_gate）
  ⑪ uepak.oodle_host_find：宿主是 gamedec 时模块目录认 exefs/main；Mac 宿主照旧要 main.fixups.tsv
  ⑫ Windows 一键出包的运行时 GLSLC 门（oneclick_win.glslc_need / glslc_gate；11-05 普查 c1105_r4 GRID Autosport 跑到直连库才报「没有 Mac 宿主」rc=1）：
     替身判据（同 glslc_offline 主流程）——需要且认出源码 → 要；需要但认不出源码（运行时现编）→ 不要；不需要 → 不要（且不去找源码）。
     门（12-07 起出包期离线编走 gamedec 的 GLSLC 模式，不再降级成运行时现编）：要 → 拿 gamedec、DM_GLSLC_HOST = 它、照常往下，计时表最后一步是「编游戏解码器」；
     要但 gamedec 拿不到 → 退 75、点名缺 gamedec、不设 DM_GLSLC_HOST（负对照：不许悄悄降级）；不要 → 照常往下、不设、不拿 gamedec；设了 DM_GLSLC_HOST → 不判、照常往下"""
import os, struct, subprocess, sys, tempfile
from pathlib import Path

R = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(R))
os.environ['S2A_ROMFS_WALK'] = 'off'
from pack.orch import host_decoder, oneclick_win   # noqa: E402

bad = 0
def chk(name, want, got):
    global bad
    ok = want == got; bad += not ok
    print(f'{"通" if ok else "不通"} {name}：期望 {want!r} → 真结果 {got!r}')

MAGIC = 0x5A6F12E1   # Unreal pak 尾部魔数
def pak_v11(methods):   # 版本 ≥ 8 的尾部（0xcd 字节）：加密 u8、魔数、版本、索引偏移 / 长、SHA-1 20、5 个方法名各 32 字节
    names = b''.join(m.encode().ljust(32, b'\0') for m in methods + [''] * (5 - len(methods)))
    return b'\0' * 64 + b'\0' + struct.pack('<IIQQ', MAGIC, 11, 0, 0) + b'\0' * 20 + names
def pak_v4():   # 旧版尾部（0x2d 字节）：加密 u8、魔数、版本、索引偏移 / 长、SHA-1
    return b'\0' * 64 + b'\0' + struct.pack('<IIQQ', MAGIC, 4, 0, 0) + b'\0' * 20
def utoc(methods):   # FIoStoreTocHeader 144 字节（版本 3：没有种子 / 溢出表），0 个条目、0 个块，之后是方法名表（每名 32 字节）
    h = bytearray(144); h[:16] = b'-==--==--==--==-'; h[16] = 3
    struct.pack_into('<9I', h, 20, 144, 0, 0, 12, len(methods), 32, 65536, 0, 1)
    return bytes(h) + b''.join(m.encode().ljust(32, b'\0') for m in methods)
def pkz_file(methods):   # 头 32 字节：pkzl、u64 文件长、u32 条目数 / 索引偏移 / 名字表长；每条 32 字节（名偏移、方法名偏移、原长、偏移、存储长）
    names = b''; off = {}
    for s in ['a', *methods]:
        if s not in off: off[s] = len(names); names += s.encode() + b'\0'
    n = len(methods); table = 32; data_at = table + 32 * n + len(names)
    rows = b''.join(struct.pack('<IIQQQ', off['a'], off[m], 4, data_at, 4) for m in methods)
    body = rows + names + b'DATA'
    return b'pkzl' + b'\0' * 4 + struct.pack('<Q', 32 + len(body)) + struct.pack('<III', n, table, len(names)) + b'\0' * 4 + body

CH = 0x20000
def hgpak_file(csz, comp=1):   # 头：HGPAK 魔数、u64 版本 2 / 文件数 / 块数 / 压缩 / 数据起点 D；1 个文件 {16 字节哈希, 偏移 D, 长 CH + 0x80}；块存储长表；块按 16 对齐接在 D 后
    n, c = 1, len(csz) if comp else 0; D = (0x30 + 32 * n + 8 * c + 15) & ~15
    h = b'HGPAK\0\0\0' + struct.pack('<5Q', 2, n, c, comp, D) + struct.pack('<16sQQ', b'h' * 16, D, CH + 0x80) + (struct.pack(f'<{c}Q', *csz) if comp else b'')
    h = h.ljust(D, b'\0'); body = b''.join(b'z' * ((s + 15) & ~15) for s in csz) if comp else b'z' * (CH + 0x80)
    return h + body
def idcl_file(kind, how):   # 头 0x80：IDCL 12；+0x20 条目数 1 / 依赖 0 / 依赖索引 0 / 字符串索引 2；+0x38 字符串表长、偏移 0x80、依赖 0、条目 0xC0、特殊 0、依赖索引 0xB0、数据 0x150
    strs = kind.encode() + b'\0x\0'
    h = bytearray(0x80); h[:8] = b'IDCL' + struct.pack('<I', 12)
    struct.pack_into('<4I', h, 0x20, 1, 0, 0, 2); struct.pack_into('<7Q', h, 0x38, len(strs), 0x80, 0, 0xC0, 0, 0xB0, 0x150)
    st = struct.pack('<QQQ', 2, 0, len(kind) + 1) + strs
    e = bytearray(0x90); struct.pack_into('<Q', e, 0x20, 0); struct.pack_into('<3Q', e, 0x38, 0x150, 4, 8); e[0x70] = how
    return bytes(h) + st.ljust(0x30, b'\0') + struct.pack('<QQ', 0, 1) + bytes(e) + b'DATA'

def case(files, aoc=None):
    with tempfile.TemporaryDirectory() as t:
        for rel, b in files.items(): p = Path(t, 'romfs', rel); p.parent.mkdir(parents=True, exist_ok=True); p.write_bytes(b)
        for rel, b in (aoc or {}).items(): p = Path(t, 'aoc', '0', rel); p.parent.mkdir(parents=True, exist_ok=True); p.write_bytes(b)
        Path(t, 'romfs').mkdir(exist_ok=True)
        return len(host_decoder.need([str(Path(t, 'romfs')), str(Path(t, 'aoc', '0')), str(Path(t, 'nope'))]))

chk('① pak 版本 11 有 Oodle → 要', 1, case({'Game/Paks/a.pak': pak_v11(['Oodle'])}))
chk('① pak 版本 11 只有 Zlib → 不要', 0, case({'Game/Paks/a.pak': pak_v11(['Zlib'])}))
chk('② 旧版 pak 版本 4 → 要', 2, case({'J/Paks/pakchunk0-Switch.pak': pak_v4(), 'J/Paks/pakchunk1-Switch.pak': pak_v4()}))
# ⑰ 认不出的 Unreal pak 一律按要算（12-28 #3387：Windows 出包没判出 MK12-Switch.pak 要解码器，抽取到 ue_pak 才红「没有宿主」、直连库 0 支）；
#   只有正面证明全是不压缩或本仓库自己能解的方式（Zlib / Gzip / Zstd、空槽）才判不要；文件尾没有 Unreal 魔数的 .pak 是别家引擎的，不归这道闸
#   （12-28 扫游戏库 210 款、44 款有 .pak：Retro RFRM 3 款、RE 引擎 KPKA 3 款、zip 式 PK 2 款；Unreal pak 有 36 款，新旧判法逐款一致、0 款漏判）。每个 pak 都在 host_decoder.paks 里留一行（版本 / 方法名表 / 判定）
chk('⑰ pak 文件尾有 Unreal 魔数但布局认不出（版本 99）→ 要', 1, case({'MK/Paks/MK12-Switch.pak': b'\x01' * 300 + struct.pack('<IIQQ', MAGIC, 99, 0, 0) + b'\0' * 40}))
chk('⑰ 负对照：别家引擎的 .pak（Retro RFRM 头、文件尾没有 Unreal 魔数）→ 不要', 0, case({'MiscData.pak': b'RFRM' + b'\x01' * 1000}))
chk('⑰ 负对照：RE 引擎的 .pak（KPKA 头）→ 不要', 0, case({'re_chunk_000.pak': b'KPKA\x04\0\0\0' + b'\x02' * 2000}))
chk('⑰ 负对照：zip 式 .pak（PK 头，一款开放世界丧尸游戏 / 一款合作射击）→ 不要', 0, case({'DataPC.pak': b'PK\x03\x04' + b'\x03' * 3000}))
chk('⑰ 负对照：pak 版本 11 方法表 Zstd / Zlib（12-28 扫库 1 款）→ 不要', 0, case({'Game/Paks/z.pak': pak_v11(['Zstd', 'Zlib'])}))
chk('⑰ pak 版本 11 方法名不以 Oodle / LZ5 开头、也不是自解的（Kraken）→ 要', 1, case({'Game/Paks/a.pak': pak_v11(['Kraken'])}))
chk('⑰ pak 版本 11 方法名混了一个认不出的（Zlib + Custom）→ 要', 1, case({'Game/Paks/a.pak': pak_v11(['Zlib', 'Custom'])}))
chk('⑰ 负对照：pak 版本 11 方法表全空（不压缩）→ 不要', 0, case({'Game/Paks/a.pak': pak_v11([])}))
chk('⑰ 负对照：pak 版本 11 只有 Zlib / Gzip / Zstd → 不要', 0, case({'Game/Paks/a.pak': pak_v11(['Zlib', 'Gzip', 'Zstd'])}))
chk('⑰ 空文件 .pak（没有 Unreal 魔数）→ 不要', 0, case({'Game/Paks/empty.pak': b''}))
_of = host_decoder.romfs_list.open_file
def _boom(*a, **k): raise OSError(5, 'Input/output error')
host_decoder.romfs_list.open_file = _boom
try: chk('⑰ pak 打不开（读文件出错）→ 要', 1, case({'Game/Paks/a.pak': pak_v11(['Zlib'])}))
finally: host_decoder.romfs_list.open_file = _of
case({'Game/Paks/a.pak': pak_v11(['Zlib']), 'Game/Paks/b.pak': pak_v11(['Oodle']), 'Game/Paks/c.pak': b'\x01' * 64 + struct.pack('<I', MAGIC) + b'\x01' * 64, 'd.pak': b'KPKA' + b'\x01' * 64})
chk('⑰ 判定日志：四个 pak 各一行', 4, len(host_decoder.paks))
chk('⑰ 判定日志：Zlib 那个写「版本 11、Zlib、不要」', True, any(l.startswith('Game/Paks/a.pak：版本 11，方法名表 Zlib → 不要') for l in host_decoder.paks))
chk('⑰ 判定日志：有魔数认不出布局那个写「布局认不出、要」', True, any(l.startswith('Game/Paks/c.pak：版本 -') and '布局认不出' in l and '→ 要' in l for l in host_decoder.paks))
chk('⑰ 判定日志：别家引擎那个写「不是 Unreal pak、不要」', True, any(l.startswith('d.pak：') and '→ 不要（不是 Unreal pak' in l for l in host_decoder.paks))
chk('③ .utoc 有 Oodle → 要', 1, case({'Game/Paks/g.utoc': utoc(['Zlib', 'Oodle'])}))
chk('③ .utoc 只有 Zlib → 不要', 0, case({'Game/Paks/g.utoc': utoc(['Zlib'])}))
chk('④ Trinity .trpfs + .trpfd → 要', 1, case({'arc/data.trpfs': b'ONEPACK\0' + b'\0' * 24, 'arc/data.trpfd': b'\0' * 32}))
chk('④ 只有 .trpfs 没有 .trpfd → 不要', 0, case({'arc/data.trpfs': b'ONEPACK\0' + b'\0' * 24}))
chk('⑤ PKZ 有 OodleKraken 成员 → 要', 1, case({'root_000.pkz': pkz_file(['OodleKraken', 'None'])}))
chk('⑤ PKZ 只有 None 成员 → 不要', 0, case({'root_000.pkz': pkz_file(['None'])}))
chk('⑨ HGPAK 末块存储长 0x40（≠ 原长 0x80、≠ 0x20000）→ 要', 1, case({'GAMEDATA/PCBANKS/NMSARC.Shaders.pak': hgpak_file([CH, 0x40])}))
chk('⑨ HGPAK 两块都原样存（0x20000 + 原长 0x80）→ 不要', 0, case({'GAMEDATA/PCBANKS/NMSARC.A.pak': hgpak_file([CH, 0x80])}))
chk('⑨ HGPAK 不压缩 → 不要', 0, case({'GAMEDATA/PCBANKS/NMSARC.B.pak': hgpak_file([], comp=0)}))
chk('⑩ IDCL 着色器条目 Oodle（2）→ 要', 1, case({'base/gameresources.resources': idcl_file('renderProgResource', 2)}))
chk('⑩ IDCL 着色器条目不压缩 → 不要', 0, case({'base/gameresources.resources': idcl_file('renderProgResource', 0)}))
chk('⑩ IDCL 压缩的是非着色器条目 → 不要', 0, case({'base/gameresources.resources': idcl_file('image', 2)}))
def ue3_file(chain=True, ue4=False):   # UE3 式包：包标签 + 版本 0x009d0301（UE4 是负的旧版本号）+ 杂字节 0x40；chain = 其后一段 u64 段头 {标签, 块长 0x20000, 压缩 8, 原文 0x100} + 一块 {8, 0x100} + 8 字节块数据，恰好到文件尾
    h = struct.pack('<Ii', 0x9E2A83C1, -7 if ue4 else 0x009d0301) + b'\0' * 0x38
    return h + (struct.pack('<6Q', 0x9E2A83C1, 0x20000, 8, 0x100, 8, 0x100) + b'\x8c\x06' + b'\0' * 6 if chain else b'\0' * 64)
chk('⑮ UE3 式包、压缩段链走到文件尾（块 Oodle）→ 要', 1, case({'Asset/A_shaders.xxx': ue3_file()}))
chk('⑮ UE3 式包、没有压缩段链（不压缩）→ 不要', 0, case({'core.u': ue3_file(chain=False)}))
chk('⑮ 同标签的 UE4 .uasset（负的旧版本号）→ 不要', 0, case({'Game/a.uasset': ue3_file(ue4=True)}))
def cas_file(oodle=True):   # Frostbite 数据卷：开头一段裸数据 + 5 块（块头 {原长 u32 大端, 压缩码, 0x70 | 压缩长高 4 位, 压缩长低 16 位}）；oodle = 第 3 块载荷开头是 Oodle 块头 8C 0C
    raw = b'RIFF' + b'\x5a' * 0x40
    for i in range(5):
        c = b'\x8c\x0c' + b'\x11' * 0x30 if oodle and i == 2 else bytes([i + 1]) * 0x100
        raw += struct.pack('>IBBH', 0x100, 0x19 if len(c) != 0x100 else 0, 0x70, len(c)) + c
    return raw
chk('⑯ Frostbite 数据卷、块链里有 Oodle 块 → 要', 1, case({'Data/NX/sb/cas_01.cas': cas_file()}))
chk('⑯ Frostbite 数据卷、全是不压缩块 → 不要', 0, case({'Data/NX/sb/cas_01.cas': cas_file(oodle=False)}))
chk('⑯ 同样字节不叫 .cas → 不要', 0, case({'Data/NX/sb/cas_01.bin': cas_file()}))
chk('⑥ 追加内容里的 Oodle pak 也算', 1, case({'x.bin': b'\0' * 40}, aoc={'Paks/dlc.pak': pak_v11(['Oodle'])}))
chk('⑥ 普通文件 / 空 RomFS → 不要', 0, case({'x.bin': b'\0' * 40, 'y.bntx': b'BNTX' + b'\0' * 60}))
import ast   # shader_split.py 导入时要 DM_GAME，不导入，按源码取常量
ss = ast.parse((R / 'translator/shader_split.py').read_text(encoding='utf-8'))
chk('⑦ ONEPACK 与 shader_split 同一魔数', [n.value.value for n in ss.body if isinstance(n, ast.Assign) and getattr(n.targets[0], 'id', '') == 'ONEPACK'], [host_decoder.ONEPACK])

with tempfile.TemporaryDirectory() as t:
    x = Path(t, 'extract'); (x / 'romfs/J/Paks').mkdir(parents=True); (x / 'romfs/J/Paks/p.pak').write_bytes(pak_v4())
    real = oneclick_win.gamedec
    def no_build(run): raise oneclick_win.Fail('gamedec_build.log：rc=1；编译错', 1)
    oneclick_win.gamedec = no_build; run = oneclick_win.Run(Path(t, 'out'))
    said = []; run.say = lambda m: said.append(m)
    for k in ('DM_OODLE_HOST', 'DM_OODLE_MODULES'): os.environ.pop(k, None)
    try: oneclick_win.host_decoder_gate(run, x); got = 'ok'
    except oneclick_win.Fail as e: got = e.code
    run.timing.close()
    chk('⑧ 一键出包：要游戏解码器、gamedec 拿不到 → 不中止、照常往下、不设 DM_OODLE_HOST', ('ok', None), (got, os.environ.get('DM_OODLE_HOST')))
    chk('⑧ gamedec 拿不到打一行黄：说照常出包、手机上现编，带原话和补齐办法', True, len(said) == 1 and said[0].startswith('【黄】') and '照常出包' in said[0] and '编译错' in said[0] and '更新到最新版' in said[0])
    chk('⑧ 计时表最后一步是「编游戏解码器」（之后不再起步骤）', '编游戏解码器', Path(t, 'out', 'timing.tsv').read_text(encoding='utf-8').splitlines()[-1].split('\t')[0])
    exe = Path(t, 'bin/gamedec_x/gamedec.exe')
    oneclick_win.gamedec = lambda run: exe; run = oneclick_win.Run(Path(t, 'out1'))
    for k in ('DM_OODLE_HOST', 'DM_OODLE_MODULES'): os.environ.pop(k, None)
    try: oneclick_win.host_decoder_gate(run, x); got = 'ok'
    except oneclick_win.Fail as e: got = e.code
    run.timing.close()
    chk('⑧ 要游戏解码器、gamedec 编得出 → 照常往下，DM_OODLE_HOST = gamedec、DM_OODLE_MODULES = 解包目录', ('ok', str(exe), str(x)), (got, os.environ.get('DM_OODLE_HOST'), os.environ.get('DM_OODLE_MODULES')))
    for k in ('DM_OODLE_HOST', 'DM_OODLE_MODULES'): os.environ.pop(k, None)
    oneclick_win.gamedec = real
    (x / 'romfs/J/Paks/p.pak').unlink(); run = oneclick_win.Run(Path(t, 'out2'))
    try: oneclick_win.host_decoder_gate(run, x); got = 'ok'
    except oneclick_win.Fail as e: got = e.code
    run.timing.close()
    chk('⑧ 不要游戏解码器 → 照常往下、不设 DM_OODLE_HOST', ('ok', None), (got, os.environ.get('DM_OODLE_HOST')))
    import uepak
    (x / 'exefs').mkdir(); (x / 'exefs/main').write_bytes(b'NSO0'); exe.parent.mkdir(parents=True); exe.write_bytes(b'')
    os.environ['DM_OODLE_HOST'] = str(exe)
    chk('⑪ oodle_host_find：宿主是 gamedec 时模块目录认 exefs/main（不要 main.fixups.tsv）', ((str(exe), str(x)), ''), uepak.oodle_host_find(str(x / 'romfs')))
    os.environ['DM_OODLE_HOST'] = str(Path(t, 'bin/s2arm-host')); Path(t, 'bin/s2arm-host').write_bytes(b'')
    chk('⑪ oodle_host_find：Mac 宿主照旧要 main.fixups.tsv', True, uepak.oodle_host_find(str(x / 'romfs'))[0] is None)
    del os.environ['DM_OODLE_HOST']
    # ⑭ 宿主先退（D-66PR 等：Windows 往已关的管道写 / 冲缓冲报 EINVAL [Errno 22]，POSIX 报 BrokenPipe）：收尾不抛、私有目录照删；
    #   解码报「宿主解码失败 + 宿主输出」而不是裸 OSError。替身管道按 Windows 的报法抛 OSError(22)
    import tempfile as _tf
    class DeadPipe:
        def write(self, b): raise OSError(22, 'Invalid argument')
        def flush(self): raise OSError(22, 'Invalid argument')
        def close(self): raise OSError(22, 'Invalid argument')
    class Proc:
        def __init__(self): self.stdin, self.waited, self.killed = DeadPipe(), False, False
        def poll(self): return None
        def wait(self, t): self.waited = True
        def kill(self): self.killed = True
    proc, priv = Proc(), _tf.mkdtemp(prefix='oodle-host-test-')
    try: uepak.OodleHost._close(proc, priv); got = 'ok'
    except OSError as e: got = f'OSError {e.errno}'
    chk('⑭ 宿主已退时收尾：不抛 / 仍等进程 / 私有目录删掉', ('ok', True, False), (got, proc.waited, os.path.isdir(priv)))
    h = uepak.OodleHost.__new__(uepak.OodleHost); h.p, h.err, h.n = Proc(), _tf.TemporaryFile(), 0
    h.err.write('宿主最后一行：模块加载失败'.encode()); h.err.flush()
    try: h.decode(b'x' * 16, 64); got = 'ok'
    except ValueError as e: got = ('ValueError', 'failed on a 16 → 64 byte stream' in str(e), '宿主最后一行' in str(e))
    except OSError as e: got = f'OSError {e.errno}'
    chk('⑭ 宿主已退时解码：报解码失败并带宿主输出（不是裸 OSError）', ('ValueError', True, True), got)
    h.err.close()

class FakeG:   # glslc_offline 替身：need() / all_sources() 的答案由夹具给，记下 all_sources 被调过没有
    def __init__(self, mod, srcs): self.mod, self.srcs, self.asked = mod, srcs, False
    class nso_syms:
        @staticmethod
        def load(p): return b'img:' + os.path.basename(p).encode()
    @staticmethod
    def romfs_nros(root): return []
    def need(self, exefs, img, nros): return (self.mod, '' if self.mod else '夹具：不需要')
    def all_sources(self, img, nros): self.asked = True; return self.srcs

with tempfile.TemporaryDirectory() as t:
    x = Path(t, 'extract'); (x / 'exefs').mkdir(parents=True); (x / 'exefs/main').write_bytes(b'NSO0')
    g = FakeG('subsdk1', [('main@0x10', b'#version 450\n'), ('main@0x90', b'#version 450\n')])
    chk('⑫ 判据：需要且认出 2 支源码 → 要（点名模块与支数）', True, (oneclick_win.glslc_need(x, g) or '').startswith('subsdk1 带 glslcCompile') and '2 支' in oneclick_win.glslc_need(x, g))
    chk('⑫ 判据：需要但认不出源码（运行时现编）→ 不要', None, oneclick_win.glslc_need(x, FakeG('subsdk1', [])))
    g0 = FakeG(None, [('main@0x10', b'#version 450\n')])
    chk('⑫ 判据：不需要 → 不要、不去找源码', (None, False), (oneclick_win.glslc_need(x, g0), g0.asked))
    real, real_dec = oneclick_win.glslc_need, oneclick_win.gamedec
    gexe = Path(t, 'bin/gamedec_y/gamedec.exe')
    def gate(answer, host=None, out='o', dec=True):
        oneclick_win.glslc_need = lambda xx: answer; os.environ.pop('DM_GLSLC_HOST', None); os.environ.pop('S2A_GLSLC_RUNTIME_ONLY', None)
        asked = []
        def fake_dec(run):
            asked.append(1)
            if not dec: raise oneclick_win.Fail('gamedec_build.log：rc=1；缺 .NET SDK', 1)
            return gexe
        oneclick_win.gamedec = fake_dec
        if host: os.environ['DM_GLSLC_HOST'] = host
        run = oneclick_win.Run(Path(t, out))
        try: oneclick_win.glslc_gate(run, x); got = 'ok'
        except oneclick_win.Fail as e: got = (e.code, 'gamedec' in str(e) and '缺 .NET SDK' in str(e) and '更新到最新版' in str(e))
        got = (got, os.environ.pop('DM_GLSLC_HOST', None), os.environ.pop('S2A_GLSLC_RUNTIME_ONLY', None), len(asked))
        run.timing.close()
        tm = Path(t, out, 'timing.tsv').read_text(encoding='utf-8').splitlines()
        return got, (tm[-1].split('\t')[0] if tm else '')
    chk('⑫ 门：要 → 拿 gamedec、DM_GLSLC_HOST = 它、不置运行时现编、计时表最后一步是「编游戏解码器」', (('ok', str(gexe), None, 1), '编游戏解码器'), gate('subsdk1 带 glslcCompile，认出 5 支', out='g1'))
    print('【负对照开始】', flush=True)
    chk('⑫ 门（负对照）：要但 gamedec 拿不到 → 退 75 点名缺 gamedec 与补齐办法、不设宿主、不降级成运行时现编、计时表停在「编游戏解码器」', (((75, True), None, None, 1), '编游戏解码器'), gate('subsdk1 带 glslcCompile，认出 5 支', out='g4', dec=False))
    print('【负对照结束】', flush=True)
    chk('⑫ 门：不要 → 照常往下、不设、不拿 gamedec', (('ok', None, None, 0), '判运行时 GLSLC'), gate(None, out='g2'))
    chk('⑫ 门：设了 DM_GLSLC_HOST → 不判、照常往下（宿主原样留着）', (('ok', str(Path(t, 's2arm-host')), None, 0), ''), gate('要', host=str(Path(t, 's2arm-host')), out='g3'))
    oneclick_win.glslc_need, oneclick_win.gamedec = real, real_dec

# Mac 刷新与抽取共用的保守容器判据：Trinity 必须先等改写产物，不能只在 Windows 的精确判据里识别。
with tempfile.TemporaryDirectory(prefix='decoder need ') as t:
    romfs = Path(t, 'romfs with spaces', 'nested'); romfs.mkdir(parents=True)
    def mac_decoder_need():
        return subprocess.run(['bash', '-c', 'source "$1/pack/decoder_need.sh"; decoder_need "$1" "$2"',
                               'decoder-test', str(R), str(romfs.parent)],
                              env=dict(os.environ, PY=sys.executable), capture_output=True, text=True).returncode
    for name in ('data.trpfs', 'DATA.TRPFS', 'archive.pak', 'archive.pkz', 'archive.utoc', 'gameresources.resources'):
        entry = romfs / name; entry.touch()
        chk(f'⑬ Mac 容器判据：{name} → 要解码器 / 等改写', 0, mac_decoder_need())
        entry.unlink()
    for name in ('data.trpfd', 'ordinary.bin'):
        entry = romfs / name; entry.touch()
        chk(f'⑬ Mac 容器判据：只有 {name} → 不要', 1, mac_decoder_need())
        entry.unlink()
    for name, body, want in (('Asset/A_shaders.xxx', ue3_file(), 0), ('core.u', ue3_file(chain=False), 1), ('Game/a.uasset', ue3_file(ue4=True), 1)):
        entry = romfs / name; entry.parent.mkdir(parents=True, exist_ok=True); entry.write_bytes(body)
        chk(f'⑮ Mac 容器判据（按头 + 压缩段链，不看扩展名）：{name} → {"要" if want == 0 else "不要"}', want, mac_decoder_need())
        entry.unlink()
    for name, body, want in (('Data/sb/cas_01.cas', cas_file(), 0), ('Data/sb/cas_02.cas', cas_file(oodle=False), 1), ('Data/sb/cas_01.bin', cas_file(), 1)):
        entry = romfs / name; entry.parent.mkdir(parents=True, exist_ok=True); entry.write_bytes(body)
        chk(f'⑯ Mac 容器判据（Frostbite 数据卷：块链里有 Oodle 块才要）：{name} → {"要" if want == 0 else "不要"}', want, mac_decoder_need())
        entry.unlink()

print(f'{"✓" if not bad else "✗"} host_decoder：{bad} 不通')
sys.exit(1 if bad else 0)
