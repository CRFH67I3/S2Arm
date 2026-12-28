# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""删除游戏时玩家另外勾选的两项：原件（sources）、这台 Mac 上的存档和备份（saves）。都只移到系统废纸篓，不直接删。
删之前先把要移的位置记进 <游戏库>/.pending-deletes.json：从清单拿掉以后就查不到了。移完一处去掉一处；没移成、被强制结束或断电留下的，
下次打开启动器时由玩家决定要不要重试，不自动接着移。iCloud 同步文件夹从来不碰。"""
import contextlib
import os
from pathlib import Path
import sys

import layout
from core import Failure, atomic, pid_alive, read, trace

PENDING = ".pending-deletes.json"
ITEMS = ("sources", "saves")


class TrashError(Exception):
    """kind：unmounted 磁盘没接上 / noTrash 这块盘没有废纸篓 / denied 没有权限 / failed 其他"""
    def __init__(self, kind, detail="", volume=""):
        super().__init__(detail or kind)
        self.kind, self.volume = kind, volume


def system_trash(path):
    """移到系统废纸篓（Finder 里能「放回原处」）。移不了 → TrashError"""
    if sys.platform != "darwin":
        raise TrashError("noTrash")
    import ctypes
    objc = ctypes.CDLL("/usr/lib/libobjc.dylib")
    ctypes.CDLL("/System/Library/Frameworks/Foundation.framework/Foundation")
    objc.objc_getClass.restype = objc.sel_registerName.restype = objc.objc_autoreleasePoolPush.restype = ctypes.c_void_p
    objc.objc_getClass.argtypes = objc.sel_registerName.argtypes = [ctypes.c_char_p]
    objc.objc_autoreleasePoolPop.argtypes = [ctypes.c_void_p]

    def send(obj, selector, *args, res=ctypes.c_void_p, types=()):
        call = ctypes.CFUNCTYPE(res, ctypes.c_void_p, ctypes.c_void_p, *types)(("objc_msgSend", objc))
        return call(obj, objc.sel_registerName(selector), *args)

    pool = objc.objc_autoreleasePoolPush()
    try:
        text = send(objc.objc_getClass(b"NSString"), b"stringWithUTF8String:", os.fsencode(path), types=[ctypes.c_char_p])
        url = send(objc.objc_getClass(b"NSURL"), b"fileURLWithPath:", text, types=[ctypes.c_void_p])
        manager = send(objc.objc_getClass(b"NSFileManager"), b"defaultManager")
        error = ctypes.c_void_p()
        if send(manager, b"trashItemAtURL:resultingItemURL:error:", url, None, ctypes.byref(error), res=ctypes.c_bool, types=[ctypes.c_void_p] * 3):
            return
        code = send(error, b"code", res=ctypes.c_long) if error else 0
        why = send(send(error, b"localizedDescription"), b"UTF8String", res=ctypes.c_char_p) if error else b""
        kind = {3328: "noTrash", 513: "denied", 257: "denied", 642: "denied"}.get(code, "failed")   # NSFeatureUnsupported / 写、读没有权限 / 只读盘
        raise TrashError(kind, (why or b"").decode("utf-8", "replace"))
    finally:
        objc.objc_autoreleasePoolPop(pool)


def _inside(p, folder):
    return p == folder or p.is_relative_to(folder)


def originals(c, game, games):
    """这款的原件（本体、更新、DLC）→ (旧版复制进游戏库的副本, 玩家自己的文件, 也在用这些文件的别款)。
    副本跟着游戏一起删，别款还在用的留着；互相包含的只留外面那层"""
    from library import source_path
    def places(g):
        out = []
        for p in g.get("packages", []):
            try:
                out.append((Path(os.path.abspath(source_path(c, p))), not Path(p["path"]).is_absolute()))
            except (Failure, KeyError):
                pass   # 记录坏了、指到游戏库外面的相对路径：不碰
        return out
    others = [(g, p) for g in games if g["id"] != game["id"] for p, _ in places(g)]
    copies, files = [], []
    for p, managed in dict.fromkeys(places(game)):
        if not managed:
            files.append(p)
        elif not any(p == q for _, q in others):
            copies.append(p)
    files = [p for p in files if not any(p != q and _inside(p, q) for q in files)]
    shared = {g["id"]: g for g, q in others if any(_inside(q, p) or _inside(p, q) for p in files)}
    return copies, files, list(shared.values())


def _away(path):
    """这条路径在没接上的外接盘上 → 盘名；否则空"""
    from library import source_volume
    volume, mounted = source_volume(path)
    return "" if mounted else volume


def plan(c):
    """删除窗口要的数字：从游戏库删掉能释放多少、原件多大在哪谁还在用、存档多大。只读"""
    from library import _part_bytes, delete_targets, ui_title
    game, games = c.game(), c.catalog()["games"]
    gid = game["id"]
    copies, files, shared = originals(c, game, games)
    size = {Path(os.path.abspath(p["path"])): int(p.get("size") or 0) for p in game.get("packages", []) if Path(p["path"]).is_absolute()}
    here = [p for p in files if os.path.lexists(p)]
    away = [p for p in files if p not in here and _away(p)]
    gdir = layout.find_game(c, gid) or layout.indexed_dir(c, gid)
    saves = [p for p in layout.save_entries(gdir) if layout.has_content(p)] if gdir else []
    return dict(gameId=gid, gameBytes=_part_bytes([p for _, p in delete_targets(c, gid, gdir)] + copies),
                sources=dict(bytes=_part_bytes(here) + sum(size.get(p, 0) for p in away), paths=[str(p) for p in here],
                             total=len(files), missing=len(files) - len(here), volume=_away(away[0]) if away else "",
                             sharedWith=[ui_title(c, g) for g in shared]),
                saves=dict(bytes=_part_bytes(saves)))


# ---- 记下还没移完的 ----

def _pending(c):
    got = read(c.library / PENDING, {})
    return got if isinstance(got, dict) else {}


def _write(c, gid, record):
    """改这一款的记录（None = 去掉）；都去掉了就删文件。别的作业可能同时在改，短暂拿清单锁"""
    path = c.library / PENDING
    with c.lock():
        every = _pending(c)
        if record is None:
            every.pop(gid, None)
        else:
            every[gid] = record
        if every:
            atomic(path, every)
        else:
            path.unlink(missing_ok=True)


def prepare(c, game, gdir):
    """勾了什么、各在哪 → 记录（没勾 → None）。从清单拿掉之前调，调用方已拿着清单锁"""
    from library import _part_bytes, ui_title
    want = [k for k in ITEMS if c.r.get(k) is True]
    if not want:
        return None
    paths = dict(sources=originals(c, game, c.catalog()["games"])[1], saves=[gdir] if gdir and any(layout.has_content(p) for p in layout.save_entries(gdir)) else [])
    record = dict(name=ui_title(c, game), pid=os.getpid(), items={k: [str(p) for p in paths[k]] for k in want},
                  bytes=_part_bytes(paths["sources"] if "sources" in want else []) + _part_bytes(layout.save_entries(gdir) if gdir and "saves" in want else []))
    every = _pending(c)
    every[game["id"]] = record
    atomic(c.library / PENDING, every)
    return record


def startup(c, games):
    """上次没移完的 → [{gameId, name, items}]。那款又加回游戏库了：不再提；那次的作业还在移：这次不提"""
    out = []
    for gid, record in list(_pending(c).items()):
        if any(g["id"] == gid for g in games):
            _write(c, gid, None)
        elif not pid_alive(record.get("pid") or 0):
            out.append(dict(gameId=gid, name=record.get("name") or gid, items=list(record.get("items") or {})))
    return out


# ---- 移到废纸篓 ----

def _guard(c, path):
    """原件是整个文件夹时，里面有游戏库、启动器资料或个人文件夹的不能整个移走"""
    keep = [Path.home(), Path(c.private), *(root for _, root, _ in layout.locations(c))]
    if any(_inside(Path(os.path.realpath(k)), Path(os.path.realpath(path))) for k in keep):
        raise TrashError("failed", "里面有游戏库或个人文件夹")  # 非玩家句


def _move(c, item, path):
    if item == "sources":
        if not os.path.lexists(path):
            volume = _away(path)
            if volume:
                raise TrashError("unmounted", volume=volume)
            return   # 已经被玩家搬走或删掉：没有东西要移
        _guard(c, path)
        system_trash(path)
        return
    # 存档：文件夹里只剩存档类就整个移走（废纸篓里看得出是哪一款），还有别的就只移存档类
    left = [p for p in layout.entries(path, "*") if not layout.os_junk(p.name)] if path.is_dir() else []
    saves = [p for p in left if layout.is_save_entry(p.name)]
    if not saves:
        if _away(path):
            raise TrashError("unmounted", volume=_away(path))
        return
    for p in [path] if len(saves) == len(left) else saves:
        system_trash(p)


def move(c, gid, record, tell):
    """照记录逐项移；一项没移成不影响下一项 → 没移成的 [{item, reason, volume}]"""
    failed = []
    for item in list(record["items"]):
        tell(item, "deleting")
        left, why = [], None
        for p in record["items"][item]:
            try:
                _move(c, item, Path(p))
            except TrashError as e:
                left.append(p); why = why or e
                trace(c, f"删除游戏：{item} 没移到废纸篓（{e.kind}）：{e}")  # 非玩家句
        if left:
            record["items"][item] = left
            failed.append(dict(item=item, reason=why.kind, volume=why.volume))
        else:
            del record["items"][item]
        with contextlib.suppress(Failure):   # 清单锁一直被占：没划掉也不要紧，下次重试时已经不在原处的当作移过了
            _write(c, gid, record if record["items"] else None)
        tell(item, "failed" if left else "done", **({} if not left else dict(reason=why.kind, volume=why.volume)))
    return failed


def teller(c, count, done=0):
    """每一项开始和结束各发一条 removed 事件：第几项、一共几项。启动器已经退出（任务被停）时不再发，剩下的照样做完"""
    state = dict(done=done)
    def tell(item, step, **extra):
        state["done"] += step != "deleting"
        if not c.cancelled:
            c.emit("removed", item=item, itemState=step, itemIndex=state["done"], itemCount=count, transient=True, **extra)
    return tell


def retry(c):
    """只重试上次没移成的（request.retry）；forget：不重试了，去掉记录，文件留在原处"""
    gid = c.r.get("gameId")
    record = _pending(c).get(gid)
    if c.r.get("forget") is True or record is None or any(g["id"] == gid for g in c.catalog()["games"]):
        if record is not None:
            _write(c, gid, None)
        return dict(failed=[], trashedBytes=0)
    c.begin("删除游戏与出包产物")
    record["pid"] = os.getpid()
    _write(c, gid, record)
    with unstoppable(c):
        failed = move(c, gid, record, teller(c, len(record["items"])))
    return dict(failed=failed, trashedBytes=0 if failed else record.get("bytes", 0))


class unstoppable:
    """从清单拿掉到勾选的都移完：这一段收到停止（启动器退出）先记着，移完再停"""
    def __init__(self, c):
        self.c = c

    def __enter__(self):
        self.c.stop_held = True

    def __exit__(self, *_):
        self.c.stop_held = False
        if self.c.stop_asked:
            self.c.stop_asked = False
            self.c.stop()
