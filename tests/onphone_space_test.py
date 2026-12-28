#!/usr/bin/env python3
"""门禁覆盖：pack/onphone/phone_pack.py
手机出包的空间（D-M2CN：0.13 秒报 disk_full，玩家只看到「解包失败：【原因 disk_full】」，出包前也没说要腾多少）。只提示、不拦，照样往下出。
  ① 识别段：选中文件的内容字节 + 1 GB 余量 比宿主给的「重要用途可用」大 → 结果带 space（need / free），不报红
  ② 够 → 不带 space；③ 宿主没给可用量（老宿主 / 读不到 = 0）→ 不带 space
  ④ 解包失败：报给玩家的话带 nx_unpack 那句有数字的红字（要多少 / 剩多少 / 还差多少）和分类码，不只末行的分类码
期望值手算：9 GB 本体 + 1 GB = 10 GB；可用 5 GB。"""
import json, sys, tempfile, types, unittest
from pathlib import Path
R = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(R), str(R / "pack/onphone")]
import subprocess, os
import shader_build as SB
import phone_pack as PP
import driver as DRV

A = "01AAAAAAAAAAA000"
GB = 1 << 30
INV = {"a.nsp": [dict(baseId=A, type="base", version=0, display="1.0.0", name="甲游戏", contentBytes=9 * GB, guestIsa="aarch64")]}
FULL = ["资源镜像：已写 3800 / 6208 MB（60%，20 秒，190.0 MB/s）",
        "🔴 空间不够：解出这款的资源要 6.1 GB，现在只剩 3.7 GB，还差 2.4 GB。腾出空间后再试；游戏文件没有坏，不用换",
        "【写满】/x/extract.tmp（盘「本机」）所在盘剩 3.7 GB，解出的游戏资源 要 6.1 GB",
        "【原因 disk_full】"]


class Red(Exception):
    pass


class Space(unittest.TestCase):
    def setUp(self):
        self.t = tempfile.TemporaryDirectory(); self.j = Path(self.t.name); (self.j / "out").mkdir()
        pre, env = SB.preflight_prebuilt, SB.prebuilt_env
        SB.preflight_prebuilt, SB.prebuilt_env = (lambda *a: None), (lambda *a: None)
        self.addCleanup(lambda: (setattr(SB, "preflight_prebuilt", pre), setattr(SB, "prebuilt_env", env), self.t.cleanup()))
        self.unpack_rc = 0

        def nx_unpack(args, out, err=None):
            args = [str(x) for x in args]
            if "--inspect" in args:
                Path(out).write_text(json.dumps({"packages": INV[Path(args[-1]).name]}), encoding="utf-8"); return 0
            Path(args[1]).mkdir(parents=True)
            Path(out).write_text("\n".join(FULL) + "\n" if self.unpack_rc else "ok\n", encoding="utf-8")
            return self.unpack_rc

        def py(script, *a, env=None, **k):
            p = subprocess.run([sys.executable, str(R / script), *map(str, a)], env={**os.environ, **(env or {})}, capture_output=True, text=True)
            return p.returncode, p.stdout
        D = types.SimpleNamespace(py=py, Red=Red, say=lambda *a: None, tail=DRV.tail, clear_dir=DRV.clear_dir)
        st = PP.Stages.__new__(PP.Stages)
        st.D, st.nat, st.sub, st.chk = D, types.SimpleNamespace(nx_unpack=nx_unpack), (lambda *a: None), (lambda: None)
        self.st = st

    def req(self, **k):
        return {"job": str(self.j), "keys": "k", "srcs": ["/d/a.nsp"], **k}

    def test_short_hints_not_blocks(self):
        r = self.st.identify(self.req(free=5 * GB))
        self.assertEqual(r["space"], {"need": 10 * GB, "free": 5 * GB})
        self.assertEqual(r["gid"], A)

    def test_enough_no_hint(self):
        self.assertNotIn("space", self.st.identify(self.req(free=20 * GB)))

    def test_no_free_from_host_no_hint(self):
        self.assertNotIn("space", self.st.identify(self.req()))
        self.assertNotIn("space", self.st.identify(self.req(free=0)))

    def test_unpack_full_says_numbers(self):
        self.st.identify(self.req(free=20 * GB))
        self.unpack_rc = 1
        with self.assertRaises(Red) as e:
            self.st.unpack(self.req(free=20 * GB))
        m = str(e.exception)
        self.assertIn("要 6.1 GB，现在只剩 3.7 GB，还差 2.4 GB", m)
        self.assertIn("【原因 disk_full】", m)
        self.assertNotIn("🔴", m)


if __name__ == "__main__":
    unittest.main()
