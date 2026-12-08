# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
import os
import sys
import tempfile
import unittest
from contextlib import chdir
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from launchers.linux import bundle_runtime_linux as bundle  # noqa: E402


class ZstdLicenseTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.runtime = self.root / "Runtime"
        (self.runtime / "python").mkdir(parents=True)
        (self.runtime / "python/LICENSE.txt").write_text("Python license fixture\n", encoding="utf-8")

    def make_zstd(self, exe, version=bundle.LAYOUT_ZSTD):
        exe.parent.mkdir(parents=True, exist_ok=True)
        exe.write_text(f"#!/bin/sh\necho 'Zstandard CLI v{version}'\n", encoding="utf-8")
        exe.chmod(0o755)

    def assert_license_bundled(self, exe, license_file):
        self.make_zstd(exe)
        expected = b"Zstandard license fixture\n"
        license_file.write_bytes(expected)
        bundle.zstd(self.runtime, exe, {})
        bundle.licenses(self.runtime)
        self.assertEqual((self.runtime / "zstd/LICENSE").read_bytes(), expected)
        self.assertEqual((self.runtime / "licenses/Zstandard-LICENSE.txt").read_bytes(), expected)

    def test_source_root_license(self):
        source = self.root / "source"
        self.assert_license_bundled(source / "programs/zstd", source / "LICENSE")

    def test_same_directory_license(self):
        binary_dir = self.root / "bin"
        self.assert_license_bundled(binary_dir / "zstd", binary_dir / "LICENSE")

    def test_missing_license(self):
        exe = self.root / "source/programs/zstd"
        self.make_zstd(exe)
        with self.assertRaisesRegex(SystemExit, r"缺许可原文.*zstd.*LICENSE"):
            bundle.zstd(self.runtime, exe, {})
            bundle.licenses(self.runtime)

    def setup_zstd_paths(self):
        local = self.root / "zstd"
        path_zstd = self.root / "bin/zstd"
        for exe, version in ((local, "0.0.1"), (path_zstd, bundle.LAYOUT_ZSTD)):
            self.make_zstd(exe, version)
            (exe.parent / "LICENSE").write_text("Zstandard license fixture\n", encoding="utf-8")
        self.enterContext(chdir(self.root))
        self.enterContext(patch.dict(os.environ, {"PATH": str(path_zstd.parent)}))
        return path_zstd

    def test_explicit_relative_zstd_rejects_wrong_version(self):
        self.setup_zstd_paths()
        for i, given in enumerate(("zstd", "./zstd")):
            with self.subTest(given=given):
                runtime = self.root / f"Runtime-{i}"
                runtime.mkdir()
                with self.assertRaisesRegex(SystemExit, r"Zstandard CLI v0\.0\.1"):
                    bundle.zstd(runtime, given, {})
                self.assertFalse((runtime / "zstd").exists())

    def test_no_explicit_zstd_uses_path(self):
        path_zstd = self.setup_zstd_paths()
        bundle.zstd(self.runtime, None, {})
        self.assertEqual((self.runtime / "zstd/zstd").read_bytes(), path_zstd.read_bytes())


if __name__ == "__main__":
    unittest.main()
