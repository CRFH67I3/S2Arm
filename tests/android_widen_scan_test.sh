#!/bin/bash
# 门禁只看：android/tools/make_pack.py tests/android_widen_scan_test.py
# 安卓只用社区宽屏补丁（维护者 12-05）：清单 widen 0 / 1 都不跑宽屏候选扫描、改写器不收点表；1 打黄按 0 出。
set -eu
H=$(cd "$(dirname "$0")/.." && pwd)
python3 "$H/tests/android_widen_scan_test.py"
