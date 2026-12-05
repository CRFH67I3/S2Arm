#!/usr/bin/env python3
"""Exercise Android's real rewrite entry with a controlled rewriter.

安卓只用社区宽屏补丁（维护者 12-05）：清单 widen=0 / widen=1（旧口径）都不跑宽屏候选扫描、改写器只收 4 个参数（不收点表）；
widen=1 打一行【黄】按 0 出、不拦。期望手写：改写器命令 = ['rewriter', <exefs/main>, <staging>, 'main']。"""
import contextlib
import importlib.util
import io
from pathlib import Path
from types import SimpleNamespace
from unittest import mock
import tempfile

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('make_pack', ROOT / 'android/tools/make_pack.py')
pack = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pack)


def run_case(value):
    with tempfile.TemporaryDirectory(prefix='android-widen-test-') as temp:
        root = Path(temp)
        exefs, out = root / 'exefs', root / 'out'
        exefs.mkdir()
        (exefs / 'main').write_bytes(b'synthetic')
        (exefs / 'main.npdm').write_bytes(b'synthetic')
        (root / 's2a_caps.tsv').write_text('plat\tandroid\nwiden\t' + value + '\n')
        scans, rewritten = [], []

        def invoke(args, **kwargs):
            if any('wide_scan' in str(a) for a in args):
                scans.append(args)   # 反证用：真去扫就照常出一张合法点表，让后面「不许扫描 / 不许收点表」的判据来判红
                Path(args[-1]).write_text('模块\t偏移\t种类\t证据\nmain\t0x1234\tf2w\ttest\n')
                return SimpleNamespace(returncode=0, stdout='', stderr='')
            rewritten.append([str(a) for a in args])
            for suffix in ('sites.tsv', 'gaps.tsv'):
                (out / ('main.' + suffix)).write_text('')
            return SimpleNamespace(returncode=0, stdout='', stderr='')

        stream = io.StringIO()
        with mock.patch.object(pack, 'rewrite_command', return_value=['rewriter']), \
             mock.patch.object(pack, 'validate_module'), mock.patch.object(pack.subprocess, 'run', side_effect=invoke), \
             contextlib.redirect_stdout(stream):
            pack.rewrite(str(exefs), str(out))
        log = stream.getvalue()
        assert not scans, f'widen={value}: 安卓不许跑宽屏候选扫描：{scans}'
        assert rewritten == [['rewriter', str(exefs / 'main'), str(out), 'main']], f'widen={value}: 改写器参数不对（不许收点表）：{rewritten}'
        assert not list(out.glob('*.widen.tsv')), f'widen={value}: 产物里有宽屏点表'
        yellow = '【黄】旧口径清单（widen=1），安卓只用社区宽屏补丁，按 0 出'
        if value == '1':
            assert log.count(yellow) == 1, f'widen=1 要打一行黄：{log!r}'
        else:
            assert yellow not in log, f'widen=0 不该打旧口径黄：{log!r}'
    print('widen=' + value, 'PASS')


for case in ('0', '1'):
    run_case(case)
