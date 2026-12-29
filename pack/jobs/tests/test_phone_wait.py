# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""装机 / 推送做到一半：手机锁上、断开时等它，装 App 那一段不接受停止。手机用替身，期望按规则手写。"""
import contextlib
import sys
import types
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import install  # noqa: E402
import tests.test_jobs as tj  # noqa: E402
from core import Cancelled, Failure  # noqa: E402

A, B = "0100000000010000", "0100000000020000"


class PhoneWait(unittest.TestCase):
    setUp = tj.JobsTests.setUp; tearDown = tj.JobsTests.tearDown

    def world(self, online=(), locked=()):
        """online / locked：每问一次取一个，用完一直是最后一个；时间由假时钟走"""
        self.clock, self.waits = 0.0, []
        online, locked = list(online) or [{"P"}], list(locked) or [None]
        take = lambda q: q.pop(0) if len(q) > 1 else q[0]
        emit = self.c.emit
        def spy(kind="progress", message=None, **k):
            if "waiting" in k: self.waits.append(k["waiting"].get("reason"))
            if "installing" in k: self.waits.append(k["installing"])
            return emit(kind, message, **k)
        def sleep(s): self.clock += s
        stack = contextlib.ExitStack()
        for p in (patch.object(self.c, "emit", spy), patch.object(install, "online_devices", lambda c: take(online)),
                  patch.object(install, "phone_locked", lambda c, ph: take(locked)),
                  patch.object(install.time, "sleep", sleep), patch.object(install.time, "monotonic", lambda: self.clock)):
            stack.enter_context(p)
        return stack

    ph = types.SimpleNamespace(key="P")

    def calls(self, *script):
        script = list(script)
        def call():
            e = script.pop(0)
            if isinstance(e, BaseException): raise e
            return e
        return call

    def test_unlock_then_continue(self):
        with self.world(locked=[True, True, False]):
            self.assertEqual(install.keep_phone(self.c, self.ph, self.calls(Failure("锁", code="device_locked"), "好")), "好")
        self.assertEqual(self.waits, ["unlock", None])

    def test_reconnect_then_continue(self):
        with self.world(online=[set(), set(), {"P"}]):
            self.assertEqual(install.keep_phone(self.c, self.ph, self.calls(Failure("断", code="resource_transfer_failed"), "好")), "好")
        self.assertEqual(self.waits, ["reconnect", None])

    def test_another_device_does_not_count(self):
        with self.world(online=[{"Q"}]):
            with self.assertRaises(Failure) as e:
                install.keep_phone(self.c, self.ph, self.calls(Failure("断", code="resource_transfer_failed")))
        self.assertEqual((e.exception.code, self.waits, self.clock), ("device_disconnected", ["reconnect", None], 120))

    def test_locked_too_long_keeps_its_reason(self):
        with self.world(locked=[True]):
            with self.assertRaises(Failure) as e:
                install.keep_phone(self.c, self.ph, self.calls(Failure("锁", code="device_locked")))
        self.assertEqual((e.exception.code, str(e.exception)), ("device_locked", "锁"))

    def test_other_failures_are_not_waited_for(self):
        for code, locked in (("pack_missing", True), ("resource_transfer_failed", False), ("device_locked", None)):
            with self.world(locked=[locked]):
                with self.assertRaises(Failure) as e:
                    install.keep_phone(self.c, self.ph, self.calls(Failure("x", code=code)))
            self.assertEqual((e.exception.code, self.waits), (code, []))

    def test_cancel_while_waiting(self):
        with self.world(locked=[True]):
            def locked_then_stop(): self.c.stop(); raise Failure("锁", code="device_locked")
            with self.assertRaises(Cancelled):
                install.keep_phone(self.c, self.ph, locked_then_stop)

    def test_stop_during_install_waits_for_the_record(self):
        done = []
        with self.world():
            with self.assertRaises(Cancelled):
                with install.install_guard(self.c):
                    install.install_started(self.c); self.c.stop(); self.c.check(); done.append("记录")
                self.c.check()
        self.assertEqual((done, self.waits), (["记录"], [True, False]))

    def test_stop_after_the_last_install_is_not_a_cancel(self):
        with self.world():
            with install.install_guard(self.c, final=True):
                install.install_started(self.c); self.c.stop()
            self.c.check()   # 已经装上：照完成报

    def test_stop_before_install_never_installs(self):
        with self.world():
            self.c.stop()
            with self.assertRaises(Cancelled), install.install_guard(self.c, final=True):
                install.install_started(self.c)
        self.assertEqual(self.waits, [])

    def test_failed_install_still_honours_stop(self):
        with self.world():
            with self.assertRaises(Failure), install.install_guard(self.c, final=True):
                install.install_started(self.c); self.c.stop(); raise Failure("x", code="device_install_failed")
            with self.assertRaises(Cancelled):
                self.c.check()

    def test_stop_while_waiting_inside_an_install(self):
        with self.world(online=[set()]):
            def drop():
                install.install_started(self.c); self.c.stop(); raise Failure("device disconnected", code="device_install_failed")
            with self.assertRaises(Cancelled), install.install_guard(self.c, final=True):
                install.keep_phone(self.c, self.ph, drop)


class RestoreChecksThePhone(unittest.TestCase):
    """安装指令报失败之后：手机上是哪一版就按哪一版记，读不到不猜"""
    setUp = tj.JobsTests.setUp; tearDown = tj.JobsTests.tearDown

    def run_it(self, on_phone, current="2.0"):
        cur, prev = self.c.private / "cur.ipa", self.c.private / "prev.ipa"
        cur.write_text("新"); prev.write_text("旧")
        def boom(*a, **k): raise Failure("装不上", code="signing_failed")
        ph = types.SimpleNamespace(key="P", bid="b.s", info={}, install=boom)
        said, emit = [], self.c.emit
        def spy(kind="progress", message=None, **k):
            if "phoneVersion" in k: said.append(k["phoneVersion"])
            return emit(kind, message, **k)
        with patch.object(self.c, "emit", spy), patch.object(install, "_shell_version", lambda c, p: current), \
                patch.object(install, "phone_s2arm", lambda c, ph: on_phone and [dict(bundleId="B.S", version=on_phone)]):
            try:
                out = install._put_previous(self.c, ph, cur, prev, [], "OLD", "NEW", "1.0")
            except Failure as e:
                out = e.code
        return out, said, cur.read_text()

    def test_already_the_old_version_is_recorded(self):
        out, said, cur = self.run_it("1.0")
        self.assertEqual((out["restoredShell"], said, cur), ("OLD", [], "旧"))
        self.assertEqual(install.layout.load_device(self.c, "P")["shellId"], "OLD")

    def test_still_the_new_version_changes_nothing(self):
        self.assertEqual(self.run_it("2.0"), ("signing_failed", ["2.0"], "新"))

    def test_unreadable_or_same_number_is_not_guessed(self):
        self.assertEqual(self.run_it(None), ("signing_failed", [""], "新"))
        self.assertEqual(self.run_it("1.0", current="1.0"), ("signing_failed", [""], "新"))


class SkipOneGame(unittest.TestCase):
    setUp = tj.JobsTests.setUp; tearDown = tj.JobsTests.tearDown

    def test_skipped_game_is_not_pushed_nor_resumed(self):
        pushed, rows, emit = [], [], self.c.emit
        marks = self.c.private / "push-skip"; marks.mkdir(parents=True)
        (marks / f"{self.c.task}.{B}").write_text("")
        def spy(kind="progress", message=None, **k):
            if "pushed" in k: rows.append(k["pushed"])
            return emit(kind, message, **k)
        self.c.r.update(gameIds=[A, B])
        with patch.object(self.c, "emit", spy), patch.object(install, "push_game", lambda c, g, ph, steps=True: pushed.append(g)), \
                patch.object(install, "push_phone", lambda c: types.SimpleNamespace(key="P")), \
                patch.object(install, "packer_phone_lock", lambda c: contextlib.nullcontext()):
            r = install.push_selected(self.c)
        self.assertEqual((pushed, rows), ([A], [dict(gameId=A, ok=True), dict(gameId=B, skipped=True)]))
        self.assertEqual((r["done"], r["remaining"], list(marks.iterdir())), (1, 0, []))
        self.assertEqual(install.read(self.c.private / install.PUSH_SELECTED, {})["games"], [A])


if __name__ == "__main__":
    unittest.main()
