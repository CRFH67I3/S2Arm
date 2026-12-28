# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""原件换了地方：玩家选一个文件夹（或文件），在里面找缺原件的那几款，同一份就改记新位置。
只动请求里点名的几款里现在不在原处的原件：别的游戏不加进游戏库，不复制文件，不动已出好的包；找到一个记一个，中途停止也保留。"""
from copy import deepcopy
import os
from pathlib import Path
import tempfile

import library
from core import Failure, atomic, explain


def _absent(c, wanted):
    """点名的几款里还缺的：{游戏号: [包]}"""
    out = {}
    for game in c.catalog()["games"]:
        if game["id"].upper() in wanted:
            gone = set(library.absent_sources(c, game))
            if gone:
                out[game["id"].upper()] = [p for p in library.selected_packages(game) if library.source_path(c, p) in gone]
    return out


def _inspect(c, source, extracted, icons):
    if extracted:
        return library.extract_inspect(c, source, icons), ""
    packages = (library.nup_inspect if source.suffix.lower() == library.NUP_SUFFIX else library.inspect)(c, source, icons)
    return packages, library.source_identity(packages, source.stat().st_size)


def _match(p, m, sha, size, extracted):
    if extracted:
        return p["titleId"] == m["titleId"] and p["sha256"] == m.get("sha256")
    return library._same_package(p, m, sha, size)


def _take(c, wanted, source, packages, sha, extracted):
    """这个来源里有还缺的那一份 → 改记位置。同一款的包全在这一把锁里改"""
    size = None if extracted else source.stat().st_size
    with c.lock():
        draft, changed = deepcopy(c.catalog()), False
        for game in draft["games"]:
            if game["id"].upper() not in wanted:
                continue
            for p in game["packages"]:
                if library.source_path(c, p).exists() or not any(_match(p, m, sha, size, extracted) for m in packages):
                    continue
                p["path"], changed = str(source), True
        if changed:
            atomic(c.library / "catalog.json", draft)
    return changed


def relink(c):
    """request.gameIds 点名几款、paths 选的位置 → found 原件都找齐了的、older 只找到旧版的 {游戏号: 版本}、missing 还缺的"""
    c.begin("检查导入文件")
    c.require_library()
    wanted = {str(g).upper() for g in c.r.get("gameIds") or []}
    lost = _absent(c, wanted)
    begun, found, older = set(lost), [], {}
    files, extracts, blocked = [], [], []
    for raw in c.r.get("paths") or []:
        picked = Path(os.path.abspath(Path(raw).expanduser()))
        try:
            if picked.exists():
                library.wait_readable(c, [picked])
        except PermissionError as error:
            raise Failure(f"系统不让 S2Arm 读 {picked.name}（{picked.parent}）", code="input_permission", internal=str(error)) from None
        try:
            some, folders, errors = library.scan_import(c, library.resolve_path(picked), partial=True)
        except Failure as error:
            if error.code != "input_empty":   # 没有游戏文件 = 这里没有缺的原件，不是出错
                raise
            continue
        files += some; extracts += folders; blocked += errors.values()
    if blocked and not files and not extracts:
        raise explain(blocked[0])

    # 同一份原件大小一定相同：大小对得上的先读，找齐了就停，后面的不用再读
    sizes = {p.get("size") for ps in lost.values() for p in ps}

    def likely(path):
        try:
            return path.stat().st_size not in sizes
        except OSError:
            return True
    sources = sorted(((f, False) for f in set(files)), key=lambda s: (likely(s[0]), str(s[0]))) + [(d, True) for d in sorted(set(extracts))]
    failure = None
    c.begin("读取游戏信息")
    for i, (source, extracted) in enumerate(sources):
        if not lost:
            break
        c.check()
        c.emit(relink=dict(found=list(found), older=dict(older), checked=i, total=len(sources)))
        try:
            with tempfile.TemporaryDirectory(prefix="icons-", dir=c.private) as icons:
                packages, sha = _inspect(c, source, extracted, icons)
            mine = {(p["titleId"], p["type"]): (gid, p) for gid, ps in lost.items() for p in ps}
            hits = [(m, *mine[(m["titleId"], m["type"])]) for m in packages if (m["titleId"], m["type"]) in mine]
            if not hits:
                continue
            if not extracted and not sha:   # 读取器没给 content ID：整份算，只有这一款要找的才值得
                sha = library.digest(source, c.progress)
            if _take(c, wanted, source, packages, sha, extracted):
                now = _absent(c, wanted)
                done = [gid for gid in lost if gid not in now]
                found += done
                for gid in done:
                    older.pop(gid, None)
                lost = now
                c.emit("log", relink=dict(found=list(found), older=dict(older), checked=i + 1, total=len(sources)))
            for m, gid, p in hits:
                if gid in lost and m["version"] < p["version"] and not extracted:
                    older[gid] = m.get("display") or str(m["version"])
        except (Failure, OSError) as error:
            why = explain(error)
            if why.code not in library.IMPORT_SOURCE_ERRORS and why.code != "keys_missing":
                raise
            failure = failure or why   # 一个文件坏了不挡别的
    if failure and not found and not older and failure.code in ("keys_missing", "keys_outdated", "input_permission", "permission_denied"):
        raise failure   # 一份也没读成，不能说成「这里没有」
    return dict(found=found, older={g: v for g, v in older.items() if g in lost}, missing=sorted(begun - set(found)))
