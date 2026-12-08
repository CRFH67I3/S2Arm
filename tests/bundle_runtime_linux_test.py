# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
import sys
import tempfile
import unittest
from pathlib import Path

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

    def make_zstd(self, exe):
        exe.parent.mkdir(parents=True)
        exe.write_text(f"#!/bin/sh\necho 'Zstandard CLI v{bundle.LAYOUT_ZSTD}'\n", encoding="utf-8")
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


if __name__ == "__main__":
    unittest.main()
