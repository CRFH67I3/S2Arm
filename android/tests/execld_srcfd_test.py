#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""手机出包「原地读」的描述符回退（android/builder/execld/libs2a_execld.c 末段 + fd_exec.py），宿主 Linux / glibc 跑。

复现安卓上的处境：原件按路径打不开（vivo 12-06 探针：真实路径与 /proc/self/fd/N 重开都 EACCES），手里只有描述符。
宿主上用「先打开、再把文件改成 000」造同样的处境（非 root：按路径与 /proc/self/fd 重开都 EACCES，描述符照读）。
root 跑时自己降到 nobody 再跑（root 不受权限位限制，造不出拒绝）。
期望手写（不跑被测实现就能写出）：原件内容是测试自己写的那几个字节，大小就是字节数。
  ① 带垫片：cat、bash 重定向、python open / os.stat / os.access / realpath 后再 open、find -L、stat -L、test -r
     都读到原件（内容 = 写入的字节、大小 = 字节数）
  ② 负对照 不带垫片：同样的 cat 失败（证明 ① 不是因为路径本来就能开）
  ③ 负对照 带垫片但写打开（r+b）：仍失败（只读才回退）
  ④ 负对照 带垫片、S2A_SRC_FDS 不含这个号：失败（只认 App 交下来的描述符）
"""
import os
import pwd
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ANDROID = Path(__file__).resolve().parents[1]
SHIM_SRC = ANDROID / 'builder/execld/libs2a_execld.c'
FD_EXEC = ANDROID / 'builder/payload-tools/fd_exec.py'
DATA = b'NSP-ORIGINAL-BYTES\n' * 37
REL = '游戏 甲/本体.nsp'


def demote_if_root():
    if os.getuid() != 0:
        return
    nobody = pwd.getpwnam('nobody')
    os.setgroups([])
    os.setgid(nobody.pw_gid)
    os.setuid(nobody.pw_uid)


class SrcFdTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = Path(tempfile.mkdtemp(prefix='srcfd-'))
        os.chmod(cls.tmp, 0o755)
        cls.shim = cls.tmp / 'libs2a_execld.so'
        cc = os.environ.get('CC', 'cc')
        subprocess.run([cc, '-std=gnu11', '-O2', '-fPIC', '-shared', '-Wall', '-Wextra', '-Werror',
                        str(SHIM_SRC), '-o', str(cls.shim), '-ldl'], check=True)
        os.chmod(cls.shim, 0o755)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp, ignore_errors=True)

    def run_case(self, script, preload=True, fds_env=None, expect_ok=True):
        """在子进程里（root 则先降到 nobody）造「按路径打不开、只有描述符」的原件，经 fd_exec.stage 建软链，跑 bash 脚本。"""
        work = Path(tempfile.mkdtemp(dir=self.tmp))
        os.chmod(work, 0o777)
        r_out, w_out = os.pipe()
        pid = os.fork()
        if pid == 0:
            try:
                os.close(r_out)
                demote_if_root()
                orig = work / 'orig'
                orig.mkdir()
                f = orig / 'base.nsp'
                f.write_bytes(DATA)
                fd = os.open(f, os.O_RDONLY)
                os.chmod(f, 0)
                sys.path.insert(0, str(FD_EXEC.parent))
                import fd_exec
                stage = work / 'src'
                fd_exec.stage([(REL, fd)], str(stage))
                env = dict(os.environ, P=str(stage / REL), STAGE=str(stage), REAL=str(f), N=str(len(DATA)),
                           S2A_SRC_FDS=str(fd) if fds_env is None else fds_env)
                if preload:
                    env['LD_PRELOAD'] = str(self.shim)
                p = subprocess.run(['bash', '-c', script], env=env, pass_fds=[fd],
                                   stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
                os.write(w_out, bytes([p.returncode & 255]) + p.stdout)
                os._exit(0)
            except BaseException as e:   # noqa: BLE001 — 子进程里任何错都要回报，不能静默
                os.write(w_out, b'\xff' + repr(e).encode())
                os._exit(1)
        os.close(w_out)
        with os.fdopen(r_out, 'rb') as r:
            got = r.read()
        os.waitpid(pid, 0)
        rc, out = got[0], got[1:].decode(errors='replace')
        if expect_ok:
            self.assertEqual(rc, 0, out)
        else:
            self.assertNotEqual(rc, 0, out)
        return out

    def test_reads_through_fd(self):
        out = self.run_case(r'''set -e
want=$(printf 'NSP-ORIGINAL-BYTES\n%.0s' $(seq 37) | sha256sum)
[ "$(cat "$P" | sha256sum)" = "$want" ] || { echo "cat 内容不对"; exit 1; }
[ "$(sha256sum < "$P")" = "$want" ] || { echo "bash 重定向内容不对"; exit 1; }
[ "$(cat "$P" | sha256sum)" = "$want" ] || { echo "第二次 cat（读写位置要拨回 0）内容不对"; exit 1; }
[ "$(stat -L -c %s "$P")" = "$N" ] || { echo "stat -L 大小不对"; exit 1; }
test -r "$P" || { echo "test -r 失败"; exit 1; }
[ "$(find -L "$STAGE" -type f -name '*.nsp' | wc -l)" = 1 ] || { echo "find -L 没找到原件"; exit 1; }
python3 - <<'EOF'
import os
p, n = os.environ['P'], int(os.environ['N'])
want = b'NSP-ORIGINAL-BYTES\n' * 37
assert open(p, 'rb').read() == want, 'python open 内容不对'
assert os.stat(p).st_size == n, 'os.stat 大小不对'
assert os.access(p, os.R_OK), 'os.access 失败'
rp = os.path.realpath(p)
assert open(rp, 'rb').read() == want, f'realpath 后再 open 内容不对：{rp}'
with open(p, 'rb') as f:
    f.seek(19 * 5)
    assert f.read(19) == b'NSP-ORIGINAL-BYTES\n', 'seek 后读不对'
EOF
echo ALL-OK''')
        self.assertIn('ALL-OK', out)
        print('srcfd ①：cat / 重定向 / stat -L / test -r / find -L / python open·stat·access·realpath 都读到原件')

    def test_control_no_shim(self):
        print('【负对照开始】')
        self.run_case('cat "$P" > /dev/null', preload=False, expect_ok=False)
        print('srcfd ②：不带垫片 cat 失败（路径本来打不开）')
        print('【负对照结束】')

    def test_control_write_open(self):
        print('【负对照开始】')
        self.run_case('python3 -c "import os; open(os.environ[\'P\'], \'r+b\')"', expect_ok=False)
        print('srcfd ③：带垫片写打开仍失败（只读才回退）')
        print('【负对照结束】')

    def test_control_foreign_fd(self):
        print('【负对照开始】')
        self.run_case('cat "$P" > /dev/null', fds_env='9999', expect_ok=False)
        print('srcfd ④：S2A_SRC_FDS 不含这个号时失败（只认 App 交下来的描述符）')
        print('【负对照结束】')


if __name__ == '__main__':
    if sys.platform != 'linux':
        print('【红】execld_srcfd_test 只能在 Linux / glibc 上跑', file=sys.stderr)
        sys.exit(1)
    unittest.main(verbosity=2)
