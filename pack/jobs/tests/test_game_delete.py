# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""删除游戏时另外勾选的原件和存档：只移到废纸篓；没移成的单独重试；启动器退出先移完；被强杀留在原处、下次打开再问。
全是临时文件夹里自建的假文件，废纸篓也是假的（game_delete.system_trash 换成移到临时文件夹）。"""
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import time
import unittest
from unittest.mock import patch

import test_free_space   # 先载它：jobcase 把 pack/jobs 放进模块路径
from core import atomic
import game_delete
import layout
import library
import sizes
from test_free_space import GID, MIB, OTHER, write

HERE = Path(__file__).resolve()


class Delete(test_free_space.FreeSpace):
    def setUp(self):
        super().setUp()
        self.bin = self.root / "bin"; self.bin.mkdir()
        self.mine = self.root / "下载"
        self.base, self.update = write(self.mine / "示例；冒险.nsp", 3 * MIB), write(self.mine / "更新.nsp", MIB)
        self.pack = lambda p, kind="base": dict(path=str(p), type=kind, titleId=GID, version=0, sha256=p.name.ljust(64, "0"), size=p.stat().st_size if p.exists() else 5 * MIB, format="")
        self.setgames([self.pack(self.base), self.pack(self.update, "update"), self.pack(self.base, "dlc")], [])
        self.gdir = layout.find_game(self.c, GID)
        write(self.gdir / "saves" / "s.dat", 8192); write(self.gdir / "save-backups" / "b.s2asave", 8192)

        self.saved = sum(p.stat().st_blocks * 512 for d in layout.save_entries(self.gdir) for p in d.rglob("*") if p.is_file())

        def trash(p):
            shutil.move(str(p), str(self.bin / Path(p).name))
        self.enterContext(patch.object(game_delete, "system_trash", trash))

    def setgames(self, mine, other):
        cat = self.c.catalog()
        for g in cat["games"]:
            g["packages"] = mine if g["id"] == GID else other if g["id"] == OTHER else g.get("packages", [])
        atomic(self.c.library / "catalog.json", cat)

    def job(self, **extra):
        c = self.context("delete", library=str(self.c.library), gameId=GID, **extra)
        seen, real = [], c.emit
        def emit(kind="progress", message="", done=None, total=None, **x):
            if kind == "removed":
                seen.append((x["item"], x["itemState"], x["itemIndex"], x["itemCount"]))
            return real(kind, message, done, total, **x)
        c.emit = emit
        return c, seen

    def pending(self):
        p = self.c.library / game_delete.PENDING
        return json.loads(p.read_text()) if p.exists() else {}

    def ids(self):
        return [g["id"] for g in self.c.catalog()["games"]]

    def test_plan_counts_what_delete_frees(self):
        p = game_delete.plan(self.context("deletePlan", library=str(self.c.library), gameId=GID))
        self.assertEqual((p["sources"]["bytes"], p["sources"]["total"], p["sources"]["missing"], p["sources"]["sharedWith"]), (4 * MIB, 2, 0, []))
        self.assertEqual(p["saves"]["bytes"], self.saved)
        self.assertEqual(library.delete(self.job()[0])["freedBytes"], p["gameBytes"])
        self.assertGreater(p["gameBytes"], 0)

    def test_background_delete_says_freeing_not_freed(self):
        # 真删交后台：作业结束时空间还没释放，只报 freeingBytes
        want = game_delete.plan(self.job()[0])["gameBytes"]
        with patch.object(library, "trash_background", lambda c, roots: True):
            out = library.delete(self.job()[0])
        self.assertEqual((out.get("freedBytes"), out["freeingBytes"]), (None, want))

    def test_unticked_stays(self):
        c, seen = self.job()
        out = library.delete(c)
        self.assertEqual((out["trashedBytes"], out["failed"], self.pending()), (0, [], {}))
        self.assertTrue(self.base.exists() and self.update.exists() and (self.gdir / "saves" / "s.dat").exists())
        self.assertEqual(seen, [("library", "deleting", 0, 1), ("library", "done", 1, 1)])
        self.assertEqual(list(self.bin.iterdir()), [])

    def test_ticked_go_to_trash_before_files_are_deleted(self):
        order, rm, trash = [], library._rm, game_delete.system_trash
        with patch.object(library, "_rm", lambda *a: (order.append("rm"), rm(*a))[1]), \
                patch.object(game_delete, "system_trash", lambda p: (order.append("trash"), self.assertNotIn(GID, self.ids()), self.assertIn(GID, self.pending()), trash(p))):
            c, seen = self.job(sources=True, saves=True)
            out = library.delete(c)
        self.assertEqual(order[:3], ["trash"] * 3); self.assertNotIn("trash", order[3:])
        self.assertEqual(seen, [("library", "deleting", 0, 3), ("sources", "deleting", 0, 3), ("sources", "done", 1, 3),
                                ("saves", "deleting", 1, 3), ("saves", "done", 2, 3), ("library", "done", 3, 3)])
        self.assertEqual(sorted(p.name for p in self.bin.iterdir()), sorted([self.base.name, self.update.name, self.gdir.name]))
        self.assertEqual(sorted(p.name for p in (self.bin / self.gdir.name).iterdir()), ["save-backups", "saves"])
        self.assertEqual((out["trashedBytes"], self.pending(), self.gdir.exists()), (4 * MIB + self.saved, {}, False))

    def test_drive_unplugged_then_retry(self):
        away = Path("/Volumes/Synthetic/示例.nsp")
        self.setgames([self.pack(self.base), self.pack(away, "update")], [])
        plan = game_delete.plan(self.context("deletePlan", library=str(self.c.library), gameId=GID))["sources"]
        self.assertEqual((plan["volume"], plan["missing"], plan["bytes"]), ("Synthetic", 1, 8 * MIB))
        c, seen = self.job(sources=True, saves=True)
        out = library.delete(c)
        self.assertEqual(out["failed"], [dict(item="sources", reason="unmounted", volume="Synthetic")])
        self.assertNotIn(GID, self.ids()); self.assertFalse(self.base.exists()); self.assertFalse(self.gdir.exists())   # 其余的照删
        self.assertGreater(out["freedBytes"], 0)
        self.assertEqual(self.pending()[GID]["items"], dict(sources=[str(away)]))   # 重试只剩没移成的那一个
        c, seen = self.job(retry=True)
        self.assertEqual(library.delete(c)["failed"][0]["reason"], "unmounted")
        with patch.object(game_delete, "_away", lambda p: ""):   # 盘接上了，但文件已经被玩家自己删了：没有东西要移，算完成
            c, seen = self.job(retry=True)
            self.assertEqual(library.delete(c)["failed"], [])
        self.assertEqual((seen, self.pending()), ([("sources", "deleting", 0, 1), ("sources", "done", 1, 1)], {}))

    def test_trash_refused_keeps_the_file(self):
        def refuse(p):
            raise game_delete.TrashError("noTrash", "x")
        with patch.object(game_delete, "system_trash", refuse):
            out = library.delete(self.job(sources=True, saves=True)[0])
        self.assertEqual([f["reason"] for f in out["failed"]], ["noTrash", "noTrash"])
        self.assertTrue(self.base.exists() and (self.gdir / "saves" / "s.dat").exists())
        library.delete(self.job(forget=True)[0])   # 不重试了：文件留在原处
        self.assertEqual(self.pending(), {}); self.assertTrue(self.base.exists())

    def test_shared_originals_and_old_copies(self):
        old, both = write(self.c.library / "sources" / "a.nsp", MIB), write(self.c.library / "sources" / "both.nsp", MIB)
        copy = lambda p: dict(self.pack(p), path="sources/" + p.name)
        self.setgames([self.pack(self.base), copy(old), copy(both)], [self.pack(self.base), copy(both)])
        plan = game_delete.plan(self.context("deletePlan", library=str(self.c.library), gameId=GID))["sources"]
        self.assertEqual((len(plan["sharedWith"]), plan["total"]), (1, 1))
        library.delete(self.job()[0])
        self.assertFalse(old.exists(), "旧版复制进来的跟着删"); self.assertTrue(both.exists(), "别的款还在用"); self.assertTrue(self.base.exists())

    def test_folder_holding_the_library_is_never_moved(self):
        self.setgames([dict(self.pack(self.base), path=str(self.c.library.parent), format="loose")], [])
        out = library.delete(self.job(sources=True)[0])
        self.assertEqual(out["failed"][0]["item"], "sources"); self.assertTrue(self.c.library.exists())

    def test_startup_asks_only_about_interrupted(self):
        games = lambda: self.c.catalog()["games"]
        row = dict(name="示例", items=dict(sources=["/x"]))
        path = self.c.library / game_delete.PENDING
        atomic(path, {GID: dict(row, pid=0), "0100BBBBBBBBB000": dict(row, pid=0), "0100CCCCCCCCC000": dict(row, pid=os.getpid())})
        self.assertEqual(game_delete.startup(self.c, games()), [dict(gameId="0100BBBBBBBBB000", name="示例", items=["sources"])])
        self.assertEqual(sorted(self.pending()), ["0100BBBBBBBBB000", "0100CCCCCCCCC000"], "又加回游戏库的不再提，还在移的留着")

    def test_saves_beside_new_files_go_alone(self):
        record = dict(items=dict(saves=[str(self.gdir)]))
        game_delete.move(self.c, GID, record, lambda *a, **k: None)
        self.assertTrue(self.gdir.is_dir()); self.assertFalse((self.gdir / "saves").exists())
        self.assertTrue((self.bin / "saves" / "s.dat").exists())

    def quit(self, how):
        """真起一个作业进程，移第一个原件的途中「启动器」没了 / 作业被强杀"""
        req, mark = self.root / "quit.json", self.root / "mark"
        atomic(req, self.request | dict(taskId="quit", operation="delete", gameId=GID, library=str(self.c.library), sources=True, saves=True))
        job = subprocess.Popen([sys.executable, str(HERE), "--job", str(req), str(self.bin), str(mark)], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, cwd=HERE.parent)
        try:
            deadline = time.monotonic() + 30
            while not mark.exists() and time.monotonic() < deadline:
                time.sleep(0.02)
            self.assertTrue(mark.exists(), "作业没跑到移原件")
            job.stdout.close()   # 启动器那一端没了
            job.send_signal(how)
            job.wait(30)
        finally:
            job.kill()

    @unittest.skipIf(os.name == "nt", "废纸篓只有 macOS 这条路")
    def test_launcher_quits_midway_everything_ticked_is_moved(self):
        self.quit(signal.SIGTERM)
        self.assertFalse(self.base.exists() or self.update.exists() or self.gdir.exists())
        self.assertEqual((self.pending(), len(list(self.bin.iterdir()))), ({}, 3))

    @unittest.skipIf(os.name == "nt", "废纸篓只有 macOS 这条路")
    def test_killed_midway_leaves_the_rest_and_asks(self):
        self.quit(signal.SIGKILL)
        self.assertTrue(self.update.exists() and (self.gdir / "saves" / "s.dat").exists())
        self.assertEqual(game_delete.startup(self.c, self.c.catalog()["games"])[0]["items"], ["sources", "saves"])
        self.assertTrue(self.update.exists(), "不自动接着移")
        self.assertEqual(library.delete(self.job(retry=True)[0])["failed"], [])
        self.assertFalse(self.update.exists() or self.gdir.exists())


def job_main(req, bin_, mark):
    """作业进程：假废纸篓，每移一个花 0.6 秒"""
    import main
    def trash(p):
        Path(mark).touch(); time.sleep(0.6)
        shutil.move(str(p), os.path.join(bin_, Path(p).name))
    game_delete.system_trash = trash
    main.run_request(req)
    os._exit(0)


# 只继承夹具，不重跑父类的用例
for _name in [n for n in dir(test_free_space.FreeSpace) if n.startswith("test_")]:
    setattr(Delete, _name, None)

if __name__ == "__main__":
    if sys.argv[1:2] == ["--job"]:
        job_main(*sys.argv[2:])
    unittest.main()
