#!/usr/bin/env python3
"""pack/jobs/core.clone_tree：真机测试链收资源包（ipa.adopt_product）把整棵资源包克隆进游戏库。
期望手写：内容、相对路径与源一致；源里有软链时逐文件跟随软链拷成实体（同改前 copytree 的口径），不把软链原样留进游戏库"""
import os
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "pack" / "jobs"))
import core  # noqa: E402


def tree(root):
    return {p.relative_to(root).as_posix(): (p.is_symlink(), p.read_bytes() if p.is_file() else None) for p in sorted(Path(root).rglob("*"))}


class CloneTree(unittest.TestCase):
    def setUp(self):
        self.td = tempfile.TemporaryDirectory(); self.d = Path(self.td.name)
        src = self.d / "src"; (src / "shaders/direct/pipelines").mkdir(parents=True)
        for i in range(300): (src / f"shaders/direct/pipelines/{i:04d}.bin").write_bytes(bytes([i % 256]) * (i + 1))
        (src / "index.tsv").write_text("a\t1\tx\n"); (src / "空.bin").write_bytes(b"")
        self.src = src

    def tearDown(self): self.td.cleanup()

    def test_whole_tree_arrives_with_same_bytes(self):
        whole = core.clone_tree(self.src, self.d / "out")
        self.assertEqual(tree(self.d / "out"), tree(self.src))
        if sys.platform == "darwin":   # Mac 临时目录在 APFS 系统卷上：整棵一次克隆成
            self.assertTrue(whole)

    def test_symlink_in_source_is_copied_as_content(self):
        (self.d / "outside.bin").write_bytes(b"real")
        os.symlink(self.d / "outside.bin", self.src / "link.bin")
        self.assertFalse(core.clone_tree(self.src, self.d / "out"))
        got = self.d / "out" / "link.bin"
        self.assertFalse(got.is_symlink()); self.assertEqual(got.read_bytes(), b"real")

    @unittest.skipUnless(sys.platform == "darwin", "整棵克隆只在 Mac APFS 上")
    def test_same_volume_clone_takes_no_new_blocks(self):
        # 12-09：收资源包（ipa.adopt_product）同盘必须克隆、不占新块（26 GB 的镜像整份复制会把测试数据盘写满）。
        #   期望（手写）：256 MiB 的资源包整棵克隆，卷上可用空间少不到 32 MiB；同一把尺子量一次整份复制（shutil.copytree）要少 ≥ 192 MiB，证明尺子量得出
        big = self.src / "romfs.img"
        with open(big, "wb") as f:
            for _ in range(256): f.write(os.urandom(1 << 20))
        os.sync()
        def free(): os.sync(); st = os.statvfs(self.d); return st.f_bavail * st.f_frsize
        a = free(); whole = core.clone_tree(self.src, self.d / "clone"); b = free()
        import shutil
        shutil.copytree(self.src, self.d / "copy"); c = free()
        self.assertGreaterEqual(b - c, 192 << 20, "整份复制没量出来：可用空间读数不可靠，本条不作数")
        self.assertLess(a - b, 32 << 20, f"同卷克隆占了 {(a - b) >> 20} MiB 新块")
        self.assertTrue(whole)
        self.assertEqual((self.d / "clone/romfs.img").read_bytes()[:4096], big.read_bytes()[:4096])

if __name__ == "__main__":
    unittest.main()
