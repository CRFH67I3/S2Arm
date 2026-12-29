#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""机械盘限流：作业开工时自动判定游戏库所在卷是不是转盘，是就限流；没有开关。

判定（rotational）：先问系统——macOS 读 IOKit 的 Medium Type（diskutil 的 SolidState），
Windows 读 IOCTL_STORAGE_QUERY_PROPERTY 的 IncursSeekPenalty，Linux 读块设备的 queue/rotational。
系统答不上来（USB 硬盘盒多半不转述介质类型；Linux 设备不报时内核缺省填 1）就量一次：
库里一个大文件上 16 次随机 4 KiB 读的中位延迟 ≥ ROTATIONAL_MS 算转盘。

转盘时：散文件扫描 1 路；直连库编译不超过 2 路且仍受 cores.sh 的内存上限；
同一卷上的任务共享读 30 MiB/s、写 20 MiB/s。不是转盘时本模块的
charge / scan_workers 直接返回，调用方的原调度不变。
nx_unpack 自己读写，本模块管不到，任务启动时会标明未限流。
"""
from __future__ import annotations

import json
import os
from pathlib import Path
import plistlib
import random
import statistics
import subprocess
import sys
import time

READ_BPS = 30 * 1024 * 1024
WRITE_BPS = 20 * 1024 * 1024
SCAN_WORKERS = 1
DIRECT_CAP = 2
UNTHROTTLED = ("nx_unpack", "dsh", "metal")
# 随机 4 KiB 读中位延迟门槛。转盘平均旋转等待 = 30 / 转速 秒（7200 转 4.2 ms、5400 转 5.6 ms），再加寻道；
# 实测固态：内置 0.07 ms、USB 硬盘盒里的固态 0.25–0.74 ms。2 ms 两边都留了余量
ROTATIONAL_MS = 2.0
PROBE_READS = 16
PROBE_MIN_BYTES = 64 * 1024 * 1024   # 量延迟用的文件至少这么大：16 次随机 4 KiB 偏移落在页缓存里的机会很小
PROBE_FIND_S = 2.0   # 找这个文件最多花的时间（库里多是出包缓存的小文件）


class CancelledWait(Exception):
    """等额度时任务被取消。"""


def mount_point(path):
    """path 所在卷的挂载点（往上走到设备号变了为止）。diskutil 只认挂载点 / 设备名，传卷里的目录查不到"""
    path = Path(os.path.abspath(path))
    while not path.exists() and path != path.parent:
        path = path.parent
    try:
        dev = path.stat().st_dev
        while path != path.parent and path.parent.stat().st_dev == dev:
            path = path.parent
    except OSError:
        pass
    return path


def _mac_answer(path, run=None):
    """macOS：diskutil 的 SolidState 来自 IOKit Device Characteristics 的 Medium Type。没有这个键 = 系统不知道。"""
    try:
        raw = (run or subprocess.run)(["/usr/sbin/diskutil", "info", "-plist", str(mount_point(path))], capture_output=True, timeout=10, check=False).stdout
        info = plistlib.loads(raw) if raw else {}
    except (OSError, subprocess.TimeoutExpired, plistlib.InvalidFileException, ValueError):
        return None
    solid = info.get("SolidState")
    return None if solid is None else not solid


def _linux_answer(path, sysroot="/sys"):
    """Linux：本卷块设备的 queue/rotational；分区自己没有 queue，读上一层整盘的。
    0 = 固态；1 不作数（设备不报介质类型时内核缺省就是 1，USB 硬盘盒里的固态也是 1），交给实测。"""
    try:
        dev = os.stat(path).st_dev
        node = os.path.realpath(os.path.join(sysroot, "dev", "block", f"{os.major(dev)}:{os.minor(dev)}"))
    except OSError:
        return None
    for d in (node, os.path.dirname(node)):
        try:
            with open(os.path.join(d, "queue", "rotational"), encoding="ascii") as f:
                return False if f.read().strip() == "0" else None
        except OSError:
            continue
    return None


def _win_answer(path):
    """Windows：本卷的 IncursSeekPenalty（StorageDeviceSeekPenaltyProperty）。查不了（USB 桥常拒）返回 None。"""
    import ctypes
    from ctypes import wintypes
    sys.path.insert(0, str(Path(__file__).resolve().parent / "orch"))
    from winlong import long_path   # 玩家库路径可能超过 260 字符（LongPathsEnabled 多半关着）
    k32 = ctypes.WinDLL("kernel32", use_last_error=True)
    mount = ctypes.create_unicode_buffer(1024)
    guid = ctypes.create_unicode_buffer(1024)
    if not k32.GetVolumePathNameW(long_path(str(path)), mount, 1024) or not k32.GetVolumeNameForVolumeMountPointW(mount, guid, 1024):
        return None
    k32.CreateFileW.restype = wintypes.HANDLE
    # lp-exempt: 传的是卷 GUID 设备路径（\\?\Volume{…}），不是文件路径。不要读写权限；共享读写；OPEN_EXISTING
    handle = k32.CreateFileW(guid.value.rstrip("\\"), 0, 3, None, 3, 0, None)
    if handle in (None, wintypes.HANDLE(-1).value):
        return None
    try:
        class Query(ctypes.Structure):
            _fields_ = [("PropertyId", wintypes.DWORD), ("QueryType", wintypes.DWORD), ("Extra", ctypes.c_ubyte * 1)]

        class Penalty(ctypes.Structure):
            _fields_ = [("Version", wintypes.DWORD), ("Size", wintypes.DWORD), ("IncursSeekPenalty", wintypes.BOOLEAN)]

        query, out, got = Query(7, 0), Penalty(), wintypes.DWORD()   # 7 = StorageDeviceSeekPenaltyProperty，0 = PropertyStandardQuery
        if not k32.DeviceIoControl(wintypes.HANDLE(handle), 0x2D1400, ctypes.byref(query), ctypes.sizeof(query),
                                   ctypes.byref(out), ctypes.sizeof(out), ctypes.byref(got), None) or got.value < ctypes.sizeof(out):
            return None   # 0x2D1400 = IOCTL_STORAGE_QUERY_PROPERTY
        return bool(out.IncursSeekPenalty)
    finally:
        k32.CloseHandle(wintypes.HANDLE(handle))


def system_answer(path):
    """系统说的介质类型：True 转盘、False 固态、None 说不上来"""
    try:
        if sys.platform == "darwin":
            return _mac_answer(path)
        if os.name == "nt":
            return _win_answer(path)
        if sys.platform.startswith("linux"):
            return _linux_answer(path)
    except (OSError, AttributeError, ValueError):
        pass
    return None


def _probe_file(library, limit=50000):
    """库卷上第一个够大的文件：从库根逐层找，只看同一设备上的普通文件，最多看 limit 项、PROBE_FIND_S 秒；没有就 None"""
    try:
        dev = os.stat(library).st_dev
    except OSError:
        return None
    pending, seen, until = [Path(library)], 0, time.monotonic() + PROBE_FIND_S
    while pending and seen < limit and time.monotonic() < until:
        try:
            entries = list(os.scandir(pending.pop(0)))
        except OSError:
            continue
        for e in entries:
            seen += 1
            try:
                st = e.stat(follow_symlinks=False)
                if st.st_dev != dev:
                    continue
                if e.is_file(follow_symlinks=False) and st.st_size >= PROBE_MIN_BYTES:
                    return e.path
                if e.is_dir(follow_symlinks=False) and not e.name.startswith("."):
                    pending.append(e.path)
            except OSError:
                continue
    return None


def probe_ms(library):
    """库卷上一个大文件 16 次随机 4 KiB 读的中位延迟（毫秒）；找不到够大的文件或读失败返回 None"""
    path = _probe_file(library)
    if path is None:
        return None
    try:
        fd = os.open(path, os.O_RDONLY | getattr(os, "O_BINARY", 0))
    except OSError:
        return None
    try:
        if sys.platform == "darwin":
            import fcntl
            fcntl.fcntl(fd, 48, 1)   # F_NOCACHE：别从页缓存里读
        blocks = os.fstat(fd).st_size // 4096
        pick, lat = random.Random(blocks), []
        for _ in range(PROBE_READS):
            os.lseek(fd, pick.randrange(blocks - 1) * 4096, 0)
            t = time.perf_counter()
            os.read(fd, 4096)
            lat.append((time.perf_counter() - t) * 1000)
        return statistics.median(lat)
    except OSError:
        return None
    finally:
        os.close(fd)


def rotational(library):
    """(是不是转盘, 依据)。先信系统的明确回答，系统说不上来再实测；实测也量不了就按不是转盘（不限流）"""
    said = system_answer(library)
    if said is not None:
        return said, "系统报" + ("转盘" if said else "固态")
    ms = probe_ms(library)
    if ms is None:
        return False, "判不出（系统没报介质类型、库里没有可量的大文件）"
    return ms >= ROTATIONAL_MS, f"随机读中位 {ms:.2f} ms"


def volume_id(path):
    """卷标识：macOS 用 VolumeUUID，读不到就用设备号。同一块盘上的路径得到同一个值。"""
    path = Path(path)
    probe = path if path.exists() else path.parent
    if sys.platform == "darwin":
        try:
            raw = subprocess.run(["/usr/sbin/diskutil", "info", "-plist", str(mount_point(probe))],
                                 capture_output=True, timeout=10, check=False).stdout
            info = plistlib.loads(raw) if raw else {}
            uid = info.get("VolumeUUID") or info.get("DiskUUID")
            if uid:
                return str(uid)
        except (OSError, subprocess.TimeoutExpired, plistlib.InvalidFileException):
            pass
    try:
        return "dev-" + str(os.stat(probe).st_dev)
    except OSError:
        return "dev-unknown"


def apply_env(library, cancel, env, verdict):
    """作业 env() 清掉外部 S2A_* 之后调用。verdict = rotational(library) 的结果（作业开工时判一次）；
    不是转盘时不写任何变量。cancel = 本作业的取消文件（各作业各一个，停一个作业不打断别的作业等额度）"""
    if not verdict[0]:
        return env
    # 额度按库目录共享：同一库上的并发作业写同一份状态
    state = Path(library) / ".s2arm-hdd-state"
    state.mkdir(parents=True, exist_ok=True)
    env["S2A_HDD_MODE"] = "1"
    env["S2A_HDD_SCAN_J"] = str(SCAN_WORKERS)
    env["S2A_HDD_DIRECT_CAP"] = str(DIRECT_CAP)
    env["S2A_HDD_READ_BPS"] = str(READ_BPS)
    env["S2A_HDD_WRITE_BPS"] = str(WRITE_BPS)
    env["S2A_HDD_VOLUME"] = volume_id(library)
    env["S2A_HDD_STATE"] = str(state)
    env["S2A_HDD_CANCEL"] = str(cancel)
    return env


def verdict_line(verdict, env):
    """作业日志里那一行：限流了、或判定出错按不限流走时写，诊断里看得到凭什么；判为非转盘照常走、不写（装机等作业的日志不多一行）"""
    spin, why = verdict
    if spin:
        return f"{params_line(env)}（{why}）"
    return f"库卷=判定出错，不限流（{why}）" if why.startswith("判定出错") else ""


def params_line(env=None):
    env = os.environ if env is None else env
    if env.get("S2A_HDD_MODE") != "1":
        return ""
    return ("库卷=转盘，已限流：散文件扫描 {scan} 路；直连库最多 {direct} 路（仍受内存上限）；"
            "读 {read} MiB/s、写 {write} MiB/s；卷 {vol}；未限流：{skip}").format(
        scan=env.get("S2A_HDD_SCAN_J", SCAN_WORKERS),
        direct=env.get("S2A_HDD_DIRECT_CAP", DIRECT_CAP),
        read=int(env.get("S2A_HDD_READ_BPS", READ_BPS)) // (1024 * 1024),
        write=int(env.get("S2A_HDD_WRITE_BPS", WRITE_BPS)) // (1024 * 1024),
        vol=env.get("S2A_HDD_VOLUME", "?"),
        skip="、".join(UNTHROTTLED))


def scan_workers(default):
    if os.environ.get("S2A_HDD_MODE") == "1":
        return SCAN_WORKERS
    return default


def _cancelled():
    path = os.environ.get("S2A_HDD_CANCEL")
    return bool(path) and os.path.exists(path)


def request_cancel(cancel):
    Path(cancel).parent.mkdir(parents=True, exist_ok=True)
    Path(cancel).write_text("1\n", encoding="utf-8")


def clear_cancel(cancel):
    try:
        Path(cancel).unlink()
    except OSError:
        pass


def charge(kind, nbytes, path=None):
    """分块读写前申请额度。模式关着立即返回。path 只用于确认，额度按环境里的卷算。"""
    if os.environ.get("S2A_HDD_MODE") != "1" or nbytes <= 0:
        return 0
    rate = int(os.environ["S2A_HDD_READ_BPS"] if kind == "read" else os.environ["S2A_HDD_WRITE_BPS"])
    state = Path(os.environ["S2A_HDD_STATE"])
    vol = os.environ.get("S2A_HDD_VOLUME") or "dev-unknown"
    waited = _take(state, vol, kind, nbytes, rate)
    _note(state, kind, nbytes, waited)
    return waited


def _take(state, vol, kind, nbytes, rate):
    state.mkdir(parents=True, exist_ok=True)
    lock_path = state / (vol + ".lock")
    data_path = state / (vol + ".json")
    cap = rate  # 桶容量 = 1 秒额度
    waited = 0.0
    while True:
        if _cancelled():
            raise CancelledWait("机械盘限流等待额度时任务已取消")
        with open(lock_path, "a+") as lock:
            _flock(lock)
            now = time.monotonic()
            blob = _read_state(data_path)
            slot = blob.setdefault(kind, {"tokens": cap, "t": now})
            elapsed = max(0.0, now - float(slot["t"]))
            tokens = min(cap, float(slot["tokens"]) + elapsed * rate)
            if tokens >= nbytes or nbytes > cap and tokens >= cap:
                take = nbytes if nbytes <= cap else cap
                slot["tokens"] = tokens - take
                slot["t"] = now
                blob[kind] = slot
                _write_state(data_path, blob)
                if nbytes <= cap:
                    return waited
                nbytes -= cap
                continue
            need = (nbytes if nbytes <= cap else cap) - tokens
            slot["tokens"] = tokens
            slot["t"] = now
            blob[kind] = slot
            _write_state(data_path, blob)
        delay = min(0.2, max(0.01, need / rate))
        time.sleep(delay)
        waited += delay


def _flock(fp):
    if os.name == "nt":
        return
    import fcntl
    fcntl.flock(fp.fileno(), fcntl.LOCK_EX)


def _read_state(path):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}


def _write_state(path, blob):
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(blob), encoding="utf-8")
    os.replace(tmp, path)


def _note(state, kind, nbytes, waited):
    log = state / "io.log"
    with open(log, "a", encoding="utf-8") as out:
        out.write(f"{time.time():.3f}\t{kind}\t{nbytes}\t{waited:.3f}\n")


def copyfileobj(src, dst, length=1024 * 1024):
    """复制分块：模式关着走原来的 shutil.copyfileobj；打开后每块先申请读、写额度。"""
    if os.environ.get("S2A_HDD_MODE") != "1":
        import shutil
        shutil.copyfileobj(src, dst, length)
        return
    while True:
        charge("read", length)
        buf = src.read(length)
        if not buf:
            return
        charge("write", len(buf))
        dst.write(buf)


def note_scan(kind, nbytes, seconds):
    if os.environ.get("S2A_HDD_MODE") != "1":
        return
    state = Path(os.environ["S2A_HDD_STATE"])
    state.mkdir(parents=True, exist_ok=True)
    with open(state / "scan.log", "a", encoding="utf-8") as out:
        out.write(f"{kind}\t{nbytes}\t{seconds:.3f}\n")
