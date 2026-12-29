# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""换上存档位置里的新存档之前，先把所有玩家现在的存档备份一份（只在 Mac 起局时）。

宿主起局时发现存档位置（SaveData、SaveData-<名字>）和上次记的不一样，就整份换掉那位玩家的存档（services SaveFolder.cs），原来的没有留。
这里在起宿主之前先看有没有要换的：有就写一份 .s2asave 到 save-backups/auto/，恢复存档时能选回来。
备份不了 → 这次不把存档位置交给宿主：沿用现在的存档照常玩，放进去的文件原样留着，下次起局再试。"""
import hashlib
import json
import os
import re
import sys
import time
import zipfile
from pathlib import Path

import layout
import save_shelf
import saves
from core import Failure, atomic, make_dirs, read

KEEP = 10
FAILED = "savedata-backup-failed.txt"   # 在就是上次起局没备份成、没换上（启动器存档页写原因）
MARKS = ".marks.json"                   # 每份备份是为哪些存档位置内容做的
OWN = re.compile(r"\d{8}-\d{6}(-\d+)?\.s2asave")
SKIP = {".ds_store", "thumbs.db", "desktop.ini", "edizon_save_metadata.json"}


def _digest(folder, core):
    rows = []
    for parent, dirs, names in os.walk(folder):
        dirs[:] = [d for d in dirs if not d.startswith(".") and d.lower() not in SKIP]
        for n in names:
            if n.startswith(".") or n.lower() in SKIP or n.lower().endswith(".s2asave"):
                continue
            p = Path(parent) / n
            rel = str(p.relative_to(folder))
            if core and rel != "user" and rel.split(os.sep)[0] not in ("save", "save_device"):
                continue
            with p.open("rb") as f:
                rows.append((rel.encode("utf-16-be", "surrogatepass"), rel, p.stat().st_size, hashlib.file_digest(f, "sha256").hexdigest().upper()))
    if not rows:
        return ""
    text = "".join(f"{rel}\t{size}\t{sha}\n" for _, rel, size, sha in sorted(rows))   # 顺序同 .NET StringComparer.Ordinal（按 UTF-16）
    return hashlib.sha256(text.encode("utf-8", "surrogatepass")).hexdigest().upper()


def mark(folder):
    """存档位置内容的摘要，算法同 services SaveFolder.Mark。对不上只会多备份一次"""
    folder = Path(folder)
    if not folder.is_dir():   # 写回换到一半断了：宿主起局先放回这一份（SaveFolder.Recover）
        folder = next((p for p in (folder.with_name(folder.name + s) for s in (".next", ".old")) if p.is_dir()), None)
        if folder is None:
            return ""
    names = [d.name for d in folder.iterdir() if d.is_dir() and not d.name.startswith(".")]
    fixed = any(n in ("save", "save_device") for n in names) and all(n in ("save", "save_device") or n.endswith((".work", ".new")) for n in names)
    return _digest(folder, fixed)


def _players(c):
    """这局宿主会读的存档位置 → {后缀: 文件夹名}（后缀同 savedata-state<后缀>.txt）"""
    player = saves.requested_player(c.r)
    everyone = ([player] if player else [dict(user=saves.FIRST_PLAYER, folder="SaveData")]) + (saves.requested_local_players(c.r) or [])
    return {"" if p["user"] == saves.FIRST_PLAYER else "-" + p["user"]: p["folder"] for p in everyone}


def _changed(root, home, players):
    out = {}
    for suffix, folder in players.items():
        try:
            now = mark(home / folder)
        except OSError:
            now = "?"   # 读不全：当作变了，多备份一次
        state = root / f"savedata-state{suffix}.txt"
        if now and now != (state.read_text(encoding="utf-8", errors="replace").strip() if state.is_file() else None):
            out[suffix] = now
    return out


class _Quiet:
    """备份借用 saves 的写法，但不把它的进度和报错当成这局的（起局照常）；取消照常停"""
    def __init__(self, c):
        self._c = c

    def __getattr__(self, name):
        return getattr(self._c, name)

    def progress(self, *_):
        self._c.check()

    def diagnostic(self, message, **_):
        print("[起局] 换上存档前的自动备份：" + message, file=sys.stderr, flush=True)  # 非玩家句


def _first_user(c, game, root, others):
    """第一个玩家现在的存档属于哪个用户号；拿不准 → None（照宿主的缺省）"""
    files, dirs = saves.scan(c, root)
    owners = {u for (_, kind), users in saves.ownership(saves.save_entries(lambda n: (root / n).read_bytes(), files, dirs)).items() if kind == "account" for u in users}
    hint = saves.folder_user(layout.path(c, game["id"], "SaveData", create=False), int(game["id"], 16))
    if hint in owners:
        return hint
    left = owners - others
    return next(iter(left)) if len(left) == 1 and saves.DEFAULT_USER not in left else None


def _hold_back(c, game, root, env):
    """这次不换：不给宿主存档位置（不读入，也不写回）。用户号原来从存档位置里认，这里改成明写"""
    env.pop("S2A_SAVE_FOLDER", None)
    roster = json.loads(env.get("S2A_LOCAL_PLAYERS") or "[]")
    others = {p["user"] for p in roster} - {saves.FIRST_PLAYER}
    try:
        user = _first_user(c, game, root, others)
    except (ValueError, OSError, KeyError):
        user = None
    if not user:
        return
    if env.get("S2A_PLAYER_USER", saves.FIRST_PLAYER) == saves.FIRST_PLAYER:
        env["S2A_PLAYER_USER"] = user
    if roster:
        env["S2A_LOCAL_PLAYERS"] = json.dumps([p | dict(user=user) if p["user"] == saves.FIRST_PLAYER else p for p in roster], ensure_ascii=False, separators=(",", ":"))


def _write(c, game, root, auto, changed):
    have = save_shelf.same(auto.parent, (save_shelf.current(c, root) or {}).get("content"))
    if have:   # 已经有一样的备份：只更新时间
        os.utime(have["path"])
        return
    make_dirs(auto)
    marks = read(auto / MARKS, {})
    marks = marks if isinstance(marks, dict) else {}
    have = sorted((p for p in auto.iterdir() if OWN.fullmatch(p.name)), key=lambda p: (p.stat().st_mtime_ns, p.name))
    stamp = time.strftime("%Y%m%d-%H%M%S")
    name = next(n for n in [stamp + ".s2asave"] + [f"{stamp}-{i}.s2asave" for i in range(2, 100)] if not (auto / n).exists())
    saves.write_archive(_Quiet(c), game, root, auto / name)
    # 上一份就是为同样的内容做的、宿主还说认不出（没换上）：这份更新，换掉它，不把更早的挤出去
    stuck = all((root / f"savedata-problem{s}.txt").is_file() for s in changed)
    drop = have[-1:] if have and stuck and marks.get(have[-1].name) == changed else []
    kept = [p for p in have if p not in drop]
    drop += kept[:max(0, len(kept) + 1 - KEEP)]
    try:
        for p in drop:
            p.unlink(missing_ok=True)
        atomic(auto / MARKS, {n: m for n, m in marks.items() if (auto / n).exists()} | {name: changed})
    except OSError as e:   # 备份已经写好：旧的没清掉不影响
        print(f"[起局] 旧的自动备份没清掉：{e}", file=sys.stderr, flush=True)  # 非玩家句


def guard(c, game, env):
    """起宿主之前调（拿着这款的锁）。没有要换的就只算一次摘要"""
    root, _, backups = saves.locations(c, game)
    changed = _changed(root, layout.path(c, game["id"], "SaveData", create=False).parent, _players(c))
    failed = root / FAILED
    try:
        if changed and any(n.startswith("bis/user/save/") for n in saves.scan(c, root)[0]):
            _write(c, game, root, backups / "auto", changed)
    except (Failure, ValueError, OSError, KeyError, TypeError, zipfile.BadZipFile) as e:
        print(f"[起局] 换上放进来的存档之前没备份成，这次不换：{e}", file=sys.stderr, flush=True)  # 非玩家句
        _hold_back(c, game, root, env)
        try:
            failed.write_text("1", encoding="utf-8")
        except OSError:
            pass
        return
    failed.unlink(missing_ok=True)
