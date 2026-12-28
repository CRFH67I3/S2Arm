#!/usr/bin/env python3
"""这一款要不要游戏自带解码器（Oodle / LZ5）：从解包后的 RomFS 文件头判，给 Windows 出包机（Windows 出包机）起跑前分流用。
起因（11-05 维护者）：c1105_ty3 勇者斗恶龙 XI S 在Windows 出包机跑到直连抽取才报「Oodle- or LZ5-compressed game files: set DM_OODLE_HOST」——
  这类块只有游戏自带的解码器能解，要借 Mac 宿主的工具模式跑（runtime/src/oodle_tool.c，translator/uepak.py OodleHost），Windows 没有这条路。
  pack/orch/oneclick_win.py 解包后、轻阶段前调 need()，要就退 75（环境缺件），Windows 出包机道（tools/tianyan_lane.py）据此落回 Mac 出包。
只读文件头与容器头 / 索引，不解任何块；各格式只用现成读取器（unreal_pak.footer、uepak.Toc / TOC_MAGIC、pkz.index_entries；Trinity 魔数同 shader_split.ONEPACK），
  RomFS 遍历只经 graphics/nvn/tools/romfs_list.py（仓库里唯一的遍历，读头结果按身份落清单，后面各阶段命中不再读盘）；
  读内容按路径经 romfs_list.open_file / map_file（目录形态照旧读盘，romfs/ 不在、只有 romfs.std 时从镜像读）。
判法（宁可多判不漏判：多判只是这款回 Mac 出，漏判是Windows 出包机跑到一半才红）：
  · Unreal pak 版本 ≥ 8：文件尾压缩方法名表里有 Oodle* / LZ5
  · Unreal pak 版本 1–7（勇者斗恶龙 XI S）：压缩方式是逐条目的标志位（3 = LZ5、4 = Oodle）、索引常加密，不解索引——一律算要
  · IoStore（.utoc）：方法名表里有 Oodle*；容器头加密读不出方法名的也算要
  · Trinity（魔数 ONEPACK + 同名 .trpfd，宝可梦传说 Z-A）：着色器全在 Oodle 条目里（docs/研究/trpfs容器_1500256797.md）
  · PKZ（魔数 pkzl，猎天使魔女 3）：成员压缩方式有 Oodle*
  · HGPAK（无人深空 NMSARC.*.pak）：压缩档案里有块的存储长既不是 0x20000 也不是该块原长（= Oodle 块，同 hgpak.Hgpak.chunk 的判法）
  · id Tech 7 资源包（IDCL 版本 12，DOOM Eternal）：着色器条目（idtech_idcl.TYPES）有压缩的（Oodle Kraken）
  · UE3 式包（包标签 9E2A83C1 + 走得通到文件尾的压缩段链，0100F2200C984000 的 *.xxx）：块是 Oodle（graphics/tools/shbake/ue3pkg.py）
  · Frostbite 数据卷 *.cas（一款大型体育游戏，12-21 #3315）：块链里有 Oodle 块（载荷开头是 Oodle 块头；graphics/tools/shbake/frostbite_cas.py）
用法：host_decoder.py <RomFS 或追加内容目录>…   要 → 打印原因、退 1；不要 → 退 0"""
import os, struct, sys
from pathlib import Path

R = Path(__file__).resolve().parents[2]
for d in ('graphics/nvn/tools', 'translator', 'graphics/tools/shbake'): sys.path.insert(0, str(R / d))
import romfs_list   # noqa: E402
import hgpak        # noqa: E402
import idtech_idcl  # noqa: E402
import pkz          # noqa: E402
import unreal_pak   # noqa: E402
import ue3pkg       # noqa: E402
import frostbite_cas  # noqa: E402

ONEPACK = b'ONEPACK\0'   # = translator/shader_split.py ONEPACK（单测核两边相等）
GAME_CODEC = ('Oodle', 'LZ5')


def _game_codec(names): return [n for n in names if n and n.startswith(GAME_CODEC)]


# 不经游戏解码器、本仓库自己就能解的 Unreal pak 压缩方式（graphics/tools/shbake/unreal_pak.py 头注：Zlib / Gzip / Zstd 在那里解）；空名 = 方法表空槽
SELF_DECODED = ('Zlib', 'Gzip', 'Zstd')
PAK_MAGIC, TAIL = struct.pack('<I', unreal_pak.MAGIC), 512   # 认不出布局时在文件尾这么多字节里找 Unreal 魔数（已知布局最长 0xdd）
# 每个 .pak 读出了什么、怎么判的（need 每次调用重填）：oneclick_win.host_decoder_gate 逐行打进出包日志，诊断时不用再找玩家要文件
paks = []


def _pak(path):
    """「不要」只在正面证明了全是不压缩或本仓库自己能解的方式时才判（12-28 #3387：MK1 的 MK12-Switch.pak 在 Windows 出包时没判出要、
    抽取跑到 ue_pak 才报「没有宿主」，直连库 0 支）。读不了、文件尾认不出、方法名认不出，一律按要算：多判只是这款多编一次 gamedec，漏判是整款 0 支"""
    try:
        with romfs_list.open_file(path) as f:
            size = romfs_list.file_size(path); ft = unreal_pak.footer(f, size)
            if ft is None: f.seek(max(0, size - TAIL)); tail = f.read(TAIL)
    except (OSError, ValueError, struct.error) as e: return f'Unreal pak 读不了（{e}），按要算', '-', '-'
    if ft is None:   # 文件尾没有 Unreal 魔数：别家引擎也叫 .pak（12-28 扫库：两款 Retro 引擎 RFRM、RE 引擎 KPKA），抽取（uepak）也不读它，不归这道闸
        if PAK_MAGIC not in tail: return None, '-', '不是 Unreal pak（文件尾没有 Unreal 魔数）'
        return 'Unreal pak 文件尾有魔数但布局认不出（不是已知版本），按要算', '-', '-'
    v = ft['version']
    if ft['methods'] is None: return f'旧版 Unreal pak（版本 {v}，压缩方式在逐条目标志里，LZ5 / Oodle 要游戏解码器）', v, '逐条目标志'
    names = [n for n in ft['methods'] if n]
    other = [n for n in names if not n.startswith(SELF_DECODED)]
    shown = '/'.join(names) or '空（不压缩）'
    if not other: return None, v, shown
    hit = _game_codec(other)
    return (f'Unreal pak 压缩方式 {"/".join(hit)}' if hit else f'Unreal pak 压缩方式 {"/".join(other)} 认不出，按要算'), v, shown


def _utoc(path):
    import uepak
    try: hit = _game_codec(uepak.Toc(path).methods)
    except ValueError as e: return f'IoStore 容器头读不出压缩方式（{e}），按要算'
    return f'IoStore 压缩方式 {"/".join(hit)}' if hit else None


def _pkz(path):
    with romfs_list.map_file(path) as m:
        try: hit = sorted({e.compression for e in pkz.index_entries(m) if pkz.is_oodle(e.compression)})
        except pkz.FormatError: return None
    return f'PKZ 成员压缩方式 {"/".join(hit)}' if hit else None


def _hgpak(path):   # 11-05 Windows 出包机普查无人深空：这一格式原先没判，跑到抽取才红「hgpak：目录读不了（没有 Mac 宿主）」
    with romfs_list.map_file(path) as m:
        try: h = hgpak.hgpak_header(m)
        except (ValueError, struct.error) as e: return f'HGPAK 目录读不出（{e}），按要算'
        if not h or not h['comp']: return None
        total = max((o + n for _, o, n in h['files']), default=0)
        k = sum(1 for i, s in enumerate(h['csz']) if s not in (hgpak.CHUNK, min(hgpak.CHUNK, total - h['D'] - hgpak.CHUNK * i)))
    return f'HGPAK {k} 个 Oodle 块' if k else None


def _idcl(path):
    with romfs_list.map_file(path) as m:
        try: k = sum(1 for t, _, _, _, _, how in idtech_idcl.entries(m) if t in idtech_idcl.TYPES and how)
        except (ValueError, struct.error) as e: return f'id Tech 资源包目录读不出（{e}），按要算'
    return f'id Tech 资源包 {k} 个压缩着色器条目（Oodle Kraken）' if k else None


def _ue3(path, size):   # 12-17 #3288：0100F2200C984000 的 *.xxx 按块 Oodle 压缩（扩展名不固定，按头 + 压缩段链判，只读段头）
    with romfs_list.open_file(path) as f: return 'UE3 式包按块压缩（Oodle）' if ue3pkg.chain_file(f, size) else None


def _cas(path, size):   # 12-21 #3315：Frostbite 数据卷认得出、且块链里有 Oodle 块（遇到第一块就停）
    if not size: return None
    with romfs_list.map_file(path) as m:
        return 'Frostbite 数据卷按块压缩（Oodle）' if frostbite_cas.recognize(path, m, size) and frostbite_cas.needs_decoder(m, size) else None


def need(dirs):
    """→ 原因列表（每条「相对路径：原因」，空 = 不要游戏解码器）"""
    import uepak
    why = []; paks.clear()
    for d in dirs:
        if not romfs_list.is_dir(d): continue
        for e in romfs_list.heads(d).files():
            h, n = e.head or b'', e.name.lower()
            if h[:8] != hgpak.MAGIC and n.endswith('.pak'):   # Unreal pak：每个都记一行（版本 / 方法名表 / 判定），读头出错也按要算
                r, v, m = ('Unreal pak 读不了文件头（' + str(e.error) + '），按要算', '-', '-') if e.error is not None else _pak(e.path)
                paks.append(f'{e.rel}：版本 {v}，方法名表 {m} → {"要（" + r + "）" if r else "不要（" + (m if m.startswith("不是") else "全是不压缩或本仓库自己能解的方式") + "）"}')
                if r: why.append(f'{e.rel}：{r}')
                continue
            if e.error is not None: continue
            r = (_hgpak(e.path) if h[:8] == hgpak.MAGIC   # 先按魔数：无人深空的 HGPAK 也叫 .pak（NMSARC.*.pak），按扩展名会当 Unreal pak 判成不要
                 else _utoc(e.path) if h[:16] == uepak.TOC_MAGIC
                 else ('Trinity 包（ONEPACK，着色器在 Oodle 条目里）' if h[:8] == ONEPACK and romfs_list.exists(e.path[:-1] + 'd') else None) if n.endswith('.trpfs')
                 else _pkz(e.path) if h[:4] == b'pkzl' else _idcl(e.path) if idtech_idcl.recognize(h)
                 else _ue3(e.path, e.size) if ue3pkg.head_says(h)
                 else _cas(e.path, e.size) if n.endswith(frostbite_cas.EXT) else None)
            if r: why.append(f'{e.rel}：{r}')
    return why


if __name__ == '__main__':
    w = need(sys.argv[1:])
    for l in w[:5]: print(l)
    if len(w) > 5: print(f'…共 {len(w)} 处')
    sys.exit(1 if w else 0)
