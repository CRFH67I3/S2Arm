#!/usr/bin/env python3
"""合成 NUP 容器（按 NUP v1 规格，a55uka/nup SPEC.md）：tests/ns2_nup_test.py 与 tests/onphone_nup_test.py 共用。
build(path, pkgs) 写容器，npdm(pid) 造最小 NPDM；期望值都是写进去的内容本身，不跑被测实现反推。"""
import hashlib
import struct

SUPER = struct.Struct('<4sHHQQ32sQQII16s32s')
TOC = struct.Struct('<4sIQQQQQ')
PKG = struct.Struct('<QIIIIBBHIQI20x')
DIR = struct.Struct('<IIIIQ')
FILE = struct.Struct('<IIQQQ32sBBH12x')
TLV = struct.Struct('<HHI')
NO_DIR = 0xFFFFFFFF

try:
    from compression import zstd as Z

    def zc(b):
        return Z.compress(b)
except ImportError:
    import zstandard

    def zc(b):
        return zstandard.ZstdCompressor().compress(b)


def npdm(pid):   # 最小 META：0x70 处 ACI0 偏移 / 大小，ACI0+0x10 程序号
    b = bytearray(0x100)
    b[:4] = b'META'
    struct.pack_into('<II', b, 0x70, 0x80, 0x40)
    b[0x80:0x84] = b'ACI0'
    struct.pack_into('<Q', b, 0x90, pid)
    return bytes(b)


def build(path, pkgs, corrupt=False, pad_esz=False):   # pad_esz：zstd 文件的存储长度把帧后补到 16 字节对齐的 0 也算进去（有的打包工具这样写，D-A88J）
    """pkgs = [(kind, title_id, version, flags, exefs{名: 字节} 或 None, romfs{相对路径: 字节} 或 None, meta{类型: 字节})]；
    romfs 里名字以 .z 结尾的文件用 zstd 存（存进容器时去掉 .z 后缀）。"""
    dirs, files, slots_of = [], [], {}   # dirs: [名字, 子项列表]；files: [名字, 原始字节, 编码]

    def mkdir(name):
        dirs.append([name, []])
        return len(dirs) - 1

    def tree(d, mapping):
        for rel, data in sorted(mapping.items()):
            parts = rel.split('/')
            cur = d
            for p in parts[:-1]:
                hit = next((x for x in dirs[cur][1] if x[0] == 'd' and dirs[x[1]][0] == p.encode()), None)
                if hit is None:
                    nd = mkdir(p.encode())
                    dirs[cur][1].append(('d', nd))
                    cur = nd
                else:
                    cur = hit[1]
            fn = parts[-1]
            codec = 1 if fn.endswith('.z') else 0
            files.append([fn[:-2].encode() if codec else fn.encode(), data, codec])
            dirs[cur][1].append(('f', len(files) - 1))
    recs = []
    for kind, tid, ver, flags, exefs, romfs, meta in pkgs:
        root = mkdir(b'')
        e = r = NO_DIR
        if exefs is not None:
            e = mkdir(b'exefs')
            dirs[root][1].append(('d', e))
            tree(e, exefs)
        if romfs is not None:
            r = mkdir(b'romfs')
            dirs[root][1].append(('d', r))
            tree(r, romfs)
        recs.append([tid, root, e, r, ver, kind, flags, meta])
    ndirs, nfiles = len(dirs), len(files)
    pool = bytearray()

    def pname(b):
        o = len(pool)
        pool.extend(b)
        return o, len(b)
    slots = []
    dir_recs = []
    for name, kids in dirs:
        o, n = pname(name)
        first = len(slots)
        for t, i in kids:
            slots.append(i if t == 'd' else ndirs + i)
        dir_recs.append((o, n, first, len(kids)))
    file_names = [pname(f[0]) for f in files]
    head = 0x80
    toc_fixed = TOC.size + len(recs) * PKG.size + ndirs * DIR.size + nfiles * FILE.size + 4 * len(slots)
    # 元数据块放在目录表后、数据区前
    metas = []
    for rec in recs:
        blob = b''.join(TLV.pack(t, 0, len(v)) + v for t, v in sorted(rec[7].items()))
        metas.append(blob)
    pool_off = toc_fixed
    toc_size = pool_off + len(pool)
    meta_off = head + toc_size
    meta_total = sum(len(m) for m in metas)
    blob_start = (meta_off + meta_total + 15) & ~15
    data = bytearray()
    frecs = []
    for (o, n), (name, raw, codec) in zip(file_names, files):
        stored = zc(raw) if codec else raw
        if raw:
            pad = (-(blob_start + len(data))) % 16
            data.extend(b'\0' * pad)
            eoff = blob_start + len(data)
            data.extend(stored)
            esz = len(stored)
            if pad_esz and codec:
                tail = (-(blob_start + len(data))) % 16 or 16   # 帧后至少补一段 0：已对齐的也补满 16，测得到「帧后有余」
                data.extend(b'\0' * tail); esz += tail
            frecs.append((o, n, len(raw), eoff, esz, hashlib.sha256(raw).digest(), codec))
        else:
            frecs.append((o, n, 0, 0, 0, hashlib.sha256(b'').digest(), 0))
    toc = bytearray(TOC.pack(b'TOC\x01', len(recs), ndirs, nfiles, pool_off, len(pool), 0))
    mo = meta_off
    for rec, m in zip(recs, metas):
        tid, root, e, r, ver, kind, flags, _ = rec
        toc += PKG.pack(tid, root, e, r, ver, kind, flags, 0, 0, mo if m else 0, len(m))
        mo += len(m)
    for o, n, first, count in dir_recs:
        toc += DIR.pack(o, n, first, count, 0)
    for o, n, size, eoff, esz, sha, codec in frecs:
        toc += FILE.pack(o, n, size, eoff, esz, sha, codec, 0, 0)
    toc += struct.pack(f'<{len(slots)}I', *slots)
    toc += pool
    assert len(toc) == toc_size
    fsize = blob_start + len(data)
    sup = SUPER.pack(b'NUP\x01', 0x80, 0, head, toc_size, hashlib.sha256(toc).digest(), blob_start, fsize, len(recs), 0, b'\0' * 16, b'\0' * 32)
    body = bytearray(sup + toc + b''.join(metas))
    body += b'\0' * (blob_start - len(body))
    body += data
    if corrupt:   # 改坏最后一个原样文件的一个字节（数据区尾部）
        body[-1] ^= 0xFF
    with open(path, 'wb') as f:
        f.write(body)
