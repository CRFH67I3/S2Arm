# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""0.6.0 通用壳：手机存档在电脑上的备份（pack/jobs/install.py snapshot_phone_saves / phone_saves / restore_phone_save）。
游戏库是真的（library.setup + layout），手机是替身：backup(g) 把「手机上的存档」原样拉进 games/<号>/save_backup/<名>/（同真 ph.backup 的落点），
client(w) 记下写回 / 删除；期望按写进去的内容手写。"""
import json
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import install  # noqa: E402
import layout  # noqa: E402
import program_pack  # noqa: E402
import tests.test_jobs as tj  # noqa: E402
from core import Failure  # noqa: E402

G = "0100000000010000"


class FakeClient:
    def __init__(self):
        self.ops = []

    def put(self, src, rel):
        self.ops.append(("put", rel, Path(src).read_bytes()))

    def rm(self, rel):
        self.ops.append(("rm", rel)); return True, ""


class FakePhone:
    """手机上这款的存档 = self.saves（相对路径 → 字节）；每次 backup 拉成一个新目录（名字按次序，同真的按时刻）"""
    def __init__(self, c, key="PHONE-1"):
        self.c, self.key, self.bid, self.saves, self.n, self.fail, self.running = c, key, None, {}, 0, None, False
        self.cl = FakeClient()

    def backup(self, g):
        if self.fail:
            raise Failure(self.fail, code="save_backup_failed")
        if not self.saves:
            return None
        self.n += 1
        dest = layout.path(self.c, g, "save_backup", f"20261117-{self.key[-1]}{self.n:05d}")
        for rel, data in self.saves.items():
            (dest / rel).parent.mkdir(parents=True, exist_ok=True); (dest / rel).write_bytes(data)
        return dest

    def app_running(self):
        return self.running

    def client(self, w):
        return self.cl


class PhoneSaves(unittest.TestCase):
    setUp = tj.JobsTests.setUp; tearDown = tj.JobsTests.tearDown

    def bk(self):
        return layout.path(self.c, G, "save_backup", create=False)

    def snap(self, ph, on=True):
        with patch.object(install, "trace", lambda *a, **k: None):
            return install.snapshot_phone_saves(self.c, ph, [G])

    def marked(self):
        return sorted(d.name for d in self.bk().iterdir() if (d / install.PHONE_SAVE_MARK).is_file())

    def test_new_same_changed(self):
        ph = FakePhone(self.c); ph.saves = {"0000000000000001/0/save.dat": b"v1"}
        first = self.snap(ph)[G]
        m = json.loads((self.bk() / first / install.PHONE_SAVE_MARK).read_text())
        self.assertEqual((m["device"], m["files"], m["bytes"]), ("PHONE-1", 1, 2))
        self.assertEqual(self.snap(ph)[G], first, "内容没变：不新建，给上一份")
        self.assertEqual(self.marked(), [first])
        ph.saves["0000000000000001/0/save.dat"] = b"v2"
        second = self.snap(ph)[G]
        self.assertNotEqual(second, first)
        self.assertEqual(self.marked(), [first, second])

    def test_keep_ten_per_phone_and_legacy_untouched(self):
        old = layout.path(self.c, G, "save_backup", "20261001-120000"); old.mkdir(parents=True); (old / "x.dat").write_bytes(b"old")
        ph = FakePhone(self.c)
        for i in range(12):
            ph.saves = {"a.dat": f"v{i}".encode()}
            self.snap(ph)
        self.assertEqual(len(self.marked()), install.PHONE_SAVE_KEEP)
        self.assertTrue((old / "x.dat").is_file(), "没有记号的旧备份（覆盖装前拉的）一份不删")
        kept = [json.loads((self.bk() / d / install.PHONE_SAVE_MARK).read_text())["digest"] for d in self.marked()]
        self.assertEqual(len(set(kept)), 10)
        self.assertEqual((self.bk() / self.marked()[-1] / "a.dat").read_bytes(), b"v11", "留的是最近 10 份")

    def test_dedupe_is_per_phone(self):
        a, b = FakePhone(self.c, "PHONE-1"), FakePhone(self.c, "PHONE-2")
        a.saves = b.saves = {"a.dat": b"same"}
        ra, rb = self.snap(a)[G], self.snap(b)[G]
        self.assertNotEqual(ra, rb, "另一台手机同内容也各留一份（按台按款）")

    def test_failure_does_not_block(self):
        ph = FakePhone(self.c); ph.saves = {"a.dat": b"v"}; ph.fail = "锁屏"
        self.assertEqual(self.snap(ph), {})

    def test_list_marked_and_legacy(self):
        old = layout.path(self.c, G, "save_backup", "20261001-120000"); old.mkdir(parents=True); (old / "x.dat").write_bytes(b"old")
        ph = FakePhone(self.c); ph.saves = {"a.dat": b"v1"}
        new = self.snap(ph)[G]
        self.c.catalog = lambda: {"games": [{"id": G, "name": "甲"}]}
        rows = install.phone_saves(self.c)["games"][0]["backups"]
        self.assertEqual([(r["id"], r["device"], r["legacy"], r["files"], r["bytes"]) for r in rows],
                         [(new, "PHONE-1", False, 1, 2), ("20261001-120000", None, True, 1, 3)])

    def restore(self, ph, name):
        self.c.r.update(gameId=G, backup=name)
        with patch.object(install, "push_phone", lambda c: ph), \
                patch.object(install, "trace", lambda *a, **k: None):
            return install.restore_phone_save(self.c)

    def test_player_backup(self):
        """玩家点「备份」：留一份带记号的；没变给上一份；手机上没有存档给空串；拉不回照实报、不留半份"""
        ph = FakePhone(self.c); ph.bid = "x.s2arm"; ph.info = {"deviceName": "示例 iPhone"}
        self.c.r = dict(self.c.r, gameId=G)
        self.c.catalog = lambda: {"games": [{"id": G, "name": "甲"}]}
        run = lambda: install.backup_phone_save(self.c)
        # 这台还连着（拉不回不是断开）：钉住在线设备，不读本机真连着的设备——机器上插着别的手机时会判成断开
        with patch.object(install, "push_phone", lambda c: ph), patch.object(install, "online_devices", lambda c: {ph.key}):
            self.assertEqual(run()["backup"], "")
            ph.saves = {"a.dat": b"v1"}
            first = run()["backup"]
            self.assertEqual(run()["backup"], first, "内容没变：给上一份")
            row = install.phone_saves(self.c)["games"][0]["backups"]
            self.assertEqual([(r["id"], r["deviceName"], r["bytes"]) for r in row], [(first, "示例 iPhone", 2)])
            ph.fail = "拉不回"
            with self.assertRaises(Failure) as e:
                run()
        self.assertEqual(e.exception.code, "job_failed")
        self.assertIn("没能备份", str(e.exception))
        self.assertEqual(self.marked(), [first])

    def test_index_kept_and_put_back_after_reinstall(self):
        """删掉再装回来，手机上没有存档索引：备份里带着的放回去；手机上有就不动；都没有就照实说（indexed = False）"""
        phone = {}
        base = install.game_docs(G) + "/"

        class Client(FakeClient):
            def get(self, rel, to):
                if rel not in phone:
                    return False
                Path(to).parent.mkdir(parents=True, exist_ok=True); Path(to).write_bytes(phone[rel]); return True

            def ls(self, rel):
                return [k for k in phone if k.startswith(rel + "/")]

            def get_tree(self, rel, to):
                for k in self.ls(rel):
                    self.get(k, Path(to) / k[len(rel) + 1:])
                return True, ""

            def put(self, src, rel):
                phone[rel] = Path(src).read_bytes()

        ph = FakePhone(self.c); ph.cl = Client(); ph.saves = {"a.dat": b"v1"}
        bare = self.snap(ph)[G]   # 推游戏时留的，没带索引
        index, profile = base + install.SAVE_INDEX_REL + "/8000/0/x", base + install.SAVE_PROFILE_REL
        phone.update({index: b"idx", profile: b"{}"})
        with patch.object(install, "trace", lambda *a, **k: None):
            name = install.backup_with_index(self.c, ph, G).name
        self.assertEqual(name, bare, "存档没变：还是上一份，索引补进去")
        phone.clear()
        r = self.restore(ph, name)
        self.assertEqual((r["indexed"], r["files"]), (True, 1))
        self.assertEqual((phone[index], phone[profile]), (b"idx", b"{}"))
        self.assertEqual(phone[f"{base}{install.SAVE_REL}/a.dat"], b"v1")
        self.assertFalse([k for k in phone if install.PHONE_SAVE_INDEX in k], "索引不当成存档写进去")
        phone[index] = b"mine"
        self.restore(ph, name)
        self.assertEqual(phone[index], b"mine", "手机上已有的不动")
        phone.clear(); install.shutil.rmtree(self.bk() / name / install.PHONE_SAVE_INDEX)
        self.assertFalse(self.restore(ph, name)["indexed"])

    def test_restore_writes_backup_and_removes_extra(self):
        ph = FakePhone(self.c); ph.saves = {"a.dat": b"old-a", "b.dat": b"old-b"}
        target = self.snap(ph)[G]
        ph.saves = {"a.dat": b"new-a", "c.dat": b"new-c"}   # 之后手机上又玩过：a 变了、b 没了、多出 c
        r = self.restore(ph, target)
        self.assertEqual(r["restored"], target)
        self.assertNotEqual(r["safetyBackup"], target, "还原前先把手机现在的存档留了一份")
        base = f"{install.game_docs(G)}/{install.SAVE_REL}"
        self.assertEqual(sorted(op[:2] for op in ph.cl.ops if op[0] == "put"), [("put", f"{base}/a.dat"), ("put", f"{base}/b.dat")])
        self.assertEqual([op for op in ph.cl.ops if op[0] == "rm"], [("rm", f"{base}/c.dat")])
        self.assertEqual({op[1]: op[2] for op in ph.cl.ops if op[0] == "put"}[f"{base}/a.dat"], b"old-a")

    def test_restore_refuses_when_running_or_bad_name(self):
        ph = FakePhone(self.c); ph.saves = {"a.dat": b"v"}
        name = self.snap(ph)[G]
        ph.running = True
        with self.assertRaises(Failure) as e:
            self.restore(ph, name)
        self.assertEqual(e.exception.code, "phone_app_running")
        self.assertEqual(ph.cl.ops, [])
        ph.running = False
        for bad in ("../x", "", ".hidden", "不存在"):
            with self.assertRaises(Failure) as e:
                self.restore(ph, bad)
            self.assertEqual(e.exception.code, "save_invalid")

    def test_push_game_and_install_shell_snapshot_first(self):
        # 推一款、装壳两个作业开头都先拉存档（签名 / 组壳之前）；拉存档那步用哨兵截住，后面的不跑
        import ipa as packer
        B = "0100000000020000"
        layout.save_device(self.c, "PHONE-1", dict(shellId="SNOW", bundleId="io.example.one", games={G: {}, B: {}}))
        ph = FakePhone(self.c); ph.bid = "io.example.one"
        seen = []
        class Stop(Exception):
            pass
        def stop(c, p, games):
            seen.append((p.key, sorted(games))); raise Stop
        def no_sign(*a, **k):
            raise AssertionError("先拉存档再签名")
        with patch.object(install, "snapshot_phone_saves", stop), patch.object(install, "phone_signing", no_sign), \
                patch.object(install, "ios_pack", lambda c, g: None), patch.object(packer, "current_shell_id", lambda c: "SNOW"), \
                patch.object(packer, "assemble_shell", no_sign):
            with self.assertRaises(Stop):
                install.push_game(self.c, G.lower(), ph)
            with self.assertRaises(Stop):
                install.install_shell(self.c, ph)
        self.assertEqual(seen, [("PHONE-1", [G]), ("PHONE-1", sorted([G, B]))])

    def test_test_chain_skips_backup_player_path_still_backs_up(self):
        # 12-03：内部真机测试链（S2A_TEST_CHAIN=1）推游戏 / 装壳开头不拉手机存档（测试用的 iPhone 上没有玩家存档，一次装壳就要好几分钟）；
        #   对照：不带这个标志（玩家路径）照旧先备份、再组壳签名（上面那条 test_push_game_and_install_shell_snapshot_first 同口径）
        import os
        import ipa as packer
        B = "0100000000020000"
        layout.save_device(self.c, "PHONE-1", dict(shellId="SNOW", bundleId="io.example.one", games={G: {}, B: {}}))
        ph = FakePhone(self.c); ph.bid = "io.example.one"
        class Stop(Exception):
            pass
        calls = []
        def backup(c, p, games):
            calls.append(sorted(games)); return {}
        def stop(*a, **k):
            raise Stop
        with patch.object(install, "snapshot_phone_saves", backup), patch.object(install, "phone_signing", stop), \
                patch.object(install, "ios_pack", lambda c, g: None), patch.object(packer, "current_shell_id", lambda c: "SNOW"), \
                patch.object(packer, "assemble_shell", stop):
            with patch.dict(os.environ, {"S2A_TEST_CHAIN": "1"}):
                with self.assertRaises(Stop):
                    install.push_game(self.c, G.lower(), ph)
                with self.assertRaises(Stop):
                    install.install_shell(self.c, ph)
            self.assertEqual(calls, [], "测试链不该拉手机存档")
            os.environ.pop("S2A_TEST_CHAIN", None)
            with self.assertRaises(Stop):
                install.install_shell(self.c, ph)
            self.assertEqual(calls, [sorted([G, B])], "玩家路径照旧先备份手机存档")


    def test_backup_reports_whether_one_was_added(self):
        """和上一份一样时不新增：界面写已是最新，不写已备份"""
        ph = FakePhone(self.c); ph.bid = "x.s2arm"; ph.saves = {"a.dat": b"v1"}
        self.c.r = dict(self.c.r, gameId=G)
        with patch.object(install, "push_phone", lambda c: ph):
            self.assertEqual([install.backup_phone_save(self.c)["added"] for _ in range(2)], [True, False])
            ph.saves["a.dat"] = b"v2"
            self.assertTrue(install.backup_phone_save(self.c)["added"])
            ph.saves = {}
            self.assertEqual(install.backup_phone_save(self.c), dict(gameId=G, backup="", added=False))

    def test_backup_says_disconnected(self):
        ph = FakePhone(self.c); ph.bid = "x.s2arm"; ph.fail = "拉不回"
        self.c.r = dict(self.c.r, gameId=G)
        for online, code in (({"PHONE-2"}, "device_disconnected"), ({"PHONE-1"}, "job_failed"), (set(), "job_failed")):
            with patch.object(install, "push_phone", lambda c: ph), patch.object(install, "online_devices", lambda c: online), self.assertRaises(Failure) as e:
                install.backup_phone_save(self.c)
            self.assertEqual(e.exception.code, code)

    def test_list_devices_folder_and_tv(self):
        self.c.catalog = lambda: {"games": [{"id": G, "name": "甲"}]}
        self.c.r = dict(self.c.r, gameId=G)
        self.assertEqual(install.phone_saves(self.c)["folder"], "")
        layout.save_device(self.c, "PHONE-1", dict(games={G: {}})); layout.save_device(self.c, "PHONE-2", dict(games={}, apps={G: {"bundleId": "io.one"}}))
        layout.save_device(self.c, "PHONE-3", dict(games={"0100000000020000": {}}))
        tv = layout.path(self.c, G, "save_backup", "tv-20261224-091200"); tv.mkdir(parents=True); (tv / "x.dat").write_bytes(b"tv")
        r = install.phone_saves(self.c)
        self.assertEqual([d["device"] for d in r["devices"]], ["PHONE-1", "PHONE-2"])
        self.assertEqual((r["keep"], r["folder"]), (install.PHONE_SAVE_KEEP, str(tv.parent)))
        self.assertEqual([(b["deviceName"], b.get("tv")) for b in r["games"][0]["backups"]], [("Apple TV", True)])
        with self.assertRaises(Failure):
            self.restore(FakePhone(self.c), tv.name)

    def test_restore_to_another_device_uses_the_app_there(self):
        """备份记号里的包名是来源那台的团队签的；另一台要写进它自己装着这款的那个 S2Arm"""
        a = FakePhone(self.c, "PHONE-1"); a.bid = "io.team-a"; a.saves = {"a.dat": b"from-a"}
        name = self.snap(a)[G]
        for rel in (install.PHONE_SAVE_INDEX_FILE, "Profiles.json"):
            f = self.bk() / name / install.PHONE_SAVE_INDEX / rel; f.parent.mkdir(parents=True, exist_ok=True); f.write_bytes(b"{}")
        for rec, bid in ((dict(games={G: {}}), "io.team-b"), (dict(games={}, apps={G: {"bundleId": "io.team-b.game"}}), "io.team-b.game")):
            layout.save_device(self.c, "PHONE-2", rec)
            b = FakePhone(self.c, "PHONE-2"); b.bid = "io.team-b"; b.saves = {}
            wrote = []
            with patch.object(install, "write_phone_save", lambda c, ph, *a, **k: wrote.append((ph.key, ph.bid))), patch.object(install, "write_save_index", lambda *a: True):
                r = self.restore(b, name)
            self.assertEqual(wrote, [("PHONE-2", bid)])
            self.assertEqual((r["safetyBackup"], r["indexed"]), ("", True))

    def test_restore_writes_nothing_when_the_current_save_cannot_be_kept(self):
        ph = FakePhone(self.c); ph.saves = {"a.dat": b"v"}
        name = self.snap(ph)[G]
        ph.fail = "读不到"
        with patch.object(install, "online_devices", lambda c: set()), self.assertRaises(Failure) as e:
            self.restore(ph, name)
        self.assertIn("没有恢复", str(e.exception))
        self.assertEqual(ph.cl.ops, [])

    def test_restore_oldest_backup_is_not_pruned_first(self):
        """要恢复的正好是最旧那份：恢复前又多备份一份，也不能先把它清掉"""
        ph = FakePhone(self.c)
        for i in range(install.PHONE_SAVE_KEEP):
            ph.saves = {"a.dat": b"v%d" % i}; self.snap(ph)
        oldest = self.marked()[0]
        ph.saves = {"a.dat": b"now"}
        self.restore(ph, oldest)
        self.assertEqual([op[2] for op in ph.cl.ops if op[0] == "put"], [b"v0"])

    def test_restore_waits_for_the_device_and_goes_on(self):
        """写到一半断开：等它回来，从没写完的那个接着写；等不到报断开，重试整份重写"""
        ph = FakePhone(self.c); ph.saves = {"a.dat": b"1", "b.dat": b"2", "c.dat": b"3"}
        name = self.snap(ph)[G]
        state = dict(online=True, back=True, polls=0)
        real = ph.cl.put
        sys.path.insert(0, str(Path(install.__file__).resolve().parents[2] / "tools"))
        import push_pack

        def put(src, rel):
            if rel.endswith("b.dat") and state["online"] and not state["polls"]:
                state["online"] = False
            if not state["online"]:
                raise push_pack.Fail("断了")
            real(src, rel)
        ph.cl.put = put

        def online(c):
            if not state["online"]:
                state["polls"] += 1
                state["online"] = state["back"] and state["polls"] > 1
            return {"PHONE-1"} if state["online"] else {"PHONE-9"}
        events = []
        emit = self.c.emit
        with patch.object(install, "online_devices", online), patch.object(install, "UNLOCK_POLL_S", 0), patch.object(install, "UNLOCK_WAIT_S", .05), \
                patch.object(self.c, "emit", lambda kind="progress", message="", **k: (events.append((kind, k)), emit(kind, message, **k))[1]):
            self.restore(ph, name)
            self.assertEqual([Path(op[1]).name for op in ph.cl.ops if op[0] == "put"], ["a.dat", "b.dat", "c.dat"])
            self.assertEqual([k["waiting"].get("reason") for kind, k in events if "waiting" in k], ["reconnect", None])
            self.assertEqual([k["done"] for kind, k in events if kind == "progress" and k.get("total") == 3], [0, 1, 2, 3])
            state.update(polls=0, back=False); ph.cl.ops.clear()
            with self.assertRaises(Failure) as e:
                self.restore(ph, name)
        self.assertEqual(e.exception.code, "device_disconnected")

    def pull(self, copy):
        """backup_saves 对着假 devicectl：清单两个文件，copy(暂存目录) 是拉回那一步"""
        import diag

        def fake(c, *args, timeout=120, trailing_args=()):
            if "copy" in args:
                return copy(Path(args[args.index("--destination") + 1]))
            sub = args[args.index("--subdirectory") + 1]
            files = [dict(relativePath=n) for n in ("1/a.dat", "1/b.dat")] if sub.endswith("save") else []
            return 0, dict(result=dict(files=files)), ""
        self.c.r = dict(self.c.r, operation="phoneSaveBackup")
        with patch.object(diag, "devicectl", fake):
            return install.backup_saves(self.c, "DEV", "x.s2arm", G)

    def test_stop_during_restore_is_held_until_written(self):
        """开始写了才收到停止：整份写完、照常算成功，不留半新半旧的存档"""
        ph = FakePhone(self.c); ph.saves = {"a.dat": b"1", "b.dat": b"2"}
        name = self.snap(ph)[G]
        real = ph.cl.put

        def put(src, rel):
            real(src, rel)
            self.c.stop()
        ph.cl.put = put
        try:
            self.restore(ph, name)
        finally:
            stopped, self.c.cancelled = self.c.cancelled, False
        self.assertFalse(stopped)
        self.assertEqual([Path(op[1]).name for op in ph.cl.ops if op[0] == "put"], ["a.dat", "b.dat"])

    def test_stop_while_pulling_leaves_no_half_backup(self):
        from core import Cancelled
        keep = layout.path(self.c, G, "save_backup", "20261201-000000"); keep.mkdir(parents=True); (keep / "a.dat").write_bytes(b"old")

        def copy(stage):
            (stage / "1").mkdir(parents=True); (stage / "1/a.dat").write_bytes(b"half")
            self.c.cancelled = True
            return 1, {}, "interrupted"
        try:
            with self.assertRaises(Cancelled):
                self.pull(copy)
        finally:
            self.c.cancelled = False
        self.assertEqual([d.name for d in self.bk().iterdir()], [keep.name])

    def test_progress_counts_files_as_they_arrive(self):
        import time
        seen = []
        emit = self.c.emit

        def copy(stage):
            for n in ("a", "b"):
                (stage / "1").mkdir(parents=True, exist_ok=True); (stage / f"1/{n}.dat").write_bytes(b"x")
                time.sleep(.7)
            return 0, {}, ""
        with patch.object(self.c, "emit", lambda kind="progress", message="", **k: (seen.append((k.get("done"), k.get("total"))), emit(kind, message, **k))[1]):
            self.assertTrue((self.pull(copy) / "1/b.dat").is_file())
        self.assertEqual(sorted(set(seen)), [(0, 2), (1, 2), (2, 2)])


class SaveJobsWired(unittest.TestCase):
    """Mac 启动器存档弹窗发的作业名（saveJob("…")）在作业入口 main.py 的 operations 表里都有、指到 install 里对的函数。
    新加的作业（如「备份」按钮的 phoneSaveBackup）要是入口表漏登记，前端点了只会报未知作业，函数自己的单测照样全绿"""
    def test_frontend_save_jobs_registered(self):
        import ast, re
        here = Path(__file__).resolve().parents[1]
        ops = next(n.value for n in ast.walk(ast.parse((here / "main.py").read_text(encoding="utf-8")))
                   if isinstance(n, ast.Assign) and any(getattr(t, "id", "") == "operations" for t in n.targets))
        table = {k.value: ast.unparse(v) for k, v in zip(ops.keys, ops.values) if isinstance(k, ast.Constant)}
        swift = here.parents[1] / "launchers/macos/frontend/Sources/NX2Apple"
        sent = {m for f in swift.glob("*.swift") for m in re.findall(r'saveJob\("(\w+)"', f.read_text(encoding="utf-8"))}
        self.assertTrue({"phoneSaves", "phoneSaveBackup", "phoneSaveRestore"} <= sent, sent)   # 扫到了前端真发的名字，判据没有空转
        want = {"phoneSaves": "install.phone_saves", "phoneSaveBackup": "install.backup_phone_save", "phoneSaveRestore": "install.restore_phone_save"}
        self.assertEqual({k: table.get(k) for k in want}, want)
        self.assertFalse([k for k in sent if k not in table], "前端发了入口表里没有的作业")


if __name__ == "__main__":
    unittest.main()
