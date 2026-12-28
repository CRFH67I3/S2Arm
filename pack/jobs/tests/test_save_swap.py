# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""起局前自动备份（save_swap.py）：存档位置里放了新存档、宿主要整份换上之前，先把所有玩家现在的存档备份一份。
游戏库是真的（test_saves 的造法），存档位置的摘要期望值按 services SaveFolder.Mark 的写法手算。"""
import hashlib
import json
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import layout  # noqa: E402
import save_swap  # noqa: E402
import saves  # noqa: E402
import tests.test_saves as ts  # noqa: E402
from core import Cancelled  # noqa: E402

SECOND = "aaaaaaaaaaaaaaaabbbbbbbbbbbbbbbb"
SECOND_PROGRESS = "bis/user/save/0000000000000002/0/progress.bin"


def digest(files):
    """SaveFolder.Digest：每个文件一行「相对路径 制表 大小 制表 内容 SHA256 大写」，整段再 SHA256"""
    rows = "".join(f"{n}\t{len(b)}\t{hashlib.sha256(b).hexdigest().upper()}\n" for n, b in sorted(files.items()))
    return hashlib.sha256(rows.encode()).hexdigest().upper()


class SaveSwap(unittest.TestCase):
    setUp = ts.SaveTests.setUp
    context = ts.SaveTests.context
    put = ts.SaveTests.put

    def folder(self, files, name="SaveData"):
        d = self.root.parent / name
        for n, b in files.items():
            (d / n).parent.mkdir(parents=True, exist_ok=True)
            (d / n).write_bytes(b)
        return d

    def two_players(self):
        self.put(SECOND_PROGRESS, b"second-one")
        self.put("bis/user/save/0000000000000002/ExtraData0", b"extra-data")
        self.put(saves.SAVE_INDEX, ts.synthetic_index([(1, ts.GID, 1, ts.USER), (2, ts.GID, 1, SECOND)]))

    def run_guard(self, **request):
        c = self.context(operation="launch", **request)
        env = dict(S2A_SAVE_FOLDER=str(self.root.parent / "SaveData"), S2A_RYU_DATA=str(self.root))
        players = saves.requested_local_players(c.r)
        if players:
            env["S2A_LOCAL_PLAYERS"] = json.dumps(players)
        player = saves.requested_player(c.r)
        if player:
            env["S2A_PLAYER_USER"] = player["user"]
            env["S2A_SAVE_FOLDER"] = str(self.root.parent / player["folder"])
        save_swap.guard(c, self.game, env)
        return env

    def backups(self):
        return sorted((self.root.parent / "save-backups/auto").glob("*.s2asave"), key=lambda p: p.stat().st_mtime_ns)

    def test_mark_matches_the_host(self):
        self.assertEqual(save_swap.mark(self.root.parent / "没有"), "")
        plain = {"slot 1/甲.bin": b"abc", "z.bin": b""}
        d = self.folder(plain | {".hidden": b"x", "sub/.DS_Store": b"x", "old.s2asave": b"x", "Thumbs.db": b"x"})
        self.assertEqual(save_swap.mark(d), digest(plain))
        fixed = {"save/a.bin": b"1", "save_device/b.bin": b"2", "user": ts.USER.encode()}
        d = self.folder(fixed | {"readme.txt": b"beside"}, "SaveData-甲")   # 固定结构只看三样，旁边多出来的不算
        self.assertEqual(save_swap.mark(d), digest(fixed))

    def test_new_save_is_backed_up_first_and_restores_every_player(self):
        self.two_players()
        self.folder({"progress.bin": b"dropped-in"})
        env = self.run_guard()
        self.assertIn("S2A_SAVE_FOLDER", env)
        [kept] = self.backups()
        self.put(ts.PROGRESS, b"swapped"); self.put(SECOND_PROGRESS, b"second-later")   # 换上之后两位都变了
        c = self.context(operation="saveInspect", path=str(kept))
        preview = saves.inspect(c)
        self.assertTrue(preview["allPlayers"])
        saves.restore(self.context(operation="saveRestore", path=str(kept), **preview))
        self.assertEqual((self.root / ts.PROGRESS).read_bytes(), b"checkpoint-one")
        self.assertEqual((self.root / SECOND_PROGRESS).read_bytes(), b"second-one")
        self.assertEqual(self.backups(), [kept], "恢复的不能把这份动了")

    def test_unchanged_empty_or_no_old_save_makes_none(self):
        self.run_guard()                                  # 没有这个文件夹
        d = self.folder({"progress.bin": b"same"})
        (self.root / "savedata-state.txt").write_text(save_swap.mark(d) + "\n")
        self.run_guard()                                  # 和上次一样
        self.assertEqual(self.backups(), [])
        self.folder({"progress.bin": b"new"})
        layout.remove_tree(self.root / "bis")             # 还没有存档：没东西可备份，照常换上
        self.assertIn("S2A_SAVE_FOLDER", self.run_guard())
        self.assertEqual(self.backups(), [])
        self.assertFalse((self.root / save_swap.FAILED).exists())

    def test_only_second_player_swapped(self):
        self.two_players()
        first = self.folder({"progress.bin": b"same"})
        (self.root / "savedata-state.txt").write_text(save_swap.mark(first))
        self.folder({"progress.bin": b"new"}, "SaveData-B")
        players = [dict(user="first", name="A", folder="SaveData"), dict(user=SECOND, name="B", folder="SaveData-B")]
        self.run_guard(player=players[0], localPlayers=players)
        self.assertEqual(len(self.backups()), 1)
        (self.root / f"savedata-state-{SECOND}.txt").write_text(save_swap.mark(self.root.parent / "SaveData-B"))
        self.run_guard(player=players[0], localPlayers=players)
        self.assertEqual(len(self.backups()), 1, "都记过了：不再备份")

    def test_backup_failure_keeps_current_save_and_dropped_files(self):
        self.two_players()
        d = self.folder({"progress.bin": b"new", "user": ts.USER.encode()})
        players = [dict(user="first", name="A", folder="SaveData"), dict(user=SECOND, name="B", folder="SaveData-B")]
        for error in (OSError("disk"), ValueError("changed")):
            with self.subTest(error=error), patch.object(saves, "write_archive", side_effect=error):
                env = self.run_guard(player=players[0], localPlayers=players)
            self.assertNotIn("S2A_SAVE_FOLDER", env, "不给宿主这个位置：这次不换，也不写回")
            self.assertEqual(env["S2A_PLAYER_USER"], ts.USER, "存档位置里记的用户号照样认，不会变成新玩家")
            self.assertEqual([p["user"] for p in json.loads(env["S2A_LOCAL_PLAYERS"])], [ts.USER, SECOND])
            self.assertEqual((d / "progress.bin").read_bytes(), b"new")
            self.assertEqual((self.root / ts.PROGRESS).read_bytes(), b"checkpoint-one")
            self.assertTrue((self.root / save_swap.FAILED).exists())
        self.assertNotIn("save_", self.events.getvalue(), "起局照常，不报红")
        self.assertIn("S2A_SAVE_FOLDER", self.run_guard())   # 下次再试：成了就把原因清掉
        self.assertFalse((self.root / save_swap.FAILED).exists())
        self.assertEqual(len(self.backups()), 1)

    def test_failure_keeps_the_user_the_save_belongs_to(self):
        """放进来的存档没记用户号、当前存档只属于一个别的用户：不能退回缺省用户（会读成新存档）"""
        self.put(saves.SAVE_INDEX, ts.synthetic_index([(1, ts.GID, 1, SECOND)]))
        self.folder({"progress.bin": b"new"})
        with patch.object(saves, "write_archive", side_effect=OSError("disk")):
            env = self.run_guard(player=dict(user="first", name="A", folder="SaveData"))
        self.assertEqual(env["S2A_PLAYER_USER"], SECOND)

    def test_cancel_stops_launch_and_leaves_nothing_half_written(self):
        self.folder({"progress.bin": b"new"})
        c = self.context(operation="launch")
        real = saves.file_chunks

        def stop_midway(ctx, path):
            for chunk in real(ctx, path):
                c.cancelled = True
                yield chunk
        env = dict(S2A_SAVE_FOLDER=str(self.root.parent / "SaveData"))
        with patch.object(saves, "file_chunks", stop_midway), self.assertRaises(Cancelled):
            save_swap.guard(c, self.game, env)
        self.assertEqual([p for p in (self.root.parent / "save-backups").rglob("*") if p.is_file()], [])
        self.assertEqual((self.root / ts.PROGRESS).read_bytes(), b"checkpoint-one")

    def test_unrecognised_save_does_not_push_out_older_backups(self):
        """认不出的一直放在那里：每次起局都会备份（下次可能认得出），但只替换上一份，不把以前换上前的挤掉"""
        self.folder({"progress.bin": b"first"}); self.run_guard()
        [first] = self.backups()
        d = self.folder({"progress.bin": b"strange"})
        for i in range(3):
            self.put(ts.PROGRESS, b"played-%d" % i)
            self.run_guard()
            (self.root / "savedata-problem.txt").write_text("认不出")   # 宿主没换上
        self.assertEqual(len(self.backups()), 2)
        self.assertEqual(self.backups()[0], first)
        with saves.open_archive(self.context(), self.backups()[1]) as (z, _):
            self.assertEqual(z.read("payload/" + ts.PROGRESS), b"played-2")
        self.assertEqual((d / "progress.bin").read_bytes(), b"strange")

    def test_keeps_ten_and_only_removes_its_own(self):
        auto = self.root.parent / "save-backups/auto"; auto.mkdir(parents=True)
        (auto / "我的.s2asave").write_bytes(b"mine")
        for i in range(12):
            self.folder({"progress.bin": b"%d" % i})
            self.put(ts.PROGRESS, b"played-%d" % i)
            self.run_guard()
        self.assertTrue((auto / "我的.s2asave").exists())
        self.assertEqual(len(self.backups()), save_swap.KEEP + 1)

    def test_status_does_not_take_it_for_an_unfinished_restore(self):
        self.folder({"progress.bin": b"new"}); self.run_guard()
        s = saves.status(self.context(operation="saveStatus"))
        self.assertEqual((s["recovered"], s["previousBackup"], s["recoveryFailed"]), (False, "", ""))


if __name__ == "__main__":
    unittest.main()
