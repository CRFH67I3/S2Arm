#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""门禁覆盖：ios/onphone_verdict.m ios/onphone_verdict.h ios/onphone_pack.m tests/onphone_inbox_adopt_test.py
手机出包「选回来的原件在系统临时收件箱里」单测（D-PAS2）：python3 tests/onphone_inbox_adopt_test.py（Mac，约 2 秒）
  背景：LiveContainer 下选择器「原地打开」回的是 <容器>/tmp/<包名>-Inbox/ 里的临时副本，原先按这个路径记进续跑书签，
  系统清掉副本后解包段报找不到源文件。修法：开单时把收件箱里的原件 rename 进本单工作区 job/picked/<序号>/<原文件名>。
  ① tmp/io.s2arm.games-Inbox/ 里的原件：返回 1、新路径 = job/picked/0/<原文件名>、原位置没了；
     之后把整个收件箱目录删掉（= 系统清临时副本），新位置逐字节仍是原内容
     负对照：同一场景不挪，删掉收件箱后按原路径读不到（就是故障本身）
  ② 序号决定子目录（idx 3 → picked/3/）；③ 不在收件箱（Documents/games/、文件本身叫 x-Inbox、tmp/ 直接下、Documents/Inbox）：返回 0、不动
  ④ 一次选两个同名文件（本体 / 升级档在两个收件箱）：序号分目录，两份都在、内容各自对
  ⑤ 收件箱里但文件已经没了：返回 -1、原因里有 rename
  ⑥ 接线（源码结构）：s2a_onphone_pack_start 在 launch_locked（存续跑标记 job.json）之前用 adopt 的结果覆盖 G.srcs，目录在 job/picked
期望全部手写，不取自被测实现的输出。"""
import ctypes, os, pathlib, re, shutil, subprocess, sys, tempfile, unittest

H = pathlib.Path(__file__).resolve().parents[1]


class Adopt(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp(); so = os.path.join(cls.tmp, 'libadopt.dylib')
        subprocess.run(['clang', '-dynamiclib', '-O1', '-fobjc-arc', '-Wall', '-Wextra', '-Werror', str(H / 'ios/onphone_verdict.m'),
                        '-I', str(H / 'ios'), '-framework', 'Foundation', '-o', so], check=True)
        cls.L = ctypes.CDLL(so)
        cls.L.s2a_opp_adopt_inbox.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_size_t]

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp, ignore_errors=True)

    def setUp(self):
        self.c = pathlib.Path(tempfile.mkdtemp(dir=self.tmp))   # 一个假容器
        self.job = self.c / 'Documents/onphone/job'

    def put(self, rel, data):
        p = self.c / rel; p.parent.mkdir(parents=True, exist_ok=True); p.write_bytes(data); return p

    def adopt(self, p, idx=0):
        out = ctypes.create_string_buffer(4096)
        r = self.L.s2a_opp_adopt_inbox(str(p).encode(), str(self.job / 'picked').encode(), idx, out, 4096)
        return r, out.value.decode()

    def test_1_tmp_inbox(self):
        data = os.urandom(65536)
        p = self.put('tmp/io.s2arm.games-Inbox/Game One.nsp', data)
        r, np = self.adopt(p)
        self.assertEqual(r, 1)
        self.assertEqual(pathlib.Path(np), self.job / 'picked/0/Game One.nsp')
        self.assertFalse(p.exists())
        shutil.rmtree(self.c / 'tmp/io.s2arm.games-Inbox')   # 系统清掉临时副本
        self.assertEqual(pathlib.Path(np).read_bytes(), data)

    def test_1_negative_control(self):   # 不挪：删掉收件箱后按原路径读不到（故障本身）
        p = self.put('tmp/io.s2arm.games-Inbox/Game One.nsp', b'x')
        shutil.rmtree(self.c / 'tmp/io.s2arm.games-Inbox')
        self.assertFalse(p.exists())

    def test_2_index_dir(self):
        p = self.put('tmp/io.s2arm.games-Inbox/g.xci', b'abc')
        r, np = self.adopt(p, 3)
        self.assertEqual((r, pathlib.Path(np)), (1, self.job / 'picked/3/g.xci'))
        self.assertEqual(pathlib.Path(np).read_bytes(), b'abc')

    def test_3_not_inbox(self):
        for rel in ('Documents/games/g.nsp', 'Documents/games/x-Inbox', 'tmp/g.nsp', 'Documents/Inboxes/g.nsp', 'Documents/Inbox/g.nsp'):
            p = self.put(rel, b'k')
            r, np = self.adopt(p)
            self.assertEqual((r, np), (0, ''), rel)
            self.assertTrue(p.exists(), rel)
        self.assertFalse((self.job / 'picked').exists())

    def test_4_same_name_two_inboxes(self):
        a = self.put('tmp/io.s2arm.games-Inbox/g.nsp', b'base')
        b = self.put('tmp/com.apple.x-Inbox/g.nsp', b'update')
        ra, na = self.adopt(a, 0); rb, nb = self.adopt(b, 1)
        self.assertEqual((ra, rb), (1, 1))
        self.assertEqual(pathlib.Path(na).read_bytes(), b'base')
        self.assertEqual(pathlib.Path(nb).read_bytes(), b'update')

    def test_5_missing(self):
        r, why = self.adopt(self.c / 'tmp/io.s2arm.games-Inbox/gone.nsp')
        self.assertEqual(r, -1)
        self.assertIn('rename', why)

    def test_6_wiring(self):
        s = (H / 'ios/onphone_pack.m').read_text(encoding='utf-8')
        m = re.search(r'int s2a_onphone_pack_start\(.*?\n}\n', s, re.S)
        self.assertIsNotNone(m)
        body = m.group(0)
        a = body.find('G.srcs = adopt_inbox_locked(srcs, [job stringByAppendingPathComponent:@"picked"])')
        l = body.find('launch_locked(work, keys, cb, ctx)')
        self.assertTrue(0 <= a < l, '开单要在 launch_locked 之前用 adopt 的结果覆盖 G.srcs')
        self.assertIn('s2a_opp_adopt_inbox(p.UTF8String, dir.UTF8String', s)


if __name__ == '__main__':
    unittest.main(verbosity=2)
