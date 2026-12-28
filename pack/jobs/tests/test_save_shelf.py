# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""这台 Mac 上的存档备份（save_shelf.py）：固定位置、全部列出、同样内容只留一份、删除。
游戏库是真的（test_saves 的造法）；失败和中途取消都要保住当前存档和别的备份。"""
import os
import sys
import unittest
import uuid
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import save_shelf  # noqa: E402
import save_swap  # noqa: E402
import saves  # noqa: E402
import tests.test_saves as ts  # noqa: E402
from core import Cancelled, Failure  # noqa: E402


class Shelf(unittest.TestCase):
    setUp = ts.SaveTests.setUp
    context = ts.SaveTests.context
    put = ts.SaveTests.put

    @property
    def box(self):
        return self.root.parent / "save-backups"

    def keep(self):
        return saves.backup(self.context(operation="saveBackup"))

    def rows(self):
        return save_shelf.listing(self.context(operation="saveList"))["backups"]

    def age(self, row, at):
        os.utime(self.box / row["id"], (at, at))

    def restore(self, row, **extra):
        path = str(self.box / row["id"])
        seen = saves.inspect(self.context(operation="saveInspect", path=path))
        return saves.restore(self.context(operation="saveRestore", path=path, **seen, **extra))

    def test_backup_goes_to_the_fixed_place_and_is_listed(self):
        r = self.keep()
        self.assertTrue(r["added"])
        out = save_shelf.listing(self.context(operation="saveList"))
        [row] = out["backups"]
        self.assertEqual((row["id"], row["kind"], row["same"], row["version"]), (r["backup"], "manual", True, 1))
        self.assertEqual(row["bytes"], out["current"]["bytes"])
        self.assertEqual(Path(out["folder"]), self.box)
        self.assertEqual((self.box / r["backup"]).parent.parent, self.box, "和存档在同一层")

    def test_same_content_only_moves_the_time(self):
        first = self.keep()
        self.put(ts.PROGRESS, b"second"); self.keep()
        self.put(ts.PROGRESS, b"checkpoint-one")
        self.age(dict(id=first["backup"]), 1000)
        again = self.keep()
        self.assertEqual((again["backup"], again["added"]), (first["backup"], False), "和所有备份比，不只最近一份")
        rows = self.rows()
        self.assertEqual([r["id"] for r in rows][0], first["backup"])
        self.assertEqual(len(rows), 2)

    def test_profile_changes_do_not_make_a_new_backup(self):
        self.keep()
        self.put("system/Profiles.json", (self.root / "system/Profiles.json").read_bytes().replace(b"Fixture", b"Renamed"))
        self.assertFalse(self.keep()["added"])

    def test_old_duplicates_stay_and_name_the_newer_one(self):
        a = self.keep()["backup"]
        copy = self.box / "auto" / "20260101-000000.s2asave"; copy.parent.mkdir()
        copy.write_bytes((self.box / a).read_bytes()); os.utime(copy, (1000, 1000))
        new, old = self.rows()
        self.assertEqual((new["same"], old["same"], old["twinAt"], new["twinAt"]), (True, False, new["at"], None))

    def test_every_copy_made_before_a_restore_is_listed(self):
        self.keep()
        for n in (b"two", b"three"):
            self.put(ts.PROGRESS, n)
            manual = next(r for r in self.rows() if r["kind"] == "manual")
            done = self.restore(manual)
            self.assertEqual(self.rows()[0]["id"], done["backup"], "恢复前备份在最上面")
        rows = self.rows()
        self.assertEqual([r["kind"] for r in rows], ["restore", "restore", "manual"])
        self.assertTrue(rows[2]["same"])

    def test_restore_keeps_no_second_copy_of_what_is_already_backed_up(self):
        first = self.keep()["backup"]
        self.put(ts.PROGRESS, b"two"); second = self.keep()["backup"]
        self.age(dict(id=second), 1000)
        done = self.restore(dict(id=first))
        self.assertEqual(done["backup"], second)
        self.assertEqual([r["id"] for r in self.rows()], [second, first])
        self.assertEqual(sorted(p.name for p in self.box.iterdir()), ["manual"], "没有剩下只有目录、看不到的副本")
        self.restore(dict(id=second))
        self.assertEqual((self.root / ts.PROGRESS).read_bytes(), b"two", "再按一次恢复就换回来")

    def test_write_failure_leaves_no_half_backup(self):
        with patch.object(saves.zipfile.ZipFile, "open", side_effect=OSError("满了")), self.assertRaises(Failure):
            self.keep()
        self.assertEqual(self.rows(), [])
        self.assertEqual([p for p in self.box.rglob("*") if p.is_file()], [])
        self.assertEqual((self.root / ts.PROGRESS).read_bytes(), b"checkpoint-one")

    def test_no_save_says_so(self):
        saves.layout.remove_tree(self.root)
        out = save_shelf.listing(self.context(operation="saveList"))
        self.assertEqual((out["current"], out["backups"]), (None, []))
        with self.assertRaises(Failure) as e:
            self.keep()
        self.assertEqual(e.exception.code, "save_empty")

    def test_unreadable_backup_is_listed_and_can_be_deleted(self):
        bad = self.box / "manual" / "broken.s2asave"; bad.parent.mkdir(parents=True); bad.write_bytes(b"x")
        [row] = self.rows()
        self.assertEqual((row["id"], row["readable"]), ("manual/broken.s2asave", False))
        self.assertEqual(self.delete(row["id"])["deleted"], [row["id"]])
        self.assertEqual(self.rows(), [])

    def delete(self, *ids, **extra):
        return save_shelf.delete(self.context(operation="saveDelete", backups=list(ids), **extra))

    def test_delete_one_and_many(self):
        ids = []
        for n in (b"1", b"2", b"3"):
            self.put(ts.PROGRESS, n); ids.append(self.keep()["backup"])
        self.assertEqual(self.delete(ids[0])["deleted"], [ids[0]])
        self.delete(*ids[1:])
        self.assertEqual(self.rows(), [])
        self.assertEqual((self.root / ts.PROGRESS).read_bytes(), b"3", "当前存档不动")

    def test_delete_takes_nothing_but_backups(self):
        kept = self.keep()["backup"]
        outside = self.root.parent / "game.json"
        for bad in ("../game.json", "../saves", str(outside), "manual", "", ".", "manual/../../game.json", "没有.s2asave"):
            r = self.delete(bad)
            self.assertEqual((r["deleted"], r["failed"]), ([], [bad]), bad)
        self.assertTrue(outside.is_file())
        self.assertEqual([r["id"] for r in self.rows()], [kept])
        link = self.box / "manual" / "link.s2asave"; link.symlink_to(outside)
        self.delete("manual/link.s2asave")
        self.assertTrue(outside.is_file())

    def test_delete_stopped_or_failing_halfway_keeps_the_rest_whole(self):
        ids = []
        for n in (b"1", b"2"):
            self.put(ts.PROGRESS, n); ids.append(self.keep()["backup"])
        real = os.rename

        def rename(a, b):
            if str(a).endswith(ids[0]):
                raise PermissionError("只读")
            real(a, b)
        with patch.object(save_shelf.os, "rename", rename):
            r = self.delete(*ids)
        self.assertEqual((r["deleted"], r["failed"]), ([ids[1]], [ids[0]]))
        self.assertEqual([x["id"] for x in self.rows()], [ids[0]])
        c = self.context(operation="saveDelete", backups=[ids[0]]); c.cancelled = True
        with self.assertRaises(Cancelled):
            save_shelf.delete(c)
        self.assertTrue(self.rows()[0]["readable"])

    def test_deleting_the_copy_made_before_a_restore_takes_its_folder(self):
        self.keep(); self.put(ts.PROGRESS, b"two")
        done = self.restore(self.rows()[0])
        self.delete(done["backup"])
        self.assertEqual(sorted(p.name for p in self.box.iterdir()), ["manual"])
        self.assertEqual((self.root / ts.PROGRESS).read_bytes(), b"checkpoint-one")

    def test_copy_still_needed_by_an_unfinished_restore_keeps_its_data(self):
        token = self.box / uuid.uuid4().hex; (token / "data").mkdir(parents=True); (token / "data/x").write_bytes(b"x")
        (token / "before-restore.s2asave").write_bytes(b"x")
        _, transactions, _ = saves.locations(self.context(), self.game)
        transactions.mkdir(exist_ok=True); (transactions / (ts.GID + ".json")).write_text("{}")
        self.delete(token.name + "/before-restore.s2asave")
        self.assertTrue((token / "data/x").is_file())

    def test_keep_the_version_not_chosen(self):
        """两边的存档不同：没选的那份先收成这台 Mac 的备份，时间是它自己的；已经有一样的就不多一份"""
        self.keep(); self.put(ts.PROGRESS, b"theirs")
        other = self.directory / "snap.s2asave"
        saves.write_archive(self.context(), self.game, self.root, other)
        self.put(ts.PROGRESS, b"mine")
        keep = lambda: save_shelf.keep_file(self.context(operation="saveKeep", path=str(other)))
        r = keep()
        self.assertTrue(r["added"]); self.assertFalse(keep()["added"])
        self.assertEqual(len(self.rows()), 2)
        self.restore(dict(id=r["backup"]))
        self.assertEqual((self.root / ts.PROGRESS).read_bytes(), b"theirs")

    def test_keep_refuses_another_game_and_broken_files(self):
        broken = self.directory / "x.s2asave"; broken.write_bytes(b"no")
        with self.assertRaises(Failure):
            save_shelf.keep_file(self.context(operation="saveKeep", path=str(broken)))
        self.assertEqual(self.rows(), [])

    def test_automatic_backup_does_not_repeat_what_is_kept(self):
        first = self.keep()["backup"]
        c = self.context()
        save_swap._write(c, self.game, self.root, self.box / "auto", {"": "X"})
        self.assertEqual([r["id"] for r in self.rows()], [first])


if __name__ == "__main__":
    unittest.main()
