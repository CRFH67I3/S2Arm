# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""存档在这台 Mac 和设备之间恢复（save_shelf.py、install.restore_phone_save）：格式互转、索引和用户资料整组换、失败放回去、断开后重试。
Mac 这边是真的游戏库（test_saves 的造法），设备是一份假的文件系统。没有真机。"""
import json
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import install  # noqa: E402
import layout  # noqa: E402
import save_shelf  # noqa: E402
import saves  # noqa: E402
import tests.test_saves as ts  # noqa: E402
from core import Failure  # noqa: E402

GID = ts.GID
OTHER = "aaaaaaaaaaaaaaaabbbbbbbbbbbbbbbb"
BASE = install.game_docs(GID) + "/"
SAVE, INDEX, PROFILE = BASE + install.SAVE_REL, BASE + install.SAVE_INDEX_REL + "/8000000000000000/0/imkvdb.arc", BASE + install.SAVE_PROFILE_REL


def profile(user):
    return json.dumps(dict(last_opened=user, profiles=[dict(user_id=user, name="Phone")])).encode()


class Client:
    def __init__(self, phone):
        self.fs, self.phone = phone.fs, phone

    def get(self, rel, to):
        if rel not in self.fs:
            return False
        Path(to).parent.mkdir(parents=True, exist_ok=True); Path(to).write_bytes(self.fs[rel]); return True

    def ls(self, rel):
        return [k[len(rel) + 1:].split("/")[0] for k in self.fs if k.startswith(rel + "/")]

    def get_tree(self, rel, to):
        for k in [k for k in self.fs if k.startswith(rel + "/")]:
            self.get(k, Path(to) / k[len(rel) + 1:])
        return True, ""

    def put(self, src, rel):
        self.phone.before_put(rel)
        self.fs[rel] = Path(src).read_bytes()

    def rm(self, rel):
        self.phone.before_put(rel)
        for k in [k for k in self.fs if k == rel or k.startswith(rel + "/")]:
            del self.fs[k]
        return True, ""


class Phone:
    """设备上这款的文件 = fs（容器里的相对路径 → 字节）"""
    def __init__(self, c, key="PHONE-1", user=OTHER, sid=7):
        self.c, self.key, self.bid, self.fs, self.n, self.info = c, key, "io.s2arm", {}, 0, {"deviceName": "示例 iPhone"}
        self.before_put = lambda rel: None
        if user:
            self.fs.update({f"{SAVE}/{sid:016x}/0/progress.bin": b"phone-one", f"{SAVE}/{sid:016x}/ExtraData0": b"x",
                            INDEX: ts.synthetic_index([(sid, GID, 1, user)]), PROFILE: profile(user)})

    def backup(self, g):
        mine = {k[len(SAVE) + 1:]: v for k, v in self.fs.items() if k.startswith(SAVE + "/")}
        if not mine:
            return None
        self.n += 1
        dest = layout.path(self.c, g, "save_backup", f"20261228-{self.key[-1]}{self.n:05d}")
        for rel, data in mine.items():
            (dest / rel).parent.mkdir(parents=True, exist_ok=True); (dest / rel).write_bytes(data)
        return dest

    def app_running(self):
        return False

    def client(self, w):
        return Client(self)


class Across(unittest.TestCase):
    context = ts.SaveTests.context
    put = ts.SaveTests.put

    def setUp(self):
        ts.SaveTests.setUp(self)
        for p in (patch.object(install, "trace", lambda *a, **k: None), patch.object(install, "UNLOCK_WAIT_S", .02), patch.object(install, "UNLOCK_POLL_S", 0),
                  patch.object(install, "online_devices", lambda c: {"PHONE-1", "PHONE-2"}), patch.object(install, "phone_locked", lambda c, ph: False)):
            p.start(); self.addCleanup(p.stop)
        self.phone = Phone(self.context())

    def mac_backup(self):
        return saves.backup(self.context(operation="saveBackup"))["backup"]

    def pull(self, ph=None):
        with patch.object(install, "push_phone", lambda c: ph or self.phone):
            return install.backup_phone_save(self.context(operation="phoneSaveBackup"))

    def send(self, ph=None, **source):
        with patch.object(install, "push_phone", lambda c: ph or self.phone):
            return install.restore_phone_save(self.context(operation="phoneSaveRestore", **source))

    def bring(self, ident):
        c = self.context(operation="saveInspect", phoneBackup=ident)
        seen = saves.inspect(c)
        return seen, saves.restore(self.context(operation="saveRestore", phoneBackup=ident, **seen))

    def rows(self):
        return install.phone_saves(self.context(operation="phoneSaves"))["games"][0]["backups"]

    def test_mac_to_phone_changes_the_whole_set(self):
        r = self.send(macBackup=self.mac_backup())
        self.assertTrue(r["indexed"])
        self.assertEqual({k: v for k, v in self.phone.fs.items() if k.startswith(SAVE)},
                         {f"{SAVE}/0000000000000001/0/progress.bin": b"checkpoint-one", f"{SAVE}/0000000000000001/ExtraData0": b"extra-data"})
        self.assertEqual(self.phone.fs[INDEX], (self.root / saves.SAVE_INDEX).read_bytes())
        self.assertEqual(json.loads(self.phone.fs[PROFILE])["last_opened"], ts.USER)
        [row] = self.rows()
        self.assertEqual((row["id"], row["before"], row["indexed"], row["version"]), (r["safetyBackup"], True, True, 1))

    def test_undo_puts_the_phones_own_index_back(self):
        was = dict(self.phone.fs)
        r = self.send(current=True)
        self.assertNotEqual(self.phone.fs, was)
        self.send(backup=r["safetyBackup"])
        self.assertEqual(self.phone.fs, was, "同一台自己的备份，索引不一样时也整组换")

    def test_phone_to_mac_and_back(self):
        ident = self.pull()["backup"]
        seen, done = self.bring(ident)
        self.assertTrue(done["committed"]); self.assertTrue(done["backup"].endswith("before-restore.s2asave"))
        self.assertEqual((self.root / "bis/user/save/0000000000000007/0/progress.bin").read_bytes(), b"phone-one")
        self.assertFalse((self.root / ts.PROGRESS).exists())
        self.assertEqual(json.loads((self.root / saves.PROFILE).read_text())["last_opened"], OTHER)
        self.assertEqual(self.root.joinpath("system/prod.keys").read_bytes(), b"test-only-not-a-real-key")
        self.assertLess(abs(saves.datetime.datetime.fromisoformat(seen["manifest"]["createdAt"]).timestamp() - self.rows()[0]["at"]), 1)
        box = self.root.parent / "save-backups"
        path = str(box / done["backup"])
        saves.restore(self.context(operation="saveRestore", path=path, **saves.inspect(self.context(operation="saveInspect", path=path))))
        self.assertEqual((self.root / ts.PROGRESS).read_bytes(), b"checkpoint-one")

    def test_every_player_goes_along_even_with_an_empty_save(self):
        self.phone.fs[INDEX] = ts.synthetic_index([(7, GID, 1, OTHER), (8, GID, 1, ts.USER), (9, GID, 1, "c" * 32)])
        self.phone.fs[f"{SAVE}/{8:016x}/0/progress.bin"] = b"second"
        self.phone.fs[f"{SAVE}/{5:016x}/0/lost.bin"] = b"not indexed"
        seen, _ = self.bring(self.pull()["backup"])
        self.assertEqual(len(seen["manifest"]["users"]["ids"]), 3)
        self.assertEqual((self.root / "bis/user/save/0000000000000008/0/progress.bin").read_bytes(), b"second")
        self.assertFalse((self.root / "bis/user/save/0000000000000005").exists())

    def test_backup_without_index_only_goes_back_to_its_own_phone(self):
        del self.phone.fs[PROFILE]
        ident = self.pull()["backup"]
        self.assertFalse(self.rows()[0]["indexed"])
        with self.assertRaises(Failure) as e:
            self.bring(ident)
        self.assertEqual(e.exception.code, "save_no_index")
        self.assertEqual((self.root / ts.PROGRESS).read_bytes(), b"checkpoint-one")
        other = Phone(self.context(), "PHONE-2"); was = dict(other.fs)
        with self.assertRaises(Failure) as e:
            self.send(other, backup=ident)
        self.assertEqual((e.exception.code, other.fs), ("save_no_index", was))
        self.send(backup=ident)

    # ---- 一台设备上装着两个 S2Arm：备份、恢复都对着选用的那个 ----
    A, B = "io.s2arm.games.team1", "io.s2arm.games.team1.TEAMALT"

    def two(self, chosen=None):
        """同一台设备上的两个 S2Arm，各有各的文件；installed_s2arm_on 照实列两个，归属判断走真的"""
        c = self.context()
        layout.save_device(c, "PHONE-1", dict(shellId="S1", bundleId=self.A, games={GID: {}}, **(dict(chosenBundleId=chosen) if chosen else {})))
        one, two = Phone(c), Phone(c, user="d" * 32, sid=9)
        one.bid, two.bid, two.n = self.A, self.B, 50   # 替身按次序起目录名，两个错开
        two.fs[f"{SAVE}/{9:016x}/0/progress.bin"] = b"phone-two"
        rows = [dict(bundleId=b, team="T", version="1") for b in (self.A, self.B)]
        def external(c, bid, dev, udid):
            self.assertEqual(bid, self.B); return two
        for p in (patch.object(install, "host_platform", lambda: "mac"), patch.object(install, "phone", lambda c: dict(id="DEV")), patch.object(install, "row_kind", lambda d: "iPhone"),
                  patch.object(install, "udid_of", lambda c, i: "PHONE-1"), patch.object(install, "installed_s2arm_on", lambda c, u, rec=None: rows),
                  patch.object(install, "phone_identity_meta", lambda *a: None), patch.object(install, "mac_phone", lambda c, **k: one), patch.object(install, "ExternalPhone", external)):
            p.start(); self.addCleanup(p.stop)
        return one, two

    def choose(self, bid):
        c = self.context(); layout.save_device(c, "PHONE-1", dict(layout.load_device(c, "PHONE-1"), chosenBundleId=bid))

    def job(self, fn, **r):
        return fn(self.context(operation="x", device="PHONE-1", **r))

    def test_backup_and_restore_follow_the_app_in_use(self):
        one, two = self.two(self.B); was = dict(one.fs)
        ident = self.job(install.backup_phone_save)["backup"]
        self.assertEqual((self.rows()[0]["id"], self.rows()[0]["bundleId"]), (ident, self.B))
        self.job(install.restore_phone_save, macBackup=self.mac_backup())
        self.assertEqual(two.fs[f"{SAVE}/{1:016x}/0/progress.bin"], b"checkpoint-one")
        self.assertEqual(one.fs, was, "没选用的那个一个字节都不动")
        self.job(install.restore_phone_save, backup=ident)
        self.assertEqual(two.fs[f"{SAVE}/{9:016x}/0/progress.bin"], b"phone-two")

    def test_nothing_happens_until_one_is_chosen(self):
        one, two = self.two(); was = dict(one.fs), dict(two.fs)
        for fn, r in ((install.backup_phone_save, {}), (install.restore_phone_save, dict(current=True))):
            with self.assertRaises(Failure) as e:
                self.job(fn, **r)
            self.assertEqual(e.exception.code, "phone_app_choice_required")
            self.assertEqual([x["bundleId"] for x in e.exception.facts["candidates"]], [self.A, self.B])
        self.assertEqual((one.fs, two.fs), was); self.assertEqual(self.rows(), [])

    def test_backup_from_the_other_app_replaces_the_whole_set(self):
        one, two = self.two(self.A)
        ident = self.job(install.backup_phone_save)["backup"]
        self.choose(self.B)
        r = self.job(install.restore_phone_save, backup=ident)
        self.assertTrue(r["indexed"]); self.assertEqual(two.fs[INDEX], one.fs[INDEX]); self.assertEqual(two.fs[PROFILE], one.fs[PROFILE])
        self.assertNotIn(f"{SAVE}/{9:016x}/0/progress.bin", two.fs)
        self.assertEqual({x["id"]: x["bundleId"] for x in self.rows()}[r["safetyBackup"]], self.B, "恢复前留的是目标那个 S2Arm 的")

    def test_backup_without_index_stays_with_its_own_app(self):
        one, two = self.two(self.A); del one.fs[PROFILE]
        ident = self.job(install.backup_phone_save)["backup"]
        self.choose(self.B); was = dict(two.fs)
        with self.assertRaises(Failure) as e:
            self.job(install.restore_phone_save, backup=ident)
        self.assertEqual((e.exception.code, two.fs), ("save_no_index", was))
        self.choose(self.A); self.job(install.restore_phone_save, backup=ident)

    def test_retry_after_switching_apps_keeps_a_new_safety_backup(self):
        one, two = self.two(self.A)
        first = self.job(install.restore_phone_save, current=True)["safetyBackup"]
        self.choose(self.B)
        again = self.job(install.restore_phone_save, current=True, kept=first)["safetyBackup"]
        self.assertNotEqual(again, first); self.assertEqual({x["id"]: x["bundleId"] for x in self.rows()}[again], self.B)

    def test_remembered_choice_when_apps_cannot_be_listed(self):
        one, two = self.two(self.B)
        two.bid = None
        with patch.object(install, "installed_s2arm_on", lambda *a: None):
            self.assertEqual(install.save_phone(self.context(device="PHONE-1"), GID).bid, self.B)

    def test_livecontainer_is_refused_not_redirected(self):
        import livecontainer
        self.two(self.A)
        with patch.object(livecontainer, "selected", lambda c: dict(id="lc:1")), patch.object(install, "push_phone", side_effect=AssertionError("不该换成另一个")), self.assertRaises(Failure) as e:
            self.job(install.backup_phone_save)
        self.assertIn("LiveContainer", str(e.exception))

    def test_nothing_is_replaced_when_it_could_not_be_put_back(self):
        del self.phone.fs[PROFILE]; was = dict(self.phone.fs)
        with self.assertRaises(Failure) as e:
            self.send(current=True)
        self.assertIn("没有恢复", str(e.exception)); self.assertEqual(self.phone.fs, was)

    def test_failure_at_any_file_puts_the_original_back(self):
        backup = self.mac_backup()
        for bad in range(6):
            for fresh in (False, True):
                with self.subTest(bad=bad, fresh=fresh):
                    ph = Phone(self.context(), user=None if fresh else OTHER); was, n = dict(ph.fs), [0]

                    def once(rel):
                        n[0] += 1
                        if n[0] == bad + 1:
                            raise OSError("写不进")
                    ph.before_put = once
                    if fresh and bad > 3:
                        continue
                    with self.assertRaises(Failure) as e:
                        self.send(ph, macBackup=backup)
                    self.assertEqual((e.exception.code, ph.fs), ("save_restore_undone", was))

    def test_says_so_when_it_could_not_put_it_back(self):
        n = [0]

        def always(rel):
            n[0] += 1
            if n[0] > 1:
                raise OSError("写不进")
        self.phone.before_put = always
        with self.assertRaises(Failure) as e:
            self.send(current=True)
        self.assertEqual(e.exception.code, "save_restore_half")

    def test_disconnected_then_retry_does_not_back_up_the_half_written_save(self):
        import sys
        sys.path.insert(0, str(Path(install.__file__).resolve().parents[2] / "tools"))
        import push_pack
        was, n, said = dict(self.phone.fs), [0], []

        def gone(rel):
            n[0] += 1
            if n[0] > 2:
                raise push_pack.Fail("断了")
        self.phone.before_put = gone
        backup = self.mac_backup()
        with patch.object(install, "online_devices", lambda c: {"PHONE-9"}), patch.object(saves.Context if hasattr(saves, "Context") else ts.Context, "emit", lambda s, k="progress", m="", **x: said.append(x)), self.assertRaises(Failure) as e:
            self.send(macBackup=backup)
        self.assertEqual(e.exception.code, "device_disconnected")
        kept = next(x["safetyBackup"] for x in said if "safetyBackup" in x)
        self.phone.before_put = lambda rel: None
        r = self.send(macBackup=backup, kept=kept)
        self.assertEqual((r["safetyBackup"], [x["id"] for x in self.rows()]), (kept, [kept]))
        self.send(backup=kept)
        self.assertEqual(self.phone.fs, was)

    def test_other_tools_save_goes_into_the_phones_own(self):
        d = self.directory / "raw"; d.mkdir(); (d / "progress.bin").write_bytes(b"from-tool")
        with patch.object(saves.save_formats, "extracted", saves.save_formats.extracted):
            self.send(path=str(d))
        self.assertEqual(self.phone.fs[f"{SAVE}/{7:016x}/0/progress.bin"], b"from-tool")
        self.assertEqual(json.loads(self.phone.fs[PROFILE])["last_opened"], OTHER, "只换这位玩家的，用户不变")

    def test_another_games_file_changes_nothing(self):
        path = self.directory / "x.s2asave"
        saves.write_archive(self.context(), self.game | dict(id="0100000000001111"), self.root, path)
        was = dict(self.phone.fs)
        with self.assertRaises(Failure) as e:
            self.send(path=str(path))
        self.assertEqual((e.exception.code, self.phone.fs), ("save_wrong_game", was))

    def test_same_content_moves_the_time_of_any_backup(self):
        first = self.pull()["backup"]
        rel = f"{SAVE}/{7:016x}/0/progress.bin"
        self.phone.fs[rel] = b"two"; second = self.pull()["backup"]
        self.phone.fs[rel] = b"phone-one"
        self.assertEqual(self.pull(), dict(gameId=GID, backup=first, added=False))
        self.assertEqual([r["id"] for r in self.rows()], [first, second])

    def test_delete_phone_backups(self):
        rel = f"{SAVE}/{7:016x}/0/progress.bin"; ids = []
        for i in range(3):
            self.phone.fs[rel] = b"%d" % i; ids.append(self.pull()["backup"])
        r = save_shelf.delete(self.context(operation="saveDelete", phoneBackups=[*ids[:2], "../saves", ".", "tv/x"]))
        self.assertEqual((r["phoneDeleted"], r["failed"]), (ids[:2], ["../saves", ".", "tv/x"]))
        self.assertEqual([x["id"] for x in self.rows()], [ids[2]])
        self.assertEqual(self.phone.fs[rel], b"2"); self.assertTrue((self.root / ts.PROGRESS).is_file())

    def test_oldest_backup_survives_its_own_restore(self):
        rel = f"{SAVE}/{7:016x}/0/progress.bin"; ids = []
        for i in range(install.PHONE_SAVE_KEEP):
            self.phone.fs[rel] = b"%d" % i; ids.append(self.pull()["backup"])
        self.phone.fs[rel] = b"now"
        self.send(backup=ids[0])
        self.assertEqual(self.phone.fs[rel], b"0")
        self.assertIn(ids[0], [r["id"] for r in self.rows()])


if __name__ == "__main__":
    unittest.main()
