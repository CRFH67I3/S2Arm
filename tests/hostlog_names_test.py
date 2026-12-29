# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""宿主日志里不是密钥的键（着色器键、管线键、缓存键……）不叫 key= / *_key=：诊断脱敏的密钥名规则会把它们的值一律抹成 [REDACTED]。

安卓诊断（android/.../DiagnosticRedactor.java）没有 tools/redact.py 的「按确切名字放行 key」，D-M2E6 的 setshaders 行着色器键就这样丢了。
根修在源头改名，不放宽密钥名规则。这里从源码里取出每一处日志格式串原文，按格式占位填上合成值，
用关掉放行名单的共用脱敏（与安卓同一套名字规则）过一遍：整行原样保留才算过；改回 key= 就会被抹、本测试变红。
真密钥（key= / token= / *_key= / titlekey=）照抹。期望值都按这里写的规则手算，不跑被测的日志代码。
"""
from pathlib import Path
import re
import sys
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tools'))
import redact  # noqa: E402

# (源文件, 格式串所在行里唯一的锚点, 改名后的字段)
SITES = [
    ('graphics/nvn/gfx/nvn/hle_nvn.c', 'LOG("source %s: slot=%d stage=%d', 'shader'),
    ('graphics/nvn/gfx/nvn/nvn_mtl.m', 'PD("K %llu st%d', 'shader'),
    ('graphics/nvn/gfx/nvn/nvn_mtl.m', 'xv reader seen during probation', 'tag'),
    ('android/native/gfx_plat/nvk_shader.c', '"sep_fact_reject reason=', 'shader'),
    ('android/native/gfx_plat/nvk_shader.c', '"combo_fact_reject reason=', 'shader'),
    ('android/native/gfx_plat/nvk_shader.c', '"texture_pool_reject_program reason=', 'shader'),
    ('android/native/gfx_plat/nvk_shader.c', '"image_fact_reject reason=', 'shader'),
    ('android/native/direct/selection.c', '"[s2a] direct attempt finish:', 'impl'),
    ('android/native/direct/selection.c', '"direct attempt: cleared', 'impl'),
    ('android/native/direct/selection.c', '"direct attempt: pending check', 'impl'),
    ('android/native/nvn/backend_vulkan.c', '"%s#%d spv=%016llx', 'shader'),
    ('android/native/nvn/backend_vulkan.c', '"PSO 首用未命中', 'program'),
    ('compat/tree/src/Ryujinx.Graphics.Vulkan/S2APipelineDiagnostics.cs', '【红】建图形管线失败 #{n}', 'pipe'),
    ('compat/tree/src/Ryujinx.Graphics.Vulkan/S2APipelineDiagnostics.cs', '【红】程序未链接跳过 #{n}', 'pipe'),
    ('android/cs/video/McVp9Backend.cs', '"mc-vp9 outcome:', 'kf'),
    ('platform/apple/cs/video/VideoToolboxVp9Backend.cs', '"vt-vp9 outcome:', 'kf'),
    ('graphics/tools/direct/compiler/DirectShaderCompiler.cs', 'string.IsNullOrEmpty(key) ? "-"', 'req'),
    ('compat/tree/src/ARMeilleure/Translation/PTC/Ptc.cs', "'{cacheInfo.CacheKey}'", 'hash'),
    ('compat/tree/src/ARMeilleure/Translation/PTC/Ptc.cs', "'{CacheInfo.CacheKey}'", 'hash'),   # 两行
    ('compat/tree/src/ARMeilleure/Translation/PTC/PtcProfiler.cs', "'{_ptc.CacheInfo.CacheKey}'", 'hash'),   # 两行
    ('ios/cert_import.m', '[seen appendFormat:@"[%@', 'keywindow'),
    ('android/native/nvn/backend_vulkan_device_lost.inc', '"device-lost candidate role=', 'shader'),
    ('android/native/gfx_plat/nvk_gfx_canon_warm.inc', '"libpack_gfx_canon warm candidates=', 'skipped_bad_rows'),
    ('runtime/src/thread_wait_diag.inc', 'LOG("[等待诊断v1账]', 'objtab_overflow'),
]
LIT = re.compile(r'"((?:[^"\\\n]|\\.)*)"')
PRINTF = re.compile(r'%[-+ #0]*(?:\*|\d+)?(?:\.(?:\*|\d+))?(?:hh|h|ll|l|z|j|t)?[diouxXeEfgGsScpa@]')
SAMPLE = '1cdff916cd3c5dab'   # 合成的十六进制键：短于 32 位，不会被当成密钥材料


def lines_at(rel, anchor):
    """锚点所在的那几行源码（锚点必须在文件里只出现在同一处的行上）"""
    lines = (ROOT / rel).read_text(encoding='utf-8').splitlines()
    hits = [i for i, l in enumerate(lines) if anchor in l]
    return lines, hits


def sample_line(source_line):
    """把源码这一行里的字符串字面量拼起来、占位填合成值：printf 的 %… 与 C# 的 {…}（含 {x:fmt}）都换成 SAMPLE"""
    text = ''.join(LIT.findall(source_line)).replace('\\n', '')
    text = PRINTF.sub(SAMPLE, text.replace('%%', '%'))
    return re.sub(r'\{[^{}]*\}', SAMPLE, text)


class HostLogNamesTests(unittest.TestCase):
    def test_sites_found_once_and_renamed(self):
        for rel, anchor, name in SITES:
            with self.subTest(site=f'{rel}: {anchor}'):
                lines, hits = lines_at(rel, anchor)
                self.assertTrue(hits, '锚点不在源码里：日志句改了就同步这张表')
                for i in hits:
                    line = sample_line(lines[i])
                    self.assertRegex(line, rf'(?<![A-Za-z0-9_.-]){re.escape(name)}[ \t]*[:=]', line)

    def test_lines_survive_android_redaction(self):
        # 安卓脱敏器没有 key 放行名单：关掉放行，名字规则与安卓同一套。整行原样保留（键值没被抹）
        with patch.object(redact, 'ALLOWED_NAMES', frozenset()):
            for rel, anchor, _ in SITES:
                lines, hits = lines_at(rel, anchor)
                for i in hits:
                    line = sample_line(lines[i])
                    with self.subTest(site=f'{rel}: {anchor}'):
                        self.assertEqual(redact.redact_text(line, key_values=[], people=False), line)

    def test_real_secret_names_still_redacted(self):
        # 手算：这些名字是真密钥 / 凭据，值照抹（关掉放行名单 = 安卓口径；开着放行名单时 key= 由值规则兜底，见 redact_cases_test）
        with patch.object(redact, 'ALLOWED_NAMES', frozenset()):
            for raw, want in [(f'key={SAMPLE}', 'key=[REDACTED]'), ('token=abc123', 'token=[REDACTED]'),
                              (f'title_key={SAMPLE}', 'title_key=[REDACTED]'), (f'program_key={SAMPLE}', 'program_key=[REDACTED]'),
                              (f'titlekey={SAMPLE}', 'titlekey=[REDACTED]'), ("key: 'abc123'", "key: '[REDACTED]'")]:
                with self.subTest(raw=raw):
                    self.assertEqual(redact.redact_text(raw, key_values=[], people=False), want)


def emit():
    """--emit：每行一条从源码取出、填好合成值的日志行，给安卓脱敏器的 Java 用例（android/tests/diagnostics/run.sh）过真实安卓规则"""
    for rel, anchor, _ in SITES:
        lines, hits = lines_at(rel, anchor)
        for i in hits:
            print(sample_line(lines[i]))


if __name__ == '__main__':
    if sys.argv[1:] == ['--emit']:
        emit()
    else:
        unittest.main()
