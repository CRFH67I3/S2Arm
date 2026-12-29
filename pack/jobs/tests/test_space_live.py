# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""释放空间删完直接扣、不重扫；存储总览一款一款回报、先给上次的数字；整批读目录和逐项读量出来一样。
对照的真值都是删完之后重新完整量一遍；全是临时文件夹里自建的假文件。"""
import os
import shutil
import subprocess
import sys
import unittest
from unittest.mock import patch

import test_free_space   # 先载它：jobcase 把 pack/jobs 放进模块路径
from core import Failure
import layout
import library
import sizes
from test_free_space import GID, MIB, OTHER, write


def clone(src, dst):
    dst.parent.mkdir(parents=True, exist_ok=True)
    if sys.platform == "darwin" and subprocess.run(["cp", "-c", str(src), str(dst)]).returncode == 0:
        return
    shutil.copy2(src, dst)


class Live(test_free_space.FreeSpace):
    def setUp(self):
        super().setUp()
        # 几项共用的块：解包、Mac 版本、iPhone 包里的 romfs 是同一组克隆；另有一条跨项硬链接
        self.rom = write(layout.build_dir(self.c, GID) / "extract" / "big.bin", 4 * MIB)
        clone(self.rom, layout.image_mac(self.c, GID) / "romfs" / "big.bin")
        clone(self.rom, layout.image_ios(self.c, GID) / ".pack" / "big.bin")
        hard = write(layout.image_mac(self.c, GID) / "hard.bin", 2 * MIB)
        os.link(hard, layout.image_ios(self.c, GID) / ".pack" / "hard.bin")

    def job(self, op, **extra):
        c = self.context(op, library=str(self.c.library), **extra)
        seen, real = [], c.emit
        def emit(kind="progress", message="", done=None, total=None, **x):
            seen.append(dict(x, type=kind))
            return real(kind, message, done, total, **x)
        c.emit = emit
        return c, seen

    def survey(self):
        return library.space_survey(self.context("spaceSurvey", gameId=GID))["games"][0]

    def check_subtracted(self, parts):
        c, seen = self.job("spaceFree", gameId=GID, parts=parts)
        listed, real = [], library._children
        def children(folder, memo=None):
            if memo is None or folder not in memo:
                listed.append(folder)
            return real(folder, memo)
        renamed = []
        move = library._to_trash
        def to_trash(*a):
            renamed.append(len(listed))
            return move(*a)
        with patch.object(library, "_children", children), patch.object(library, "_to_trash", to_trash):
            out = library.space_free(c)
        self.assertEqual(renamed[0], len(listed), "开始删之后又读了目录：" + str(listed[renamed[0]:][:3]))
        saved, fresh = layout.read_sizes(self.c, GID), sizes.measure(self.c, GID, self.c.catalog()["games"])
        self.assertEqual(saved, fresh)
        last = [e for e in seen if e["type"] == "freed"][-1]
        now = {p["id"]: p["bytes"] for p in self.survey()["parts"]}
        shown = {p["id"]: p["bytes"] for p in last["game"]["parts"]}
        for k, b in shown.items():
            self.assertEqual(b, now.get(k, 0), k)
        self.assertEqual({k: v for k, v in last["game"]["combos"].items() if set(k.split("+")) <= set(now)}, self.survey()["combos"])
        self.assertEqual(sum(p["bytes"] for p in out["parts"]), out["freedBytes"])
        self.assertEqual(last["freedBytes"], out["freedBytes"])
        return out, seen

    def test_one_part(self):
        for k in ("ipa", "mac", "legacy", "shaders"):
            with self.subTest(part=k):
                self.check_subtracted([k])

    def test_several_parts_with_shared_blocks(self):
        before = sum(sizes.measure(self.c, GID)["categories"].values())
        out, seen = self.check_subtracted(["mac", "ipa", "legacy"])
        self.assertEqual(before - sum(layout.read_sizes(self.c, GID)["categories"].values()), out["freedBytes"])
        steps = [(e["part"], e["partState"], e["partIndex"], e["partCount"]) for e in seen if e["type"] == "freed"]
        self.assertEqual(steps, [("legacy", "deleting", 0, 3), ("legacy", "done", 1, 3), ("mac", "deleting", 1, 3), ("mac", "done", 2, 3), ("ipa", "deleting", 2, 3), ("ipa", "done", 3, 3)])

    def test_one_part_fails_the_rest_still_count_and_retry_finishes(self):
        c, seen = self.job("spaceFree", gameId=GID, parts=["shaders", "mac", "ipa"])
        real = library._rmtree
        def rmtree(p, *a, **k):
            if p.name.endswith("-mac"):
                (p / "app.bin").unlink()   # 删到一半卡住
                raise PermissionError(1, "Operation not permitted", str(p / "romfs"))
            return real(p, *a, **k)
        with patch.object(library, "_rmtree", rmtree), self.assertRaises(Failure) as e:
            library.space_free(c)
        self.assertIn("romfs", str(e.exception))
        states = {e["part"]: e["partState"] for e in seen if e["type"] == "freed"}
        self.assertEqual(states, dict(shaders="done", mac="failed", ipa="done"))
        self.assertFalse(layout.image_mac(self.c, GID, create=False).exists())   # 不留半份还被当成能玩的
        self.assertEqual(layout.read_sizes(self.c, GID), sizes.measure(self.c, GID, self.c.catalog()["games"]))
        self.assertTrue(library._trash_leftovers(self.c, GID))
        c, seen = self.job("spaceFree", gameId=GID, parts=["mac"])
        out = library.space_free(c)
        self.assertGreaterEqual(out["freedBytes"], 4 * MIB)   # 上次剩的 romfs 也算进来
        self.assertFalse(library._trash_leftovers(self.c, GID))

    def test_overview_reports_each_game_and_starts_from_last_numbers(self):
        c, seen = self.job("storageOverview")
        first = sizes.overview(c)
        ev = [e for e in seen if e["type"] == "storage"]
        self.assertEqual([(e["index"], e["count"]) for e in ev], [(0, 2), (1, 2), (2, 2)])
        self.assertNotIn("usedBytes", ev[0]["last"]["locations"][0])
        self.assertEqual([e["game"] for e in ev[1:]], first["games"])
        c, seen = self.job("storageOverview")
        second = sizes.overview(c)
        last = next(e["last"] for e in seen if e["type"] == "storage")
        self.assertNotIn("games", last)   # 各款直接用游戏清单里的 sizes，不另记一份
        self.assertEqual(last["shared"], first["shared"])
        self.assertEqual(last["locations"][0]["usedBytes"], first["locations"][0]["usedBytes"])
        self.assertEqual(second["games"], first["games"])

    def test_overview_and_game_list_show_the_same_size(self):
        """单款作业收尾（refresh）和总览量出同一个数：两款共用一份克隆 / 硬链接时也一样；位置合计里共用的块只算一次"""
        a, b = layout.image_mac(self.c, GID) / "same.bin", layout.image_mac(self.c, OTHER) / "same.bin"
        write(a, 4 * MIB); b.parent.mkdir(parents=True, exist_ok=True); os.link(a, b)
        alone = {g: sizes.refresh(self.c, g) for g in (GID, OTHER)}
        out = sizes.overview(self.context("storageOverview"))
        for r in out["games"]:
            self.assertEqual(r["sizes"]["categories"], alone[r["gameId"]]["categories"], r["gameId"])
        os.unlink(b)
        again = sizes.overview(self.context("storageOverview"))
        self.assertLess(abs(again["locations"][0]["usedBytes"] - out["locations"][0]["usedBytes"]), 64 * 1024)

    def test_freed_space_leaves_the_saved_overview(self):
        used = sizes.overview(self.context("storageOverview"))["locations"][0]["usedBytes"]
        c, _ = self.job("spaceFree", gameId=GID, parts=["mac", "ipa"])
        freed = library.space_free(c)["freedBytes"]
        c, seen = self.job("storageOverview")
        out = sizes.overview(c)
        last = next(e["last"] for e in seen if e["type"] == "storage")
        self.assertEqual(last["locations"][0]["usedBytes"], used - freed)
        self.assertLess(abs(out["locations"][0]["usedBytes"] - (used - freed)), 64 * 1024)   # 完整重量一遍也是这个数（差的是记录文件自己的块）

    def test_overview_running_while_freeing_keeps_the_new_numbers(self):
        c, seen = self.job("storageOverview")
        real, freed = sizes.measure, []
        def measure(*a, **k):
            out = real(*a, **k)
            if a[1] == GID and not freed:   # 总览量完这款、还没写回，这时释放空间删掉了 Mac 版本
                freed.append(1)
                freed.append(library.space_free(self.context("spaceFree", gameId=GID, library=str(self.c.library), parts=["mac"])))
            return out
        with patch.object(sizes, "measure", measure):
            out = sizes.overview(c)
        fresh = sizes.measure(self.c, GID, self.c.catalog()["games"])
        self.assertEqual(layout.read_sizes(self.c, GID)["categories"], fresh["categories"])
        self.assertEqual(next(g for g in out["games"] if g["gameId"] == GID)["sizes"]["categories"], fresh["categories"])

    @unittest.skipUnless(sys.platform == "darwin", "整批读目录只在 macOS")
    def test_bulk_listing_equals_one_by_one(self):
        d = self.root / "tree"
        for i in range(700):   # 一次系统调用装不下，要分几批
            write(d / "many" / f"很长的文件名 {i:04d} — ファイル.bin", 1 + i % 9000)
        (d / "many" / "empty").touch(); (d / "none").mkdir()
        a = write(d / "a.bin", 3 * MIB); clone(a, d / "sub" / "b.bin"); clone(a, d / "sub" / "c.bin")
        with open(d / "sub" / "c.bin", "r+b") as f:
            f.write(b"x" * MIB)
        os.link(a, d / "sub" / "hard.bin"); os.symlink(a, d / "sub" / "soft.bin")
        self.assertIsNotNone(library._BulkList.get(str(d)), "这块盘整批读不了")
        dev = d.stat().st_dev
        def both():
            return library.disk_bytes([d], dev), library.freeable({"x": [d / "sub"], "y": [d / "a.bin", d / "many"]}), sorted(library._children(str(d / "sub")))
        bulk = both()
        with patch.object(library._BulkList, "get", return_value=None):
            self.assertEqual(both(), bulk)


for name in [n for n in dir(test_free_space.FreeSpace) if n.startswith("test_")]:   # 基类的用例在 test_free_space 跑
    setattr(Live, name, None)

if __name__ == "__main__":
    unittest.main()
