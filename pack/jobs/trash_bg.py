# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""后台删回收站（library.trash_background 起）：参数 私有目录 托管根…。删掉各托管根 .s2a-trash/ 下的全部（library.purge_trash）。
删除游戏 / 清缓存 / 启动清扫在锁内把要删的整块挪进回收站后作业就结束，真删在这里，不占「游戏库忙」（12-28 D-Z7AW）。
同一时刻只跑一个（私有目录 .trash-sweep.lock）：拿不到 = 已有一个在删，它删完一轮会再扫一遍，把后挪进来的也删掉。
删不掉的留着（被别的程序占着），下次删除或启动器启动时再删；任何异常都静默退出。"""
from __future__ import annotations
import os
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))


def main(argv):
    if len(argv) < 2:
        return 2
    private, *roots = argv
    import filelock
    import library
    try:
        with filelock.held(Path(private) / library.TRASH_LOCK, holder=dict(taskId="trash-sweep", operation="trashSweep", pid=os.getpid(),
                                                                         startedAt=round(time.time(), 3))):
            while True:   # 删的时候又有挪进来的：再扫一遍；一轮下来一项都没删掉（全被占着）就停，下次再来
                before = sum(len(library._trash_items(r)) for r in roots)
                if not before or len(library.purge_trash(roots)) >= before:
                    return 0
    except filelock.Busy:
        return 0
    except Exception:   # noqa: BLE001
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
