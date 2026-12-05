#!/usr/bin/env python3
"""「打安卓包」这一步的进度（12-05）：第一次出安卓包时这一步开头 6–15 秒整单进度不动。
  make_pack.py 拷资源 + 算摘要报字节计数「打包游戏资源」，报到的总数 = 包里 index.tsv 各行字节数之和；
  package.announce 进本步就把本步会出现的计数各报一行 0（打包游戏资源、写单一 IMG、步序计数「打安卓包」k/7）；
  三个名字与写端 / 里程碑标签逐字相同，整单进度（pack/jobs/overall.py）按本步各计数平均：拷完资源后本步 1/3，不会一下到顶再停住。
"""
import importlib.util
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import unittest.mock

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / 'pack/jobs'))
import milestones   # noqa: E402
from overall import Overall, STEP_CAP   # noqa: E402

spec = importlib.util.spec_from_file_location('android_package_for_progress', ROOT / 'pack/targets/android/package.py')
package = importlib.util.module_from_spec(spec)
spec.loader.exec_module(package)


def lines(path):
    return [line.rstrip('\n').split('\t')[1:] for line in Path(path).read_text(encoding='utf-8').splitlines()]


class PackProgressTest(unittest.TestCase):
    def test_make_pack_reports_copied_bytes(self):
        with tempfile.TemporaryDirectory() as tmp:
            out, progress = Path(tmp) / 'p', Path(tmp) / 'progress.tsv'
            subprocess.run([sys.executable, str(ROOT / 'android/tools/make_pack.py'), str(out), '--synthetic'],
                           check=True, capture_output=True, env={**os.environ, 'S2A_PROGRESS': str(progress)})
            index = sum(int(row.split('\t')[1]) for row in (out / 'index.tsv').read_text(encoding='utf-8').splitlines())
            rows = [r for r in lines(progress) if r[0] == package.COPY_STAGE]
            self.assertTrue(rows, '没有「打包游戏资源」计数行')
            self.assertEqual(rows[0][1], '0')
            self.assertEqual(rows[-1], [package.COPY_STAGE, str(index), str(index)])
            self.assertGreaterEqual(index, 20)

    def test_announce_writes_zero_rows_first(self):
        with tempfile.TemporaryDirectory() as tmp:
            root, progress = Path(tmp) / 'root', Path(tmp) / 'progress.tsv'
            (root / 'romfs').mkdir(parents=True)
            (root / 'romfs' / 'a.bin').write_bytes(b'x' * 100)
            (root / 'b.bin').write_bytes(b'y' * 23)
            with unittest.mock.patch.dict(os.environ, {'S2A_PROGRESS': str(progress)}):
                steps = package.announce(package.load_img(), root)
                steps.step()
            self.assertEqual(lines(progress), [[package.COPY_STAGE, '0', '123'], [package.IMG_STAGE, '0', '123'],
                                               [package.STEP, '0', '7'], [package.STEP, '1', '7']])

    def test_names_match_writers_and_label(self):
        android = dict((m[0], m[1]) for m in milestones.MILESTONES)['android']
        self.assertEqual(package.STEP, android)
        self.assertIn(f"COPY_STAGE = '{package.COPY_STAGE}'", (ROOT / 'android/tools/make_pack.py').read_text(encoding='utf-8'))
        self.assertIn(f"Ticker('{package.IMG_STAGE}'", (ROOT / 'pack/img.py').read_text(encoding='utf-8'))
        steps = (ROOT / 'pack/targets/android/package.py').read_text(encoding='utf-8').count('steps.step()')
        self.assertEqual(steps, package.PHASES)

    def test_overall_moves_inside_step(self):
        o = Overall()
        o.plan([{'id': 'unpack', 'label': '解包'}, {'id': 'android', 'label': package.STEP}])
        o.feed('progress', 0, 'android', updates=[(package.COPY_STAGE, 0, 500), (package.IMG_STAGE, 0, 500), (package.STEP, 0, 7)])
        after_copy = o.feed('progress', 1, 'android', updates=[(package.COPY_STAGE, 500, 500), (package.STEP, 1, 7)])
        self.assertAlmostEqual(after_copy, round((1 + (1 + 0 + 1 / 7) / 3) / 2, 4))
        self.assertLess(after_copy, (1 + STEP_CAP) / 2)


if __name__ == '__main__':
    unittest.main()
