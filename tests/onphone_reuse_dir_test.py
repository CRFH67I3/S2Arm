#!/usr/bin/env python3
"""门禁覆盖：pack/onphone/driver.py pack/onphone/phone_pack.py pack/onphone/shader_build.py ios/onphone_verdict.m ios/onphone_verdict.h ios/onphone_pack.m ios/diagcollect.m tests/onphone_reuse_dir_test.py
手机出包「删掉上次留下的目录再复用」与日志留代（D-T47B）单测：python3 tests/onphone_reuse_dir_test.py（Mac，约 3 秒）
  ① driver.clear_dir：目录 / 文件 / 不存在都清掉；删不掉（子目录没有写权限）报 Red，原因里有路径。
     负对照：原写法 shutil.rmtree(ignore_errors=True) 同样情形不报错、悄悄留下半棵目录
  ② 源码结构：driver.py / phone_pack.py / shader_build.py 里不再有「rmtree(X, ignore_errors=True) 之后三行内又往 X 里建 / 改名 / 解包」。
     负对照：同一检查对修复前的 phone_pack.py 写法（内嵌样例）报出 2 处（对修复前的三个文件整份跑报 11 处：driver 5、phone_pack 4、shader_build 2）
  ③ s2a_opp_rotate（ios/onphone_verdict.m）：留 3 代时连轮 5 次，prev / prev2 / prev3 依次是第 4 / 3 / 2 次的内容、没有 prev4；目录同样轮；
     当前那份不存在时什么都不动
  ④ 留代数接线（源码结构）：pack.log / py.log / logs.last 三处都经 s2a_opp_rotate；diagcollect 按同一常量收 prev2 起各代
期望全部手写，不取自被测实现的输出。"""
import ctypes, os, pathlib, re, shutil, stat, subprocess, sys, tempfile, unittest

H = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(H / 'pack/onphone'))
sys.path.insert(0, str(H))
import driver as D  # noqa: E402

REUSE = re.compile(r'rmtree\(([\w.]+(?:\([^)]*\))?(?:\s*/\s*"[^"]*")?),\s*ignore_errors=True\)')


def reuse_hits(text):
    """rmtree(X, ignore_errors=True) 后三行内又往 X 里建目录 / 改名过来 / 解包 / 拷进去的行号（只删不复用的收尾不算）"""
    lines, hits = text.splitlines(), []
    for i, l in enumerate(lines):
        m = REUSE.search(l)
        if not m:
            continue
        x = m.group(1)
        after = '\n'.join(lines[i + 1:i + 4] + [l[m.end():]])
        if any(p in after for p in (f'{x}.mkdir(', f'({x} / "src").mkdir(', f'os.replace({x}', f'makedirs({x}', f'copytree(', f'({x} / rel)', f'nx_unpack([req["keys"], {x}', f'nx_unpack([a.keys, {x}')):
            hits.append(i + 1)
    return hits


OLD_PHONE_PACK = '''
        x = out / "extract"
        shutil.rmtree(x.with_suffix(".tmp"), ignore_errors=True)
        self.sub("解包", 0.0, 1.0)
        rc = self.nat.nx_unpack([req["keys"], x.with_suffix(".tmp"), "--aoc-index"], out / "logs/unpack.log")
        shutil.rmtree(x, ignore_errors=True)
        os.replace(x.with_suffix(".tmp"), x)
'''


class ClearDir(unittest.TestCase):
    def setUp(self):
        self.t = pathlib.Path(tempfile.mkdtemp())

    def tearDown(self):
        for d, _, _ in os.walk(self.t):
            os.chmod(d, stat.S_IRWXU)
        shutil.rmtree(self.t)

    def locked(self, name):
        p = self.t / name
        (p / 'sub').mkdir(parents=True)
        (p / 'sub' / 'f.bin').write_bytes(b'x')
        os.chmod(p / 'sub', stat.S_IRUSR | stat.S_IXUSR)   # 子目录不可写：里面的文件删不掉
        return p

    def test_clears(self):
        d = self.t / 'extract.tmp'; (d / 'a').mkdir(parents=True); (d / 'a' / 'b').write_text('x')
        f = self.t / 'kit'; f.write_text('x')
        D.clear_dir(d); D.clear_dir(f); D.clear_dir(self.t / 'missing')
        self.assertFalse(d.exists()); self.assertFalse(f.exists())

    def test_red_names_path(self):
        p = self.locked('extract.tmp')
        with self.assertRaises(D.Red) as cm:
            D.clear_dir(p)
        self.assertIn(str(p), str(cm.exception))
        self.assertIn('删不掉上次留下的 extract.tmp', str(cm.exception))

    def test_negative_control_old_pattern_silent(self):
        p = self.locked('old.tmp')
        shutil.rmtree(p, ignore_errors=True)   # 原写法：不报错
        self.assertTrue((p / 'sub' / 'f.bin').exists())   # 半棵还在，接着往里解包 / mkdir 才出一句没有路径的 io 错


class Structure(unittest.TestCase):
    def test_no_silent_reuse(self):
        for f in ('pack/onphone/driver.py', 'pack/onphone/phone_pack.py', 'pack/onphone/shader_build.py'):
            self.assertEqual(reuse_hits((H / f).read_text(encoding='utf-8')), [], f)

    def test_checker_negative_control(self):
        self.assertEqual(reuse_hits(OLD_PHONE_PACK), [3, 6])

    def test_rotate_wired(self):
        m = (H / 'ios/onphone_pack.m').read_text(encoding='utf-8')
        self.assertEqual(len(re.findall(r's2a_opp_rotate\(', m)), 3)
        self.assertIn('S2A_OPP_KEEP_JOBLOGS', m); self.assertEqual(m.count('S2A_OPP_KEEP_PACKLOG'), 2)
        self.assertNotIn('moveItemAtPath:last toPath:prev', m)
        c = (H / 'ios/diagcollect.m').read_text(encoding='utf-8')
        self.assertIn('S2A_OPP_KEEP_PACKLOG', c); self.assertIn('S2A_OPP_KEEP_JOBLOGS', c)
        self.assertIn('onphone_verdict.h', c)


class Rotate(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        t = tempfile.mkdtemp(); so = os.path.join(t, 'librot.dylib')
        subprocess.run(['clang', '-dynamiclib', '-O1', '-fobjc-arc', '-Wall', '-Wextra', '-Werror', str(H / 'ios/onphone_verdict.m'),
                        '-framework', 'Foundation', '-o', so], check=True)
        cls.L = ctypes.CDLL(so)
        cls.L.s2a_opp_rotate.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_int]
        cls.L.s2a_opp_rotate.restype = ctypes.c_int

    def rot(self, cur, prev, keep):
        return self.L.s2a_opp_rotate(str(cur).encode(), str(prev).encode(), keep)

    def test_file_generations(self):
        t = pathlib.Path(tempfile.mkdtemp()); cur = t / 'pack.log'; prev = t / 'pack.log.prev'
        got = []
        for i in range(1, 6):
            cur.write_text(f'第 {i} 单')
            got.append(self.rot(cur, prev, 3))
        self.assertEqual(got, [1, 2, 3, 3, 3])
        self.assertFalse(cur.exists())
        self.assertEqual((t / 'pack.log.prev').read_text(), '第 5 单')
        self.assertEqual((t / 'pack.log.prev2').read_text(), '第 4 单')
        self.assertEqual((t / 'pack.log.prev3').read_text(), '第 3 单')
        self.assertFalse((t / 'pack.log.prev4').exists())
        self.assertEqual(self.rot(cur, prev, 3), 3)   # 当前那份不存在：什么都不动
        self.assertEqual((t / 'pack.log.prev').read_text(), '第 5 单')

    def test_dir_generations(self):
        t = pathlib.Path(tempfile.mkdtemp()); last = t / 'logs.last'; prev = t / 'logs.prev'
        for i in range(1, 4):
            (last / 'out/logs').mkdir(parents=True)
            (last / 'out/logs/unpack.log').write_text(f'第 {i} 次')
            self.rot(last, prev, 8)
        self.assertEqual((t / 'logs.prev/out/logs/unpack.log').read_text(), '第 3 次')
        self.assertEqual((t / 'logs.prev3/out/logs/unpack.log').read_text(), '第 1 次')


if __name__ == '__main__':
    unittest.main(verbosity=1)
