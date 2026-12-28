# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""这台 Mac 上的存档备份：都在这款的 save-backups/ 里（和存档同一层），一份一个 .s2asave。

manual/        玩家点「备份」留的；iCloud 两边不同时没选的那份也收在这里
auto/          换上存档位置里的新存档之前自动留的（save_swap.py）
<事务号>/      恢复之前自动留的 before-restore*.s2asave，旁边的 data/ 是原来的目录

同样的内容只留一份：和所有备份比，有一样的就把那份的时间改成现在。以前留下的重复不自动删。
备份的 id = 相对 save-backups/ 的路径，时间 = 文件的修改时间。"""
import contextlib
import datetime
import hashlib
import json
import os
import re
import shutil
import struct
import tempfile
import time
import uuid
import zipfile
from pathlib import Path

import layout
import saves
from core import Failure, make_dirs, read

MANUAL = "manual"
_ID = re.compile(r"(?:manual|auto)/[^/\\.][^/\\]*\.s2asave|[0-9a-f]{32}/before-restore(?:-\d+)?\.s2asave")
_BAD = (ValueError, OSError, KeyError, TypeError, RuntimeError, zipfile.BadZipFile)


def content(files):
    """[(路径, sha256)] → 存档内容的摘要：只算存档文件，不算索引、用户资料和游戏自己留的隐藏副本"""
    rows = sorted((p, h) for p, h in files if p.startswith("bis/user/save/") and not any(x.startswith(".") for x in p.split("/")))
    return hashlib.sha256("".join(f"{p}\0{h}\n" for p, h in rows).encode("utf-8", "surrogatepass")).hexdigest() if rows else ""


def manifest(path):
    with saves.bounded_zip(path) as z:
        if z.getinfo("manifest.json").file_size > saves.MAX_MANIFEST:
            raise ValueError("oversized manifest")
        m = json.loads(z.read("manifest.json"))
    if m.get("format") != "S2ArmSave":
        raise ValueError("not a save backup")
    return m


def entries(backups):
    """每一份备份，新的在前"""
    out = []
    for p in (*backups.glob("manual/*.s2asave"), *backups.glob("auto/*.s2asave"), *backups.glob("*/before-restore*.s2asave")) if backups.is_dir() else ():
        ident = p.relative_to(backups).as_posix()
        if not _ID.fullmatch(ident) or p.is_symlink() or not p.is_file():
            continue
        row = dict(id=ident, path=str(p), kind="restore" if p.name.startswith("before-restore") else p.parent.name, at=p.stat().st_mtime, readable=False, bytes=p.stat().st_size, version=None, content="")
        with contextlib.suppress(*_BAD):
            m = manifest(p)
            row |= dict(content=content((f["path"], f["sha256"]) for f in m["files"]), bytes=sum(f["size"] for f in m["files"]), version=m["game"].get("version"), readable=True)
        out.append(row)
    return sorted(out, key=lambda r: (r["at"], r["id"]), reverse=True)


def same(backups, digest):
    """内容一样的那份里最新的；没有 = None"""
    return next((r for r in entries(backups) if digest and r["content"] == digest), None)


def current(c, root):
    """现在的存档；还没有 = None"""
    files, _ = saves.scan(c, root)
    mine = {n: info for n, info in files.items() if saves.allowed(n)}
    if not any(n.startswith("bis/user/save/") for n in mine):
        return None
    return dict(content=content((n, saves.hash_file(c, root / n)) for n in mine if n.startswith("bis/user/save/")),
                bytes=sum(i[2] for i in mine.values()), at=max(i[3] for i in mine.values()) / 1e9)


def fresh(folder):
    stamp = time.strftime("%Y%m%d-%H%M%S")
    return next(folder / n for n in [stamp + ".s2asave"] + [f"{stamp}-{i}.s2asave" for i in range(2, 1000)] if not (folder / n).exists())


def keep(c, game, root, backups, destination=None):
    """把现在的存档收成一份备份 →（文件, 这次有没有新增）"""
    now = current(c, root)
    if have := same(backups, now and now["content"]):
        path = backups / have["id"]
        os.utime(path)
        return path, False
    destination = destination or fresh(backups / MANUAL)
    made = not destination.parent.exists()
    make_dirs(destination.parent)
    try:
        saves.write_archive(c, game, root, destination)
    except BaseException:
        if made:
            with contextlib.suppress(OSError):
                destination.parent.rmdir()
        raise
    return destination, True


def listing(c):
    """saveList（只读，不等锁：玩着游戏也看得到）"""
    game = c.game()
    root, _, backups = saves.locations(c, game)
    now = None
    with contextlib.suppress(*_BAD):   # 正在写存档：这次说不准
        now = current(c, root)
    newest, rows = {}, []
    for r in entries(backups):
        digest = r.pop("content")
        rows.append(r | dict(same=bool(now and digest and digest == now["content"] and digest not in newest), twinAt=newest.get(digest)))
        if digest:
            newest.setdefault(digest, r["at"])
    return dict(current=now and dict(bytes=now["bytes"], at=now["at"]), backups=rows, folder=str(backups), version=saves.identity(game)["version"], **saves.pending_seed_info(c, game["id"]))


def _drop(path):
    """先改名再删：删到一半断了，清单里也不会剩半份"""
    gone = path.with_name(".deleting-" + uuid.uuid4().hex)
    os.rename(path, gone)
    with contextlib.suppress(OSError):
        layout.remove_tree(gone) if gone.is_dir() and not gone.is_symlink() else gone.unlink()


def delete(c):
    """saveDelete：backups = Mac 备份的 id，phoneBackups = 设备备份的 id。删不掉的列在 failed，其余照删"""
    c.begin("删除存档备份")
    with c.lock():
        game = c.game()
        _, transactions, backups = saves.locations(c, game)
        phones = layout.path(c, game["id"], "save_backup", create=False)
        busy = (transactions / (game["id"] + ".json")).exists()   # 有没收尾的恢复：它还要用旁边的 data/
        for old in (*backups.glob("**/.deleting-*"), *phones.glob(".deleting-*")):
            with contextlib.suppress(OSError):
                layout.remove_tree(old) if old.is_dir() else old.unlink()
        out = dict(deleted=[], phoneDeleted=[], failed=[])
        for ident in c.r.get("backups") or []:
            c.check()
            path = backups / str(ident)
            if not _ID.fullmatch(str(ident)):
                out["failed"].append(ident)
                continue
            try:
                if path.is_symlink() or path.exists():
                    alone = path.name.startswith("before-restore") and not busy and not [p for p in path.parent.glob("before-restore*.s2asave") if p != path]
                    _drop(path.parent if alone else path)
                out["deleted"].append(ident)
            except OSError:
                out["failed"].append(ident)
        for ident in c.r.get("phoneBackups") or []:
            c.check()
            path = phones / str(ident)
            try:
                if not re.fullmatch(r"[^/\\.][^/\\]*", str(ident)) or path.is_symlink() or path.exists() and not path.is_dir():
                    raise OSError("not a backup")
                if path.exists():
                    _drop(path)
                out["phoneDeleted"].append(ident)
            except OSError:
                out["failed"].append(ident)
        return out


def keep_file(c):
    """saveKeep：把一份现成的 .s2asave 收成这台 Mac 的备份，时间用它自己的"""
    c.begin("备份游戏存档")
    with c.lock():
        game = c.game()
        _, _, backups = saves.locations(c, game)
        source = Path(c.r["path"])
        try:
            with saves.open_archive(c, source) as (_, m):
                if m["game"]["id"] != game["id"] or m.get("damaged"):
                    raise ValueError("another game or damaged")
            digest = content((f["path"], f["sha256"]) for f in m["files"])
            if have := same(backups, digest):
                return dict(backup=have["id"], added=False)
            at = datetime.datetime.fromisoformat(m["createdAt"]).timestamp()
            folder = backups / MANUAL
            make_dirs(folder)
            target = fresh(folder)
            part = target.with_name("." + target.name + ".partial")
            try:
                shutil.copyfile(source, part)
                os.utime(part, (at, at))
                os.rename(part, target)
            finally:
                part.unlink(missing_ok=True)
        except Failure:
            raise
        except _BAD:
            saves.fail(c, "备份失败，原存档未修改。请检查目录、权限和存档完整性。", "backup")
        return dict(backup=target.relative_to(backups).as_posix(), added=True)


# ---- 设备备份（save_backup/<名>/，见 install.py）和 .s2asave 互转 ----
# 设备备份：存档文件放在最外层，索引和用户资料在 _saveindex_/，玩家放原生存档的 SaveData 在 _savedata_/（不跟着换到别台）
NO_INDEX = "这份备份没有存档索引或用户资料，换到别台游戏认不出，只能恢复到原来那台。"


def _index_ids(data):
    """存档索引 → {存档号: 是不是玩家 / 设备存档}（写法见 saves.save_entries）"""
    out = {}
    for at in range(12, len(data) - 0x8B, 0x8C):
        key, value = data[at + 12 : at + 0x4C], data[at + 0x4C : at + 0x8C]
        out["%016x" % struct.unpack_from("<Q", value)[0]] = key[0x20] in (1, 3) and value[0x18] == 1
    return out


def phone_tree(src, dest):
    """设备备份 → 和这台 Mac 的存档一样的目录结构"""
    import install
    src, dest, index = Path(src), Path(dest), Path(src) / install.PHONE_SAVE_INDEX
    if not install.has_save_index(src):
        raise Failure(NO_INDEX, code="save_no_index")
    ids = _index_ids((index / install.PHONE_SAVE_INDEX_FILE).read_bytes())
    pairs = [(p, dest / "bis/user/save" / p.relative_to(src)) for p in install._save_files(src) if p.relative_to(src).parts[0] in ids]   # 索引里没有的游戏也读不到
    for sid, player in ids.items():
        if player:   # 空的存档拉回来时没有目录
            make_dirs(dest / "bis/user/save" / sid / "0")
    pairs += [(p, dest / "bis/system/save" / p.relative_to(index / "index")) for p in (index / "index").rglob("*") if p.is_file()]
    for a, b in pairs + [(index / "Profiles.json", dest / saves.PROFILE)]:
        make_dirs(b.parent)
        shutil.copyfile(a, b)


def from_phone(c, game, ident):
    """一份设备备份 → .s2asave（放在应用数据目录，检查和恢复用同一份）"""
    import install
    src = install.phone_backup(c, game["id"], ident)
    mark = read(src / install.PHONE_SAVE_MARK, None) or {}
    digest = install._save_digest(src)
    folder = c.private / "save-convert"
    make_dirs(folder)
    target = folder / f"{game['id']}-{hashlib.sha256((src.name + digest).encode()).hexdigest()[:24]}.s2asave"
    if target.is_file():
        return target
    for old in folder.iterdir():
        with contextlib.suppress(OSError):
            layout.remove_tree(old) if old.is_dir() else old.unlink()
    at = datetime.datetime.fromtimestamp(mark.get("at") or src.stat().st_mtime, datetime.UTC).isoformat()
    who = saves.identity(game)
    if mark.get("version") not in (None, who["version"]):
        who["version"] = mark["version"]
        del who["contents"]
    tree = folder / uuid.uuid4().hex
    try:
        phone_tree(src, tree)
        saves.write_archive(c, game, tree, target, dict(createdAt=at, game=who))
    except Failure:
        raise
    except _BAD:
        saves.fail(c, "备份损坏、格式不支持或包含不安全路径，已拒绝恢复。", "invalid")
    finally:
        shutil.rmtree(tree, ignore_errors=True)
    return target


def to_phone(c, game, archive, dest):
    """.s2asave → 设备备份的样子"""
    import install
    dest = Path(dest)
    try:
        with saves.open_archive(c, Path(archive)) as (z, m):
            if m["game"]["id"] != game["id"]:
                saves.fail(c, "备份属于另一款游戏，已拒绝恢复。", "wrong_game")
            if m.get("damaged"):
                saves.fail(c, "备份文件 CRC 或 SHA-256 校验失败，已拒绝恢复。", "damaged")
            for f in m["files"]:
                name = f["path"]
                for prefix, to in (("bis/user/save/", ""), ("bis/system/save/", install.PHONE_SAVE_INDEX + "/index/"), (saves.PROFILE, install.PHONE_SAVE_INDEX + "/Profiles.json")):
                    if name.startswith(prefix):
                        out = dest / (to + name[len(prefix):])
                        break
                if any(p.startswith(".") for p in Path(name).parts):   # 从设备备份时也不收隐藏文件
                    continue
                make_dirs(out.parent)
                with z.open("payload/" + name) as a, out.open("xb") as b:
                    shutil.copyfileobj(a, b)
    except Failure:
        raise
    except _BAD:
        saves.fail(c, "备份损坏、格式不支持或包含不安全路径，已拒绝恢复。", "invalid")


def for_phone(c, gid, dest, there):
    """恢复到设备的来源是这台 Mac 的（macBackup = 备份的 id，current = 现在的存档，path = 别处的备份文件）→ dest 里放成设备备份的样子。
    别的工具的存档只换一位玩家的，要并进设备现在的那份（there）里"""
    game = c.game()
    root, _, backups = saves.locations(c, game)
    with tempfile.TemporaryDirectory(dir=c.private) as w:
        w = Path(w)
        if c.r.get("macBackup"):
            archive = backups / str(c.r["macBackup"])
            if not _ID.fullmatch(str(c.r["macBackup"])) or not archive.is_file():
                raise Failure("找不到这份存档备份：请在列表里重新选一份。", code="save_invalid")
        elif c.r.get("current"):
            archive = w / "now.s2asave"
            with saves.stopped(c, tolerate=True):
                try:
                    saves.write_archive(c, game, root, archive)
                except _BAD:
                    saves.fail(c, "备份失败，原存档未修改。请检查目录、权限和存档完整性。", "backup")
        else:
            archive = Path(c.r["path"]).expanduser()
            if not saves.own_backup(archive):
                if there:
                    phone_tree(there, w / "tree")
                archive, _ = saves.external_archive(c, game, w / "tree", archive)
        to_phone(c, game, archive, dest)
