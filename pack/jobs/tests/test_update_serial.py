# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""「更新这款」一单一单做（pack/jobs/install.py update_game，12-09 #2875）：Windows 3 分钟点 15 次（9 款）起了 10 个 worker、45 个 python
抢同一个游戏库，metal 排队超过 180 秒整款失败。期望手写：
  ① 同时点 15 次（9 款，其中 6 次是重复点同一款）：同一时刻真正在干活（重编）的只有 1 单（并发上限 1）；
  ② 重复点的 6 次当场失败，原句「这款已在更新中…」，码 library_busy（可重试、可恢复），不起第二单；
  ③ 9 款各更新一次、全部成功（后点的排队，不报库忙）"""
import threading
import time
import unittest
from pathlib import Path
from unittest import mock
import tempfile

from jobcase import fake_context
import install
import host_update

GIDS = ["01000000000%05X" % i for i in range(9)]
CLICKS = GIDS + GIDS[:6]   # 15 次：9 款各一次 + 前 6 款各重复一次


class UpdateSerialTests(unittest.TestCase):
    def test_fifteen_clicks_run_one_at_a_time(self):
        root = Path(tempfile.mkdtemp(prefix="upd."))
        (root / "library").mkdir(parents=True)
        active, peak, ran, lock = [0], [0], [], threading.Lock()
        def heavy(c, gid, game_page=False):   # 重编着色器库的替身：记同时在干活的单数
            with lock:
                active[0] += 1; peak[0] = max(peak[0], active[0])
            time.sleep(0.15)
            with lock:
                active[0] -= 1; ran.append(gid)
        results, start = [None] * len(CLICKS), threading.Barrier(len(CLICKS))
        def click(i, gid):
            c = fake_context(root, r=dict(gameId=gid), begin=lambda *a, **k: None)
            start.wait()
            try:
                results[i] = ("ok", install.update_game(c))
            except install.Failure as e:
                results[i] = ("fail", e)
        with mock.patch.object(install, "ios_pack", lambda c, g: Path("/p")), mock.patch.object(install, "refresh_local", heavy), \
                mock.patch.object(install, "update_mac_lib", lambda c, g: None), mock.patch.object(host_update, "game_reasons", lambda c, g: []):
            ts = [threading.Thread(target=click, args=(i, g)) for i, g in enumerate(CLICKS)]
            for t in ts: t.start()
            for t in ts: t.join(60)
        oks = [r for r in results if r and r[0] == "ok"]
        fails = [r[1] for r in results if r and r[0] == "fail"]
        self.assertEqual(peak[0], 1, "同一时刻只有 1 单在重编")
        self.assertEqual(sorted(ran), sorted(GIDS), "9 款各更新一次")
        self.assertEqual(len(oks), 9)
        self.assertEqual(len(fails), 6, "重复点的 6 次当场失败")
        for e in fails:
            self.assertEqual(str(e), "这款已在更新中：等它做完就好，不用再点。")
            self.assertEqual(getattr(e, "code", None), "library_busy")


if __name__ == "__main__":
    unittest.main()
