#!/usr/bin/env python3
"""游戏线程路径上的宿主阻塞原语门禁（D-E2KY，12-27；机制见 runtime/include/s2a_hlock.h）。

游戏线程进宿主调用时一路持核；持核卡在宿主锁 / 条件变量 / 睡眠 / 等 GPU 上，同核游戏线程全被挡在核外（每核一条后停图）。
苹果直连图形层（下面 SCOPE）里这些原语只许经 s2a_hlock.h 的 hl_* 调：先 try、不中才放核。新加一处直接调用就红。
确需原样调的（hl_* 自己的实现、只在宿主线程上跑又要原语语义的）在同一行写「hl:raw <理由>」，理由不能空。
不在 SCOPE 里的：gfx/vk、gfx/gl、gfx/gles、replay（非苹果路径，惰性取核关着，hl_* 在那边等于原语）、tests、tools、third_party。

用法：python3 tools/hlock_lint.py [--repo 仓库] [文件…]   不给文件 = 扫 SCOPE 里 git 跟踪的全部 → 每处一行「文件:行: 原语」，退出 0 过、1 红
"""
import argparse, os, re, subprocess, sys

SCOPE = ("graphics/nvn/gfx/nvn", "graphics/nvn/host", "graphics/nvn")   # 只扫这几个目录本层（不下钻子目录）
EXT = re.compile(r"\.(c|m|h|inc)$")
# C 原语：名字后紧跟「(」才算调用（声明 / 取址也拦：原样取址再调等于绕开）
CALLS = ("pthread_mutex_lock", "pthread_rwlock_rdlock", "pthread_rwlock_wrlock", "os_unfair_lock_lock",
         "pthread_cond_wait", "pthread_cond_timedwait", "pthread_cond_timedwait_relative_np",
         "usleep", "nanosleep", "mach_wait_until", "pthread_join",
         "dispatch_semaphore_wait", "dispatch_group_wait", "dispatch_sync")
CALL_RE = re.compile(r"(?<![\w.>])(" + "|".join(CALLS) + r")\s*\(")
# Objective-C 等 GPU：选择子
SEL_RE = re.compile(r"\b(waitUntilCompleted|waitUntilScheduled|waitUntilSignaledValue)\b")
RAW_RE = re.compile(r"hl:raw\s+\S")


def strip(line, in_block):
    """去掉注释与字符串字面量，返回（代码，块注释是否未闭合）。"""
    out, i, n = [], 0, len(line)
    while i < n:
        if in_block:
            j = line.find("*/", i)
            if j < 0: return "".join(out), True
            i, in_block = j + 2, False; continue
        c = line[i]
        if line.startswith("//", i): break
        if line.startswith("/*", i): in_block = True; i += 2; continue
        if c in "\"'":
            j = i + 1
            while j < n and line[j] != c: j += 2 if line[j] == "\\" else 1
            out.append(c + c); i = j + 1; continue
        out.append(c); i += 1
    return "".join(out), in_block


def scan(path, text):
    hits, blk = [], False
    for no, line in enumerate(text.split("\n"), 1):
        code, blk = strip(line, blk)
        found = [m.group(1) for m in CALL_RE.finditer(code)] + [m.group(1) for m in SEL_RE.finditer(code)]
        if found and not RAW_RE.search(line):
            hits.append((path, no, ", ".join(found)))
    return hits


def in_scope(f):
    return bool(EXT.search(f)) and os.path.dirname(f) in SCOPE


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--repo", default=".")
    ap.add_argument("files", nargs="*")
    a = ap.parse_args(argv)
    files = a.files
    if not files:
        r = subprocess.run(["git", "-C", a.repo, "ls-files", "graphics/nvn"], capture_output=True, text=True)
        if r.returncode: print(f"git ls-files 失败：{r.stderr.strip()}"); return 2
        files = [f for f in r.stdout.split("\n") if f and in_scope(f)]
        if not files: print("SCOPE 里一个文件都没有：范围写错了"); return 2
    hits = []
    for f in files:
        try: text = open(f if a.files else f"{a.repo}/{f}", encoding="utf-8", errors="replace").read()
        except OSError as e: print(f"读不了 {f}：{e}"); return 2
        hits += scan(f, text)
    for f, no, what in hits: print(f"{f}:{no}: {what}")
    if hits:
        print(f"红：{len(hits)} 处游戏线程路径上直接调宿主阻塞原语（扫 {len(files)} 个文件）——改用 s2a_hlock.h 的 hl_*，确需原样调的同一行写「hl:raw <理由>」")
        return 1
    print(f"过：{len(files)} 个文件里没有直接调宿主阻塞原语")
    return 0


if __name__ == "__main__":
    sys.exit(main())
