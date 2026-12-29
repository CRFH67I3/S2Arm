#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
# 门禁覆盖：ios/onphone_pack_bg.h ios/onphone_pack_ui.m
"""手机出包：系统不给后台继续时，出包页提示「请别切走」（诊断：套壳运行时系统拒收后台任务，原话「Task identifier … must start with your app's bundle identifier」；
外壳的权限声明我们改不了 → 退回前台继续，界面说清）。python3 tests/onphone_bg_note_test.py（要 cc）
  ① 判定（ios/onphone_pack_bg.h s2a_opp_bg_stay_note，真编真跑）：后台被拒 × 出包中 / 暂停中 / 正在暂停 / 上次没跑完 → 提示；
     后台已批准、还不知道 → 不提示；被拒但已出好 / 失败 / 已取消 / 没有活 → 不提示（期望表手写）
  ② 接线（读 ios/onphone_pack_ui.m）：注册不了、提交不上、系统低于 iOS 26 三处都记成「被拒」，提交成功记「批准」；出包页按判定加 onphonePack.note.stayForeground"""
import re, subprocess, sys, tempfile, unittest
from pathlib import Path
H = Path(__file__).resolve().parents[1]
UI = (H / "ios/onphone_pack_ui.m").read_text(encoding="utf-8")

# 期望（手写）：(后台状态, 整体状态名, 该不该提示)
CASES = [(-1, s, 1) for s in ("S2A_OPP_RUNNING", "S2A_OPP_PAUSING", "S2A_OPP_PAUSED", "S2A_OPP_SAVED")] + \
        [(-1, s, 0) for s in ("S2A_OPP_DONE", "S2A_OPP_FAILED", "S2A_OPP_CANCELLED", "S2A_OPP_IDLE", "S2A_OPP_CANCELLING")] + \
        [(b, s, 0) for b in (0, 1) for s in ("S2A_OPP_RUNNING", "S2A_OPP_PAUSED", "S2A_OPP_SAVED")]


class BgNote(unittest.TestCase):
    def test_decision(self):
        hdr = H / "ios/onphone_pack_bg.h"
        self.assertTrue(hdr.is_file(), "缺 ios/onphone_pack_bg.h")
        body = "".join(f'    if (s2a_opp_bg_stay_note({b}, {s}) != {w}) {{ printf("FAIL bg={b} {s} want {w}\\n"); bad = 1; }}\n' for b, s, w in CASES)
        src = f'#include <stdio.h>\n#include "onphone_pack.h"\n#include "onphone_pack_bg.h"\nint main(void) {{ int bad = 0;\n{body}    return bad; }}\n'
        with tempfile.TemporaryDirectory() as t:
            c, exe = Path(t) / "t.c", Path(t) / "t"
            c.write_text(src, encoding="utf-8")
            r = subprocess.run(["cc", "-std=c11", "-Wall", "-Werror", "-I", str(H / "ios"), str(c), "-o", str(exe)], capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stderr[-2000:])
            r = subprocess.run([str(exe)], capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stdout)
        self.assertEqual(len(CASES), 15)

    def test_wiring(self):
        f = UI[UI.index("static void cpt_submit(void)"):UI.index("static void cpt_progress(")]
        self.assertRegex(f, r"if \(!reg\) \{[^}]*g_bg = S2A_OPP_BG_REFUSED", "注册不了没记成被拒")
        self.assertRegex(f, r"if \(e\)[^;]*g_bg = S2A_OPP_BG_REFUSED|g_bg = e \? S2A_OPP_BG_REFUSED : S2A_OPP_BG_OK", "提交结果没记")
        self.assertRegex(f, r"\} else \{[^\n]*\n\s*g_bg = S2A_OPP_BG_REFUSED", "低于 iOS 26 没记成被拒")
        self.assertIn('if (s2a_opp_bg_stay_note(g_bg, s->state)) [m addObject:S2AL(@"onphonePack.note.stayForeground")];', UI)


if __name__ == "__main__":
    unittest.main()
