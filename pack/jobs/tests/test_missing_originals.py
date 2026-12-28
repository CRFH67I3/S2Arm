"""原件不在时还能不能出包（N52 / N53）：留着的解包能用就不报缺文件；同一个文件只报一次；catalog 给界面逐个文件的结构化数据。全是合成文件。"""
import os
import subprocess
import sys
import unittest
from unittest import mock

from jobcase import JobCase, ROOT
from core import atomic
import build
import library

GID = "0100000000001000"


class MissingOriginals(JobCase):
    def package(self, kind):
        tid = {"base": GID, "update": GID[:-3] + "800", "dlc": GID[:-4] + "2001"}[kind]
        return dict(titleId=tid, baseId=GID, type=kind, version=1 if kind == "update" else 0, display="1.0.0", size=64, sha256="a" * 64,
                    path="", name="示例冒险", guestIsa="aarch64")

    def game(self, gid, packages):
        return dict(id=gid, name="示例冒险", display="1.0.0", packages=packages, hidden=False)

    def packed_game(self, programs=None, gone=("base",)):
        """本体、更新、DLC 各一个文件，gone 里的不在；解包和快照照真的写好"""
        packages = []
        for n, kind in enumerate(("base", "update", "dlc")):
            src = self.root / "drive" / f"{kind}；1.nsp"
            src.parent.mkdir(exist_ok=True)
            if kind not in gone: src.write_bytes(b"x" * 64)
            packages.append(dict(self.package(kind), path=str(src), sha256=str(n + 1) * 64))
        game = self.game(GID, packages)
        atomic(self.c.library / "catalog.json", dict(schema=1, games=[game]))
        extract = build.shared_dir(self.c, game) / "extract"
        (extract / "exefs").mkdir(parents=True)
        (extract / "exefs/main").write_bytes(b"m" * 100)
        (extract / "aoc.tsv").write_text("idx\n1\n")
        (extract / "unpack.tsv").write_text(f"title_id\t{GID}\n" + (f"programs\t{programs}\n" if programs else ""))
        files = {f: [(extract / f).stat().st_size, ""] for f in ("exefs/main", "aoc.tsv", "unpack.tsv")}
        atomic(extract.parent / "extract-checkpoint.json", dict(inputIdentity=library.input_identity(game), files=files))
        return game, extract

    def test_kept_unpack_needs_no_original(self):
        game, extract = self.packed_game(gone=("base", "update", "dlc"))
        self.assertEqual(library.requirement_errors(self.c, game), [])
        self.assertEqual(library.catalog(self.c)["games"][0]["missingFiles"], [])
        (extract / "exefs/main").write_bytes(b"short")   # 解包不完整：照旧报
        self.assertEqual([e.code for e in library.requirement_errors(self.c, game)], ["input_missing"] * 3)

    def test_multi_program_still_needs_originals(self):
        game, _ = self.packed_game(programs=2)
        self.assertEqual([e.code for e in library.requirement_errors(self.c, game)], ["input_missing"])

    def test_require_game_reads_only_what_is_there(self):
        game, _ = self.packed_game(gone=("dlc",))
        self.c.keys.parent.mkdir(parents=True, exist_ok=True); self.c.keys.write_text("x")
        with mock.patch.object(library, "wait_readable") as wait:
            library.require_game(self.c, game)
        self.assertEqual([p.name for p in wait.call_args[0][1]], ["base；1.nsp", "update；1.nsp"])

    def test_one_file_reported_once(self):
        gone = str(self.root / "drive/all.xci")
        game = self.game(GID, [dict(self.package(k), path=gone) for k in ("base", "update", "dlc")])
        self.assertEqual(len(library.requirement_errors(self.c, game)), 1)
        self.assertEqual([f["name"] for f in library.missing_files(self.c, game)], ["all.xci"])

    def test_volume(self):
        volumes = self.root / "Volumes"; (volumes / "Here").mkdir(parents=True)
        with mock.patch.object(os.path, "ismount", side_effect=lambda p: str(p) == str(volumes / "Here")):
            for path, want in ((volumes / "Here/a/g.nsp", ("Here", True)), (volumes / "Games/g.nsp", ("Games", False)),
                               (self.root / "g.nsp", ("", True)), (volumes, ("", True))):
                with self.subTest(path=path.name): self.assertEqual(library.source_volume(path, volumes), want)

    def test_mac_pack_takes_dlc_from_the_unpack(self):
        # 原件不全：产物根里没有追加内容 → 带 S2A_SEED_AOC 重新播种；交给刷新链的原件目录是空的，不给还在的那几个
        game, extract = self.packed_game(gone=("dlc",))
        self.assertTrue(build.lacks_dlc(self.root / "no-root", extract))
        (self.root / "root").mkdir(); (self.root / "root/aoc.tsv").write_text("idx\n")
        self.assertFalse(build.lacks_dlc(self.root / "root", extract))
        stage = self.root / "src"
        library.stage_sources(self.c, [], stage)
        self.assertEqual(list(stage.iterdir()), [])

    @unittest.skipUnless(sys.platform == "darwin", "产物根按 macOS 克隆")
    def test_reseeding_brings_dlc_into_an_existing_root(self):
        # 真跑 seed_root.sh：先照平常播（不带追加内容），再带 S2A_SEED_AOC 播同一个标签
        _, extract = self.packed_game()
        (extract / "aoc/1").mkdir(parents=True); (extract / "aoc/1/d.bin").write_bytes(b"DLC")
        roots = self.root / "roots"
        env = dict(os.environ, S2A_ROOTS=str(roots), S2A_ROOTS_SHARED=str(self.root / "none"), S2A_ROOTS_PRIV=str(self.root / "priv"))
        def seed(**extra):
            subprocess.run(["bash", str(ROOT / "pack/seed_root.sh"), GID, "import-key", str(extract)], env=dict(env, **extra), check=True, capture_output=True)
            return build.layout.current_root(self.c, roots / (GID + build.layout.CURRENT))
        self.assertTrue(build.lacks_dlc(seed(), extract))
        root = seed(S2A_SEED_AOC="1")
        self.assertFalse(build.lacks_dlc(root, extract))
        self.assertEqual((root / "aoc/1/d.bin").read_bytes(), b"DLC")


if __name__ == "__main__":
    unittest.main()
