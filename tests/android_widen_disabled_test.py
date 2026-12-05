#!/usr/bin/env python3
"""Android real pack rewrite: generic widening never instruments candidate instructions (Android uses community widescreen patches only, 维护者 12-05)."""
import ast
import contextlib
import importlib.util
import io
import json
import re
import struct
import tempfile
import unittest
from unittest import mock
from pathlib import Path

ROOT=Path(__file__).resolve().parents[1]
spec=importlib.util.spec_from_file_location('android_make_pack', ROOT/'android/tools/make_pack.py')
pack=importlib.util.module_from_spec(spec);spec.loader.exec_module(pack)


def synthetic_nso(path):
    # Same valid AArch64 instruction shapes and FDE framing as widen_aspcap_test.
    code=[0x52838e48,0x72a800e8,0x1e270101,0x52838e49,0x72a800e9,0xb9000909,
          0x528aaaaa,0x72a802aa,0x1e270142,0xd65f03c0]
    text=bytearray(0x1000);struct.pack_into('<II',text,0,0x14000040,0x1000);struct.pack_into('<%dI'%len(code),text,0x100,*code)
    ro=bytearray(0x1000);eh,ef=0x100,0x200
    struct.pack_into('<4sIIIii',ro,0,b'MOD0',0,0,0,eh,eh+0x20)
    struct.pack_into('<BBBBiIii',ro,eh,1,0x1b,0x03,0x3b,(0x1000+ef)-(0x1000+eh+4),1,0x100-(0x1000+eh),(0x1000+ef+0x18)-(0x1000+eh))
    cie=struct.pack('<II',0x14,0)+bytes([1])+b'zR\0'+bytes([4,0x78,30,1,0x1b])+bytes(7)
    ro[ef:ef+0x18]=cie;f=0x1000+ef+0x18
    struct.pack_into('<IIii',ro,ef+0x18,0x10,(f+4)-(0x1000+ef),0x100-(f+8),4*len(code))
    data=bytes(0x1000);header=bytearray(0x100);header[:4]=b'NSO0'
    for k,(off,seg) in enumerate(((0,text),(0x1000,ro),(0x2000,data))):
        struct.pack_into('<III',header,0x10+0x10*k,0x100+0x1000*k,off,len(seg));struct.pack_into('<I',header,0x60+4*k,len(seg))
    header[0x40:0x50]=bytes(range(16));path.write_bytes(header+text+ro+data)

class AndroidWidenDisabled(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.addCleanup(self.tmp.cleanup)
        self.root=Path(self.tmp.name);self.exefs=self.root/'exefs';self.exefs.mkdir()
        synthetic_nso(self.exefs/'main');(self.exefs/'main.npdm').write_bytes(b'fixture')
        self.out=self.root/'out'
    def rewrite(self, caps):
        (self.root/'s2a_caps.tsv').write_text(caps)
        stream=io.StringIO()
        with contextlib.redirect_stdout(stream):pack.rewrite(str(self.exefs),str(self.out))
        return stream.getvalue()
    def test_disabled_cannot_instrument_candidates(self):
        log=self.rewrite('plat\tandroid\nwiden\t0\n')
        self.assertFalse((self.out/'main.widen.tsv').exists(), 'widen=0 must not emit or instrument candidate table')
        match=re.search(r'rewrite main: main (\{[^}]*\})',log)
        self.assertIsNotNone(match, f'actual rewriter must expose module counters: {log!r}')
        counters=ast.literal_eval(match.group(1))
        self.assertEqual(counters, {}, f'unexpected rewrite counters: {counters}')
        self.assertRegex(log, r'patch 0\b.*slot_refs 0\b')
    def test_old_enabled_manifest_still_not_instrumented(self):
        # 安卓只用社区宽屏补丁（维护者 12-05）：旧口径清单 widen=1 也不扫描、不插桩，同 widen=0 的计数；打一行黄按 0 出、不拦
        log=self.rewrite('plat\tandroid\nwiden\t1\n')
        self.assertTrue((self.out/'main.patched.bin').is_file())
        self.assertEqual(sorted(p.name for p in self.out.glob('*.widen.tsv')), [], 'widen=1 must not emit a candidate table on Android')
        match=re.search(r'rewrite main: main (\{[^}]*\})',log)
        self.assertIsNotNone(match, f'actual rewriter must expose module counters: {log!r}')
        self.assertEqual(ast.literal_eval(match.group(1)), {}, 'widen=1 must not instrument candidate instructions')
        self.assertRegex(log, r'patch 0\b.*slot_refs 0\b')
        self.assertEqual(log.count('【黄】旧口径清单（widen=1），安卓只用社区宽屏补丁，按 0 出'), 1)
        nacp = self.root / 'control.nacp'
        data = bytearray(0x4000); data[:9] = b'Synthetic'; struct.pack_into('<Q', data, 0x3038, 0x0100000000001000); nacp.write_bytes(data)
        packaged = self.root / 'packed'
        pack.write_pack(str(packaged), [('modules', str(self.out)), ('ctl/control.nacp', str(nacp))])
        self.assertNotIn('widen', (packaged / 'index.tsv').read_text())
        artifact = json.loads((packaged / 'game-build-artifact.json').read_text())
        self.assertEqual([m['name'] for m in artifact['modules']], ['main'])
        self.assertNotIn('widen', artifact['modules'][0])

    def test_root_widen_tables_not_packaged(self):
        # 产物根里的宽屏三张表（含安卓验证行的 widen_verified.tsv）不进安卓包（维护者 12-05）
        root=self.root/'proot'; stage=self.root/'pstage'/'modules'
        for d in ('exefs','romfs','ctl'): (root/d).mkdir(parents=True)
        (root/'exefs/main.npdm').write_bytes(b'x'); (root/'ctl/control.nacp').write_bytes(b'x')
        (root/'s2a_caps.tsv').write_text('plat\tandroid\nwiden\t0\t# x\n')
        tables=('widen_enable.handheld.tsv','widen_full.docked.tsv','widen_verified.tsv')
        (root/tables[0]).write_text('main\t0x10\tmovz\t1\n'); (root/tables[1]).write_text('1\n')
        (root/tables[2]).write_text('0100000000000F00\t'+'a'*32+'\tmk7\tandroid\t2026-11-01\tx\n')
        stage.mkdir(parents=True)
        with mock.patch.object(pack,'rewrite',return_value=None), mock.patch.object(pack,'stage_address_requirements',return_value='n'), \
             mock.patch.object(pack,'stage_system_data',return_value=None):
            entries=pack.entries_from_root(str(root),str(stage))
        self.assertEqual(sorted(p.name for p in stage.iterdir()), [], 'widen tables copied into Android modules/')
        self.assertEqual([n for n,_ in entries if 'widen' in n], [])
        self.assertIn(('modules',str(stage)), entries)

    def test_invalid_or_duplicate_capability_fails_closed(self):
        for caps in ('plat\tandroid\n','plat\tandroid\nwiden\t0\nwiden\t1\n','plat\tandroid\nwiden\tbad\n','plat\tapple\nwiden\t0\n'):
            with self.subTest(caps=caps):
                with self.assertRaisesRegex(SystemExit,'红'):self.rewrite(caps)
                self.assertFalse((self.out/'main.patched.bin').exists())

if __name__=='__main__':unittest.main(verbosity=2)
