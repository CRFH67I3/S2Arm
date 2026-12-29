# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""机械盘限流：期望手写。库卷判定（三平台各用桩数据 + 实测兜底）；非转盘不改路数、不记账；转盘时扫描 1 路、直连上限公式、同卷额度、取消能停等。"""
import os
import plistlib
import subprocess
import sys
import tempfile
import threading
import time
import types
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
import hdd_mode


class HddMode(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.lib = self.tmp / "lib"
        self.lib.mkdir()
        self.private = self.tmp / "private"
        self.private.mkdir()
        self.cancel = self.private / "hdd-mode" / "job1.cancel"
        self._saved = {k: os.environ.get(k) for k in list(os.environ) if k.startswith("S2A_HDD_")}

    def tearDown(self):
        for k in list(os.environ):
            if k.startswith("S2A_HDD_"):
                os.environ.pop(k, None)
        for k, v in self._saved.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v

    def test_not_rotational_leaves_env_and_workers(self):
        env = hdd_mode.apply_env(self.lib, self.cancel, {"PATH": "x"}, (False, "系统报固态"))
        self.assertEqual(env, {"PATH": "x"})
        self.assertNotIn("S2A_HDD_MODE", env)
        self.assertEqual(hdd_mode.scan_workers(8), 8)
        self.assertEqual(hdd_mode.charge("read", 4096), 0)

    def test_on_sets_trial_params(self):
        env = hdd_mode.apply_env(self.lib, self.cancel, {}, SPIN)
        self.assertEqual(env["S2A_HDD_MODE"], "1")
        self.assertEqual(env["S2A_HDD_SCAN_J"], "1")
        self.assertEqual(env["S2A_HDD_DIRECT_CAP"], "2")
        self.assertEqual(int(env["S2A_HDD_READ_BPS"]), 30 * 1024 * 1024)
        self.assertEqual(int(env["S2A_HDD_WRITE_BPS"]), 20 * 1024 * 1024)
        os.environ.update(env)
        self.assertEqual(hdd_mode.scan_workers(8), 1)
        self.assertIn("未限流：nx_unpack", hdd_mode.params_line(env))

    def test_direct_cap_is_min_of_memory_budget_and_two(self):
        # 期望不跑 cores.sh：内存算出 8 时模式上限 2；内存算出 1 时仍是 1
        self.assertEqual(min(8, hdd_mode.DIRECT_CAP), 2)
        self.assertEqual(min(1, hdd_mode.DIRECT_CAP), 1)

    def test_shared_bucket_two_clients(self):
        env = hdd_mode.apply_env(self.lib, self.cancel, {}, SPIN)
        os.environ.update(env)
        # 桶容量 30 MiB。先取走一整桶，下一次 1 MiB 必须等到补额
        hdd_mode.charge("read", 30 * 1024 * 1024)
        t0 = time.monotonic()
        hdd_mode.charge("read", 1 * 1024 * 1024)
        waited = time.monotonic() - t0
        self.assertGreaterEqual(waited, 0.02)

    def test_cancel_aborts_wait(self):
        env = hdd_mode.apply_env(self.lib, self.cancel, {}, SPIN)
        os.environ.update(env)
        hdd_mode.charge("read", 30 * 1024 * 1024)
        err = []

        def waiter():
            try:
                hdd_mode.charge("read", 8 * 1024 * 1024)
            except hdd_mode.CancelledWait as e:
                err.append(e)

        th = threading.Thread(target=waiter)
        th.start()
        time.sleep(0.05)
        hdd_mode.request_cancel(self.cancel)
        th.join(2)
        self.assertFalse(th.is_alive())
        self.assertEqual(len(err), 1)

    def test_cancel_is_per_job(self):
        # 期望手写：停一个作业只写它自己的取消文件，同库另一个作业的等待不受影响
        env = hdd_mode.apply_env(self.lib, self.cancel, {}, SPIN)
        os.environ.update(env)
        hdd_mode.request_cancel(self.private / "hdd-mode" / "job2.cancel")
        hdd_mode.charge("read", 30 * 1024 * 1024)
        hdd_mode.charge("read", 1 * 1024 * 1024)   # job2 被停不该让 job1 抛 CancelledWait

    def test_cores_caps_direct_only_when_on(self):
        cores = Path(__file__).resolve().parents[3] / "tools" / "cores.sh"
        script = f"source '{cores}'; s2a_cores >/dev/null; echo $S2A_DIRECT_J/$S2A_CPU_BAKE"
        base = {"S2A_NCPU": "8", "S2A_MEM_TOTAL_GB": "8", "S2A_MEM_AVAIL_MB": "1048576",
                "S2A_CORES_QUIET": "1", "S2A_LANE_DIR": str(self.tmp / "lanes"),
                "S2A_DIRECT_METAL_PEAK_MB": "1065", "S2A_DIRECT_METAL_P90_MB": "420",
                "PATH": os.environ.get("PATH", "/usr/bin:/bin")}
        off = subprocess.check_output(["bash", "-c", script], env=base, text=True).strip()
        # 期望手算，同 tests/cores_lanes_test.sh ⑫：8 GB / 8 核 → 直连 8、重活 4
        self.assertEqual(off, "8/4")
        on_env = dict(base, S2A_HDD_MODE="1", S2A_HDD_DIRECT_CAP="2")
        on = subprocess.check_output(["bash", "-c", script], env=on_env, text=True).strip()
        self.assertEqual(on, "2/4")
        low = dict(on_env, S2A_MEM_TOTAL_GB="4")
        # 4 GB / 8 核内存只够直连 1 路，模式上限 2 不把它抬高
        self.assertEqual(subprocess.check_output(["bash", "-c", script], env=low, text=True).strip(), "1/2")

    def test_verdict_line(self):
        env = hdd_mode.apply_env(self.lib, self.cancel, {}, (True, "系统报转盘"))
        line = hdd_mode.verdict_line((True, "系统报转盘"), env)
        self.assertTrue(line.startswith("库卷=转盘，已限流"), line)
        self.assertIn("（系统报转盘）", line)
        self.assertEqual(hdd_mode.verdict_line((False, "系统报固态"), {}), "", "判为非转盘照常走，装机等作业的日志不多一行")
        self.assertEqual(hdd_mode.verdict_line((False, "判定出错：OSError"), {}), "库卷=判定出错，不限流（判定出错：OSError）")


SPIN = (True, "系统报转盘")


def plist(**kv):
    return types.SimpleNamespace(stdout=plistlib.dumps(kv))


class Detect(unittest.TestCase):
    """库卷判定。期望手写：系统明确说转盘 → 限流；明确说固态 → 不限流；说不上来 → 按实测延迟定"""

    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())

    def test_mac_medium_type(self):
        # diskutil -plist 的 SolidState（IOKit Medium Type）：False = Rotational；USB 硬盘盒常没有这个键
        self.assertIs(hdd_mode._mac_answer("/x", run=lambda *a, **k: plist(SolidState=False)), True)
        self.assertIs(hdd_mode._mac_answer("/x", run=lambda *a, **k: plist(SolidState=True)), False)
        self.assertIsNone(hdd_mode._mac_answer("/x", run=lambda *a, **k: plist(DeviceIdentifier="disk5s2")))

    def linux_tree(self, rotational, partition=True):
        # 假 /sys：dev/block/<主>:<次> → devices/.../sda[/sda1]；queue 在整盘那一层
        dev = os.stat(self.tmp).st_dev
        disk = self.tmp / "sys" / "devices" / "pci0" / "sda"
        (disk / "queue").mkdir(parents=True)
        (disk / "queue" / "rotational").write_text(rotational + "\n")
        node = disk / "sda1" if partition else disk
        node.mkdir(exist_ok=True)
        (self.tmp / "sys" / "dev" / "block").mkdir(parents=True)
        os.symlink(node, self.tmp / "sys" / "dev" / "block" / f"{os.major(dev)}:{os.minor(dev)}")
        return str(self.tmp / "sys")

    def test_linux_rotational(self):
        self.assertIs(hdd_mode._linux_answer(self.tmp, sysroot=self.linux_tree("0")), False)

    def test_linux_one_is_not_trusted(self):
        # 设备不报介质类型时内核缺省填 1（USB 盒里的固态也是 1）→ 交给实测
        self.assertIsNone(hdd_mode._linux_answer(self.tmp, sysroot=self.linux_tree("1", partition=False)))

    def test_windows_seek_penalty(self):
        for said, want in ((True, (True, "系统报转盘")), (False, (False, "系统报固态"))):
            with mock.patch.object(hdd_mode.sys, "platform", "win32"), mock.patch.object(hdd_mode.os, "name", "nt"), \
                    mock.patch.object(hdd_mode, "_win_answer", return_value=said), \
                    mock.patch.object(hdd_mode, "probe_ms", side_effect=AssertionError("系统答了就不该再量")):
                self.assertEqual(hdd_mode.rotational(self.tmp), want)

    def test_mac_rotational_applies_ssd_does_not(self):
        for solid, spin in ((False, True), (True, False)):
            with mock.patch.object(hdd_mode.sys, "platform", "darwin"), \
                    mock.patch.object(hdd_mode.subprocess, "run", return_value=plist(SolidState=solid)):
                verdict = hdd_mode.rotational(self.tmp)
            self.assertIs(verdict[0], spin)
            env = hdd_mode.apply_env(self.tmp, self.tmp / "c", {}, verdict)
            self.assertEqual(env.get("S2A_HDD_MODE"), "1" if spin else None)

    def test_unknown_falls_back_to_latency(self):
        # 门槛 2 ms：转盘平均旋转等待 ≥ 4.2 ms（7200 转），USB 盒固态实测 ≤ 0.74 ms
        with mock.patch.object(hdd_mode, "system_answer", return_value=None):
            with mock.patch.object(hdd_mode, "probe_ms", return_value=9.3):
                self.assertEqual(hdd_mode.rotational(self.tmp), (True, "随机读中位 9.30 ms"))
            with mock.patch.object(hdd_mode, "probe_ms", return_value=0.74):
                self.assertIs(hdd_mode.rotational(self.tmp)[0], False)
            with mock.patch.object(hdd_mode, "probe_ms", return_value=None):
                self.assertIs(hdd_mode.rotational(self.tmp)[0], False)

    def test_probe_reads_a_big_file(self):
        # 小库（没有 ≥ 256 MiB 的文件）量不了；有大文件（稀疏文件，不占盘）就量出一个毫秒数
        (self.tmp / "small.bin").write_bytes(b"x" * 4096)
        self.assertIsNone(hdd_mode.probe_ms(self.tmp))
        (self.tmp / "game").mkdir()
        with open(self.tmp / "game" / "big.nsp", "wb") as f:
            f.truncate(hdd_mode.PROBE_MIN_BYTES)
        ms = hdd_mode.probe_ms(self.tmp)
        self.assertIsInstance(ms, float)
        self.assertGreaterEqual(ms, 0.0)


class JobHook(unittest.TestCase):
    """作业接线（pack/jobs/core.py）：结论行每个作业只打一次；停作业只写本作业的取消文件"""

    def test_line_once_per_job_and_cancel_per_job(self):
        import contextlib
        import io
        sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
        import core
        tmp = Path(tempfile.mkdtemp())
        (tmp / "lib").mkdir()
        ctx = types.SimpleNamespace(library=tmp / "lib", private=tmp / "private", task="t1", cancelled=False,
                                    engine=Path(__file__).resolve().parents[3])
        err = io.StringIO()
        with mock.patch("subprocess.run", side_effect=AssertionError("unexpected command")), \
                mock.patch("os.scandir", side_effect=AssertionError("unexpected scan")), contextlib.redirect_stderr(err):
            core._hdd_env(ctx, {})   # 判定出错 → 写一行
            core._hdd_env(ctx, {})   # 同一作业第二次：不再判、不再写
        lines = [l for l in err.getvalue().splitlines() if l.startswith("库卷=")]
        self.assertEqual(len(lines), 1, err.getvalue())
        core.Context.stop(ctx)
        self.assertEqual(sorted(p.name for p in (tmp / "private" / "hdd-mode").iterdir()), ["t1.cancel"])

    def test_detect_error_never_fails_the_job(self):
        # 期望手写：判定抛任何异常（如单测把 subprocess.run 换成只认指定命令的假实现）→ 不限流、日志写原因，env() 照常返回
        import contextlib
        import io
        sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
        import core
        tmp = Path(tempfile.mkdtemp())
        (tmp / "lib").mkdir()
        ctx = types.SimpleNamespace(library=tmp / "lib", private=tmp / "private", task="t2", cancelled=False,
                                    engine=Path(__file__).resolve().parents[3])
        err = io.StringIO()
        with mock.patch("subprocess.run", side_effect=AssertionError("unexpected command")), \
                mock.patch("os.scandir", side_effect=AssertionError("unexpected scan")), contextlib.redirect_stderr(err):
            self.assertEqual(core._hdd_env(ctx, {"PATH": "x"}), {"PATH": "x"})
        self.assertIn("库卷=判定出错，不限流（判定出错：AssertionError）", err.getvalue())


if __name__ == "__main__":
    unittest.main()
