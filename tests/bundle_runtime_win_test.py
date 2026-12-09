# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from launchers.windows import bundle_runtime_win as bundle  # noqa: E402


class SmokeTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.runtime = Path(cls.enterClassContext(tempfile.TemporaryDirectory()))
        cls.zstd = cls.runtime / "zstd/zstd.exe"
        cls.zstd.parent.mkdir()
        if os.name == "nt":
            subprocess.run(
                ["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", """
                    $ErrorActionPreference = 'Stop'
                    Add-Type -OutputAssembly $env:S2A_TEST_ZSTD -OutputType ConsoleApplication -TypeDefinition @'
                    using System;
                    public static class ZstdStub {
                        public static int Main() {
                            Console.WriteLine("Zstandard CLI v1.5.7");
                            return int.Parse(Environment.GetEnvironmentVariable("S2A_TEST_ZSTD_EXIT"));
                        }
                    }
'@
                """],
                env=dict(os.environ, S2A_TEST_ZSTD=str(cls.zstd)),
                check=True,
            )
        else:
            cls.zstd.write_text('#!/bin/sh\necho "Zstandard CLI v1.5.7"\nexit "$S2A_TEST_ZSTD_EXIT"\n', encoding="utf-8")
            cls.zstd.chmod(0o755)

    def smoke(self, exit_code):
        run = subprocess.run

        def run_probe(cmd, **kwargs):
            if cmd[0] == str(self.zstd):
                self.assertEqual(cmd[1:], ["--version"])
                return run(cmd, **kwargs)
            return subprocess.CompletedProcess(cmd, 0, "python ok\nbash a\nvcrt ok\npathok\n", "")

        with patch.dict(os.environ, S2A_TEST_ZSTD_EXIT=str(exit_code)), patch.object(bundle.subprocess, "run", side_effect=run_probe):
            bundle.smoke(self.runtime)

    def test_zstd_nonzero_exit_rejects_valid_version(self):
        with self.assertRaisesRegex(SystemExit, r"zstd\.exe.*退出码 7.*v1\.5\.7"):
            self.smoke(7)

    def test_zstd_zero_exit_accepts_valid_version(self):
        self.smoke(0)

    def test_any_probe_nonzero_exit_rejects(self):
        # 维护者补：不只 zstd——任一探针（这里是 bash 管道）输出带预期标记、但非零退出，冒烟同样判红并报出退出码
        run = subprocess.run

        def run_probe(cmd, **kwargs):
            if cmd[0] == str(self.zstd):
                return run(cmd, **kwargs)
            rc = 3 if cmd[0].endswith("bash.exe") else 0
            return subprocess.CompletedProcess(cmd, rc, "python ok\nbash a\nvcrt ok\npathok\n", "")

        with patch.dict(os.environ, S2A_TEST_ZSTD_EXIT="0"), patch.object(bundle.subprocess, "run", side_effect=run_probe):
            with self.assertRaisesRegex(SystemExit, r"bash\.exe.*退出码 3"):
                bundle.smoke(self.runtime)


if __name__ == "__main__":
    unittest.main()
