#!/usr/bin/env python3
"""门禁覆盖：pack/onphone/phone_pack.py pack/ns2_nup.py pack/ns2_dump.py
手机出包认 Switch 2 的 NUP 容器（D-QFAK / D-JZMT：原先认游戏段一律交读取器 --inspect，读取器不认 NUP，玩家看到「分区表坏了」）。
真跑 phone_pack 的认游戏与解包两段，起子进程的全部入口先禁掉（同 iOS：inproc.ban_subprocess），原生库换成桩：
  桩的 --inspect 照真库对 NUP 的回法退 1、写那句 2002-4644（改前的路径会撞上它）；--romfs-image 记下清单、写一份占位镜像（镜像内容另由 tests/ns2_nup_test.py ⑪ 核）。
期望（按写进合成容器的内容手写，不跑被测实现反推）：
  ① 认游戏：程序号 = 合成程序号，名字 / 显示版本 = 控制分区里写的「测试游戏」/「1.0.2」，没碰读取器 --inspect；
     程序位数经原生库 --npdm-isa 问 1 次（NUP 元数据里没有；原先 guestIsa 留 unknown，source_pick 报「unknown 程序，只跑 AArch64」）
  ② 解包：extract/exefs/main.npdm 的程序号 = 合成值；建镜像经原生库桩 1 次，清单里 a.bin 取最新更新那份（来源偏移指向「upd-a」）；起子进程 0 次
选错文件（D-R566：玩家把 prod.keys 当游戏选了，看到的也是「分区表坏了」）：
  ③ 选的是密钥文件（合成 prod.keys：「名字 = 十六进制」行，值全是假数）→ 认游戏段报「这是密钥文件，请选游戏文件（xci / nsp / nup）」，不交读取器
  ④ 选的是别的不是游戏的文件（随便的二进制）→ 读取器照真库退 1 报 2002-4644，玩家看到「不是游戏文件…请选游戏文件（xci / nsp / nup）」，不出现「分区表坏了」"""
import json, os, struct, sys, tempfile, types, unittest
from pathlib import Path
R = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(R / "tests"), str(R), str(R / "pack/onphone")]
from nup_fixture import build, npdm
import inproc
import shader_build as SB
import phone_pack as PP
import driver as DRV

APP = 0x04000000AAAA0000   # 合成程序号：不撞 graphics/nvn/games 里真游戏的版本表
NACP = bytearray(0x4000)
NACP[0:len("测试游戏".encode())] = "测试游戏".encode()   # ApplicationTitle[0].Name（美式英语槽）
NACP[0x3060:0x3065] = b"1.0.2"                          # DisplayVersion
struct.pack_into("<Q", NACP, 0x3070, APP + 0x1000)      # AddOnContentBaseId
REAL_INSPECT_ERR = "【原因 source】x.nup 既不是卡带镜像（0x100 处没有 HEAD）也不是安装包（PFS0），或分区表坏了：ResultFsPartitionSignatureVerificationFailed (2002-4644)\n"


class Red(Exception):
    pass


class OnPhoneNup(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        inproc.ban_subprocess()   # 之后谁想起进程当场抛 SubprocessBanned（同手机上）

    def setUp(self):
        self.t = tempfile.TemporaryDirectory(); d = Path(self.t.name); self.j = d / "job"; (self.j / "out").mkdir(parents=True)
        self.src = d / "测试游戏 [04000000aaaa0000][v131072].nup"
        build(str(self.src), [
            (0, APP, 0, 0, {"main": b"\x01" * 300, "main.npdm": npdm(APP)}, {"a.bin": b"base-a"}, {}),
            (1, APP | 0x800, 131072, 0, {"main": b"\x02" * 500, "main.npdm": npdm(APP)}, {"a.bin": b"upd-a"}, {2: bytes(NACP)}),
        ])
        self.calls, self.lists = calls, lists = [], []
        pre, env = SB.preflight_prebuilt, SB.prebuilt_env
        SB.preflight_prebuilt, SB.prebuilt_env = (lambda *a: None), (lambda *a: None)
        self.addCleanup(lambda: (setattr(SB, "preflight_prebuilt", pre), setattr(SB, "prebuilt_env", env), self.t.cleanup()))

        def nx_unpack(args, out, err=None):
            args = [str(x) for x in args]; calls.append(args)
            if "--inspect" in args:   # 真库对 NUP：认不出，退 1
                Path(err or out).write_text(REAL_INSPECT_ERR, encoding="utf-8"); return 1
            if args[0] == "--npdm-isa":   # 真库打印 aarch64 / aarch32 / unknown（pack/nx_unpack/Inspect.cs NpdmIsa）；桩核拿到的是容器里的 NPDM
                self.assertEqual(struct.unpack_from("<Q", Path(args[1]).read_bytes(), 0x90)[0], APP)
                Path(out).write_text("aarch64\n", encoding="utf-8"); return 0
            if args[0] == "--romfs-image":
                lists.append(Path(args[1]).read_text(encoding="utf-8")); Path(args[2]).write_bytes(b"ROMFS-STUB")
                Path(out).write_text("🟢 RomFS 镜像（桩）\n", encoding="utf-8")
                if err and err != out:
                    Path(err).write_text("", encoding="utf-8")
                return 0
            Path(err or out).write_text(f"桩不认得 {args}\n", encoding="utf-8"); return 2

        def py(script, *a, env=None, stderr=None, **k):   # 同手机：脚本在本进程里跑（inproc.run_py），不起子进程
            return inproc.run_py(str(R / script), [str(x) for x in a], env=env)
        D = types.SimpleNamespace(py=py, Red=Red, say=lambda *a: None, clear_dir=DRV.clear_dir,
                                  tail=lambda p: (Path(p).read_text(encoding="utf-8", errors="replace").strip().splitlines() or [""])[-1])
        st = PP.Stages.__new__(PP.Stages)
        st.D, st.nat, st.sub, st.chk = D, types.SimpleNamespace(nx_unpack=nx_unpack), (lambda *a: None), (lambda: None)
        self.st = st

    def req(self):
        return {"job": str(self.j), "keys": "k", "srcs": [str(self.src)]}

    def test_identify_and_unpack_nup(self):
        r = self.st.identify(self.req())
        self.assertEqual((r["gid"], r["name"], r["version"], r["unused"]), (f"{APP:016X}", "测试游戏", "1.0.2", []))
        self.assertEqual([c for c in self.calls if "--inspect" in c], [])
        self.assertEqual(sum(1 for c in self.calls if c[0] == "--npdm-isa"), 1)
        self.st.unpack(self.req())
        x = self.j / "out/extract"
        npd = (x / "exefs/main.npdm").read_bytes()
        self.assertEqual(struct.unpack_from("<Q", npd, 0x90)[0], APP)
        self.assertEqual(len(self.lists), 1)
        row = next(l.split("\t") for l in self.lists[0].splitlines() if l.split("\t")[0] == "a.bin")
        off, size = int(row[3]), int(row[4])
        with open(self.src, "rb") as f:
            f.seek(off); self.assertEqual(f.read(size), b"upd-a")
        self.assertEqual(inproc.ATTEMPTS, [])

    def test_keys_file_says_so(self):
        keys = Path(self.t.name) / "prod.keys"
        keys.write_text("; 合成样本，值全是假数\nheader_key = " + "00" * 32 + "\nkey_area_key_application_00 = " + "11" * 16
                        + "\ntitlekek_00 = " + "22" * 16 + "\n", encoding="utf-8")
        with self.assertRaises(Red) as cm:
            self.st.identify({"job": str(self.j), "keys": "k", "srcs": [str(keys)]})
        self.assertIn("这是密钥文件，请选游戏文件（xci / nsp / nup）", str(cm.exception))
        self.assertEqual([c for c in self.calls if "--inspect" in c], [])

    def test_other_file_not_partition_broken(self):
        junk = Path(self.t.name) / "照片.bin"
        junk.write_bytes(bytes(range(256)) * 64)
        with self.assertRaises(Red) as cm:
            self.st.identify({"job": str(self.j), "keys": "k", "srcs": [str(junk)]})
        msg = str(cm.exception)
        self.assertIn("照片.bin 不是游戏文件", msg)
        self.assertIn("请选游戏文件（xci / nsp / nup）", msg)
        self.assertNotIn("分区表坏了", msg)


if __name__ == "__main__":
    unittest.main()
