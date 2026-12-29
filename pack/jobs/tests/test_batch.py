import io
import contextlib
import json
import sys
import tempfile
import unittest
from unittest import mock
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import batch  # noqa: E402

A, B, C = "0100000000010000", "0100000000020000", "0100000000030000"


class BatchRules(unittest.TestCase):
    """批量出包的批次规则（v0.2.4）：期望按规则手写，不跑出包"""

    def make(self):
        return batch.create([{"gameId": A, "name": "甲", "platforms": ["iphone", "mac"]},   # 勾的顺序不影响：先 Mac 再 iPhone（iPhone 收尾会清解包，放最后）
                             {"gameId": B, "name": "乙", "platforms": ["iphone"]},
                             {"gameId": C, "name": "丙", "platforms": []},                 # 没勾平台：不进批次
                             {"gameId": A, "name": "甲又一次", "platforms": ["iphone"]}],  # 同一款放进来两次只算一次
                            location="/tmp/批量包")

    def test_create_keeps_order_and_drops_unchecked(self):
        b = self.make()
        self.assertEqual([(i["gameId"], i["platforms"]) for i in b["items"]], [(A, ["mac", "iphone"]), (B, ["iphone"])])
        self.assertEqual(b["location"], "/tmp/批量包")
        with self.assertRaises(ValueError):
            batch.create([{"gameId": C, "platforms": []}])

    def test_platforms_of_one_game_run_back_to_back_then_next_game(self):
        b = self.make()
        steps = []
        while (n := batch.next_step(b)) is not None:
            steps.append((n["gameId"], n["platform"]))
            batch.mark(b, n["gameId"], n["platform"], "running")
            self.assertIsNone(batch.next_step(b))   # 正在出一个时不给下一个
            batch.mark(b, n["gameId"], n["platform"], "completed")
        self.assertEqual(steps, [(A, "mac"), (A, "iphone"), (B, "iphone")])
        self.assertEqual(batch.summary(b), {"total": 2, "completed": 2, "failed": 0, "cancelled": 0, "pending": 0, "unsent": 0, "done": True})

    def test_failure_does_not_stop_the_rest(self):
        b = self.make()
        batch.mark(b, A, "iphone", "failed", "签名失败", "signing_failed")
        self.assertEqual(batch.next_step(b), {"gameId": A, "platform": "mac"})
        batch.mark(b, A, "mac", "completed"); batch.mark(b, B, "iphone", "completed")
        s = batch.summary(b)
        self.assertEqual((s["completed"], s["failed"], s["done"]), (1, 1, True))   # 甲有平台失败 = 失败那一款
        batch.retry(b)
        self.assertEqual(batch.next_step(b), {"gameId": A, "platform": "iphone"})   # 重试只重出失败的那个平台

    def test_disk_full_pauses_until_retry(self):
        b = self.make()
        batch.mark(b, A, "mac", "failed", "磁盘空间不足", "disk_full")
        self.assertEqual(b["paused"], "disk_full")
        self.assertIsNone(batch.next_step(b))   # 后面的不接着出
        self.assertFalse(batch.summary(b)["done"])
        batch.retry(b, A)
        self.assertIsNone(b["paused"])
        self.assertEqual(batch.next_step(b), {"gameId": A, "platform": "mac"})

    def test_disk_full_holds_until_retry(self):   # 审计 P1-164：甲 Mac 磁盘满 → 甲 iPhone 不许再开；「继续」不解除暂停；只有重试解除
        b = self.make()
        batch.mark(b, A, "mac", "running"); batch.mark(b, A, "mac", "failed", "磁盘空间不足", "disk_full")
        with self.assertRaises(ValueError):
            batch.mark(b, A, "iphone", "running")
        self.assertEqual(b["items"][0]["results"]["iphone"], {"state": "pending"})
        batch.resume(b)
        self.assertEqual((b["paused"], batch.next_step(b)), ("disk_full", None))
        batch.retry(b)
        self.assertEqual((b["paused"], batch.next_step(b)), (None, {"gameId": A, "platform": "mac"}))

    def test_game_with_platform_left_is_not_finished(self):   # 审计 P1-168：甲 Mac 签名失败、iPhone 还没出 → 甲算没出完，整批没完
        b = self.make()
        batch.mark(b, A, "mac", "failed", "签名失败", "signing_failed")
        self.assertEqual(batch.next_step(b), {"gameId": A, "platform": "iphone"})
        self.assertEqual(batch.summary(b), {"total": 2, "completed": 0, "failed": 0, "cancelled": 0, "pending": 2, "unsent": 0, "done": False})
        batch.mark(b, A, "iphone", "running")
        self.assertEqual(batch.summary(b)["pending"], 2)   # 正在出的也算没出完
        batch.mark(b, A, "iphone", "completed"); batch.mark(b, B, "iphone", "completed")
        self.assertEqual(batch.summary(b), {"total": 2, "completed": 1, "failed": 1, "cancelled": 0, "pending": 0, "unsent": 0, "done": True})

    def test_push_failure_counts_as_built_and_unsent(self):
        # 安卓包出好、只是没推上手机（android_install_failed）：汇总按出好算、另记「没推上」；真出包失败照旧算失败；「重试」把它重新排队（作业层只推不重出）
        b = batch.create([{"gameId": A, "platforms": ["iphone", "android"]}, {"gameId": B, "platforms": ["android"]},
                          {"gameId": "0100CCCC00000000", "platforms": ["android"]}])
        batch.mark(b, A, "iphone", "completed"); batch.mark(b, A, "android", "failed", "安卓包已出好，装到手机没成功。", "android_install_failed")
        batch.mark(b, B, "android", "completed")
        batch.mark(b, "0100CCCC00000000", "android", "failed", "出包失败", "job_failed")
        self.assertEqual(batch.summary(b), {"total": 3, "completed": 2, "failed": 1, "cancelled": 0, "pending": 0, "unsent": 1, "done": True})
        self.assertIsNone(b["paused"])
        batch.retry(b, A)
        self.assertEqual(batch.next_step(b), {"gameId": A, "platform": "android"})

    def test_cancel_keeps_finished_and_resume_continues(self):
        b = self.make()
        batch.mark(b, A, "iphone", "completed"); batch.mark(b, A, "mac", "running")
        batch.cancel(b)
        self.assertEqual([b["items"][0]["results"]["iphone"]["state"], b["items"][0]["results"]["mac"]["state"], b["items"][1]["results"]["iphone"]["state"]],
                         ["completed", "cancelled", "cancelled"])
        self.assertIsNone(batch.next_step(b))
        self.assertEqual(batch.summary(b)["cancelled"], 2)
        batch.resume(b)
        self.assertEqual(batch.next_step(b), {"gameId": A, "platform": "mac"})

    def test_cancel_one_game_leaves_the_others(self):
        b = self.make()
        batch.mark(b, A, "mac", "running")
        batch.cancel(b, B)
        self.assertEqual(batch.next_step(b), None)   # 甲还在出
        batch.mark(b, A, "mac", "completed")
        self.assertEqual(batch.next_step(b), {"gameId": A, "platform": "iphone"})
        batch.mark(b, A, "iphone", "completed")
        self.assertIsNone(batch.next_step(b)); self.assertTrue(batch.summary(b)["done"])
        self.assertEqual(batch.summary(b)["completed"], 1)

    def test_recover_requeues_what_was_running_when_the_launcher_closed(self):
        b = self.make()
        batch.mark(b, A, "iphone", "completed"); batch.mark(b, A, "mac", "running")
        self.assertIsNone(batch.next_step(b))
        batch.recover(b)
        self.assertEqual(b["items"][0]["results"]["mac"], {"state": "pending", "interrupted": True})
        self.assertEqual(batch.next_step(b), {"gameId": A, "platform": "mac"})

    def test_bad_marks_are_rejected(self):
        b = self.make()
        for args in ((C, "iphone", "completed"), (B, "mac", "completed"), (A, "iphone", "done")):
            with self.subTest(args=args), self.assertRaises(ValueError):
                batch.mark(b, *args)


class BatchCli(unittest.TestCase):
    """命令行（两端启动器调的出口）：存档落在数据目录 batch.json，关掉再开读得回；show 不改存档"""

    def run_cli(self, *args):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            rc = batch.main(list(args) + ["--private-root", self.root])
        return rc, json.loads(out.getvalue())

    def setUp(self):
        self.root = tempfile.mkdtemp()

    def test_round_trip(self):
        self.assertEqual(self.run_cli("show"), (0, {}))
        rc, got = self.run_cli("create", "--json", json.dumps({"items": [{"gameId": A, "platforms": ["iphone"]}], "location": None}))
        self.assertEqual((rc, got["next"]), (0, {"gameId": A, "platform": "iphone"}))
        self.run_cli("mark", "--game", A, "--platform", "iphone", "--state", "running")
        before = Path(self.root, "batch.json").read_text(encoding="utf-8")
        rc, got = self.run_cli("show")
        self.assertIsNone(got["next"])   # 正在出：show 不把它当成没出
        self.assertEqual(Path(self.root, "batch.json").read_text(encoding="utf-8"), before)
        rc, got = self.run_cli("recover")
        self.assertEqual(got["next"], {"gameId": A, "platform": "iphone"})
        rc, got = self.run_cli("mark", "--game", A, "--platform", "iphone", "--state", "completed", "--output", "/x/S2Arm.ipa")
        self.assertEqual((got["summary"]["done"], got["batch"]["items"][0]["results"]["iphone"]["output"]), (True, "/x/S2Arm.ipa"))
        self.assertEqual(self.run_cli("clear"), (0, {}))
        self.assertFalse(Path(self.root, "batch.json").exists())

    def test_broken_file_is_no_batch(self):   # 审计 P2-280：某款缺 results / 状态不对 → 当没有批次，一行 JSON 报错，不抛异常
        for item in ({"gameId": A, "platforms": ["iphone"]}, {"gameId": A, "platforms": ["iphone"], "results": {"iphone": {"state": "done"}}}):
            with self.subTest(item=item):
                Path(self.root, "batch.json").write_text(json.dumps({"schema": 1, "items": [item]}), encoding="utf-8")
                self.assertEqual(self.run_cli("show"), (0, {}))
                rc, got = self.run_cli("mark", "--game", A, "--platform", "iphone", "--state", "running")
                self.assertEqual(rc, 1); self.assertIn("没有进行中的批次", got["error"])

    def test_create_rejects_unknown_platform_with_text(self):   # 11-15：不认识的平台明确报错（原先悄悄滤掉，上层不拦就成了静默跳过）
        with self.assertRaisesRegex(ValueError, "不认识的出包平台：ohos"):
            batch.create([{"gameId": "0100000000010000", "platforms": ["iphone", "ohos"]}])

    def test_create_does_not_overwrite_unfinished(self):   # 审计 P2-270：暂停 / 没出完的批次不被下一次 create 盖掉；出完了才能新建
        one = json.dumps({"items": [{"gameId": A, "platforms": ["iphone"]}]}); two = json.dumps({"items": [{"gameId": B, "platforms": ["iphone"]}]})
        self.run_cli("create", "--json", one)
        self.run_cli("mark", "--game", A, "--platform", "iphone", "--state", "failed", "--code", "disk_full")
        rc, got = self.run_cli("create", "--json", two)
        self.assertEqual(rc, 1); self.assertIn("上一批还没出完", got["error"])
        self.assertEqual(json.loads(Path(self.root, "batch.json").read_text(encoding="utf-8"))["items"][0]["gameId"], A)
        self.run_cli("retry"); self.run_cli("mark", "--game", A, "--platform", "iphone", "--state", "completed")
        rc, got = self.run_cli("create", "--json", two)
        self.assertEqual((rc, got["batch"]["items"][0]["gameId"]), (0, B))

    def test_append_goes_last_and_keeps_what_is_queued(self):
        add = lambda *items: self.run_cli("append", "--json", json.dumps({"items": list(items)}))
        rc, got = add({"gameId": A, "platforms": ["iphone"]}, {"gameId": B, "platforms": ["mac"]})   # 没有批次：就是新建
        self.assertEqual((rc, got["next"]), (0, {"gameId": A, "platform": "iphone"}))
        self.run_cli("mark", "--game", A, "--platform", "iphone", "--state", "running")
        # 正在出的那款再勾 iPhone 和安卓：iPhone 不重复、安卓排上；新的一款排最后
        rc, got = add({"gameId": A, "platforms": ["iphone", "android"], "update": ["iphone"], "androidSerial": "S1"}, {"gameId": C, "platforms": ["iphone"], "update": ["iphone"]})
        items = got["batch"]["items"]
        self.assertEqual([(i["gameId"], i["platforms"]) for i in items], [(A, ["iphone", "android"]), (B, ["mac"]), (C, ["iphone"])])
        self.assertEqual((items[0]["results"]["iphone"]["state"], items[0]["results"]["android"]["state"]), ("running", "pending"))
        self.assertEqual((items[0].get("update"), items[0]["androidSerial"], items[2]["update"]), (None, "S1", ["iphone"]))
        self.assertIsNone(got["next"])   # 还在出 A
        # 出完的那款再加：挪到最后整款重新排
        for p in ("iphone", "android"):
            self.run_cli("mark", "--game", A, "--platform", p, "--state", "completed")
        rc, got = add({"gameId": A, "platforms": ["mac"]})
        self.assertEqual([i["gameId"] for i in got["batch"]["items"]], [B, C, A])
        self.assertEqual(got["batch"]["items"][2]["results"], {"mac": {"state": "pending"}})

    def test_rebuilt_platforms_are_remembered(self):   # 任务清单靠它写「重新出包」；只记这一款要出的平台，接着加时按平台并
        add = lambda *items: self.run_cli("append", "--json", json.dumps({"items": list(items)}))[1]["batch"]["items"]
        items = add({"gameId": A, "platforms": ["iphone"], "rebuild": ["iphone", "mac"]}, {"gameId": B, "platforms": ["mac"]})
        self.assertEqual((items[0]["rebuild"], items[1].get("rebuild")), (["iphone"], None))
        self.assertEqual(add({"gameId": A, "platforms": ["android"]})[0]["rebuild"], ["iphone"])
        self.assertEqual(sorted(add({"gameId": A, "platforms": ["iphone", "mac"], "rebuild": ["mac"]})[0]["rebuild"]), ["iphone", "mac"])

    def test_append_continues_a_paused_batch_and_keeps_own_location(self):
        self.run_cli("create", "--json", json.dumps({"items": [{"gameId": A, "platforms": ["iphone"]}, {"gameId": B, "platforms": ["iphone"]}], "location": "/a"}))
        self.run_cli("mark", "--game", A, "--platform", "iphone", "--state", "failed", "--code", "disk_full")
        rc, got = self.run_cli("append", "--json", json.dumps({"items": [{"gameId": C, "platforms": ["iphone"]}], "location": "/b"}))
        self.assertEqual((rc, got["batch"]["paused"], got["next"]), (0, None, {"gameId": B, "platform": "iphone"}))
        self.assertEqual((got["batch"]["location"], got["batch"]["items"][2]["location"]), ("/a", "/b"))

    def test_held_lock_is_an_error_not_a_silent_write(self):   # 审计 P2-270：另一个进程正改着 batch.json → 等不到锁报错，不写
        self.run_cli("create", "--json", json.dumps({"items": [{"gameId": A, "platforms": ["iphone"]}]}))
        before = Path(self.root, "batch.json").read_text(encoding="utf-8")
        import filelock
        held = filelock.held   # 排队上限调短（同 test_filelock 的 0.3 秒口径）：核的是「锁被占 → 报错、不写」，不是等满 batch.locked 的 5 秒
        #   （11-14 门禁提速：原先桩的是 batch.time.sleep，可等锁在 filelock 里，每次白等 5 秒）
        with open(Path(self.root, "batch.json.lock"), "a+") as f, \
                mock.patch.object(filelock, "held", lambda path, **kw: held(path, **dict(kw, wait_s=min(kw.get("wait_s", 0), 0.3)))):
            filelock.try_lock(f)
            rc, got = self.run_cli("mark", "--game", A, "--platform", "iphone", "--state", "running")
            filelock.unlock(f)
        self.assertEqual(rc, 1); self.assertIn("另一个进程", got["error"])
        self.assertEqual(Path(self.root, "batch.json").read_text(encoding="utf-8"), before)

    def test_errors_are_one_json_line(self):
        rc, got = self.run_cli("mark", "--game", A, "--platform", "iphone", "--state", "completed")
        self.assertEqual(rc, 1); self.assertIn("没有进行中的批次", got["error"])


if __name__ == "__main__":
    unittest.main()
