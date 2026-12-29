#!/usr/bin/env python3
"""安卓包内能力清单的 gl_guest 行（#3594）：android/tools/make_pack.py caps_with_gl 把出包对图形接口的结论（graphics/nvn/tools/gfx_api.py
manifest_line，与出包分流同一判法）追加进进包的 s2a_caps.tsv，安卓运行时直接认它。期望值手写，不由实现推出。"""
import importlib.util
import os
from pathlib import Path
import sys
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('make_pack', REPO / 'android/tools/make_pack.py')
pack = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pack)
sys.path.insert(0, str(REPO / 'graphics/nvn/tools'))
import gfx_api  # noqa: E402

CAPS = 'plat\tandroid\n# 包内能力清单\nwiden\t0\t# 16:9\nfps60\t0\t# 原帧率\ndirect\t1\t# 直连可用\n'
# #3594 那款 main 的真实判定输入（12-29 读 0.8.5 出的包的 main 动态符号表与映像）：导入 nvnBootstrapLoader / eglCreateWindowSurface /
#   eglGetProcAddress，glShaderSource 只是名字串（不导入），37 段 #version
REAL_3594 = {'egl_window': True, 'egl_ctx': False, 'gl_source': True, 'glsl_main': 37, 'glsl_romfs': 0, 'nvn': True, 'vk': 0,
             'vk_lookup': None, 'egl_proc': True, 'gl_driver': None}


class CapsGlGuestTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        self.root = self.dir / 'root'
        (self.root / 'exefs').mkdir(parents=True)
        self.out = self.dir / 'stage'
        self.out.mkdir()
        self.seen = []
        keep = gfx_api.features
        self.addCleanup(setattr, gfx_api, 'features', keep)

    def run_caps(self, features, caps=CAPS):
        def fake(exefs, romfs=None):
            self.seen.append((exefs, romfs))
            return features
        gfx_api.features = fake
        src = self.root / 's2a_caps.tsv'
        src.write_text(caps, encoding='utf-8')
        got = pack.caps_with_gl(str(self.root), str(src), str(self.out))
        return Path(got), Path(got).read_text(encoding='utf-8')

    def test_gl_title_gets_gl_guest_1(self):
        path, text = self.run_caps(REAL_3594)
        self.assertEqual(path, self.out / 's2a_caps.tsv')
        self.assertTrue(text.startswith(CAPS), '原清单逐字保留在前')
        self.assertEqual(text[len(CAPS):], 'gl_guest\t1\t# gfx_api.py 判 gl：main 导入 eglCreateWindowSurface、有 glShaderSource、'
                                           '带 GLSL 源码（main 里 37 处 #version）\n')
        self.assertEqual(self.seen, [(str(self.root / 'exefs'), str(self.root / 'romfs'))], '判法读本产物根的 exefs / romfs')

    def test_nvn_title_gets_gl_guest_0(self):
        _, text = self.run_caps(dict(REAL_3594, egl_window=False))   # 不建 EGL 窗口：NVN 款
        self.assertEqual(text, CAPS + 'gl_guest\t0\t# gfx_api.py 判 nvn：main 导入 nvnBootstrapLoader\n')

    def test_unknown_writes_no_line(self):
        _, text = self.run_caps(None)   # main 不是 NSO：判不出 → 不写，运行时照旧现场判
        self.assertEqual(text, CAPS)

    def test_stale_line_replaced_and_lf_ending_kept(self):
        _, text = self.run_caps(REAL_3594, CAPS + 'gl_guest\t0\t# 旧结论\n')
        self.assertEqual(text.count('gl_guest\t'), 1)
        self.assertIn('gl_guest\t1\t', text)
        _, text = self.run_caps(REAL_3594, CAPS.rstrip('\n'))   # 原清单末行没有换行：不能粘成一行
        self.assertIn('直连可用\ngl_guest\t1\t', text)

    def test_overwrites_recaps_output_in_place(self):
        # 带社区补丁出包时 recaps 已把清单写到 <staging 上一级>/s2a_caps.tsv，caps_with_gl 读写同一路径
        src = self.out / 's2a_caps.tsv'
        src.write_text(CAPS, encoding='utf-8')
        gfx_api.features = lambda exefs, romfs=None: REAL_3594
        got = pack.caps_with_gl(str(self.root), str(src), str(self.out))
        self.assertEqual(Path(got).read_text(encoding='utf-8').count('\n'), CAPS.count('\n') + 1)


if __name__ == '__main__':
    unittest.main()
