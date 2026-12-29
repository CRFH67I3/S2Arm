#!/usr/bin/env python3
"""裸池表热数据总量只受设备两条硬上限约束（rp_gmem.h gm_budget / gm_plan），不另卡固定 32 MiB。

一款大型 3D 游戏进局热数据 35–65 MB，原先超 32 MiB 整笔跳过用裸全局内存的绘制 / 派发（一局 6501 笔）。

期望全部手算（GM_HEADER = 8192×8×4 + 8192/8 + 8192/8 = 264192 字节）：
① 三段各 16 MiB、全部热（上一张表里同址同长、seen = 当前序号），设备上限 2147483647：
   64 KiB 粒度切成 3×256 = 768 块 < 8191 表项 → 成功，count 768，used = 264192 + 48 MiB = 50595840。
② 同一组数据、上限 40 MiB（41943040）：50595840 > 41943040 → 失败（设备上限照样守住）。
③ gm_budget：(2147483647, 4294967296) → 2147483647；(4294967295, 1073741824) → 1073741824；(0, 268435456) → 268435456。
④ 负对照：把固定 32 MiB 预算加回 gm_plan（used > 32 MiB 也失败）→ ① 变失败，红。
⑤ 客体和 CPU 起点按页对齐，池尾按 16 字节对齐。#3427 伸长后不补齐，切片不留下小于一页的尾巴。
"""
import re, subprocess, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
src = (ROOT / "graphics/nvn/replay/rp_gmem.h").read_text()
bad = 0
def ck(what, ok):
    global bad
    print(("✓ " if ok else "✗ ") + what); bad += not ok

def grab(pat):
    m = re.search(pat, src, re.S)
    return m.group(0) if m else None

parts = [grab(r"enum \{\n    GM_ENTRIES.*?\n\};\n"), grab(r"struct gm_piece \{.*?\n\};\n"), grab(r"struct gm_slot \{.*?\n\};\n"),
         grab(r"static int gm_order\(.*?\n}\n"), grab(r"static int gm_same\(.*?\n}\n"),
         grab(r"static uint64_t gm_budget\(.*?\n}\n"), grab(r"static int gm_plan\(.*?\n}\n")]

DRIVER = r"""
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
struct rp_pool_range { uint64_t guest, cpu, bytes; };
typedef struct buf_s *nvn_gpu_buf;
#include <pthread.h>
struct rp_gm_span { uint64_t lo, hi, seq, reg; nvn_gpu_buf buf; int unaligned; };
struct rp_gm_spans { struct rp_gm_span *v; int n, cap; };
typedef struct { uint64_t max_ssbo_range, max_buf_bytes; } nvn_gpu_caps;
static struct gm_piece *gm_history; static int gm_count; static uint64_t gm_serial;
@BODY@
static struct gm_piece pieces[1 << 13], hist[1 << 13];
static int plan(uint64_t limit, struct gm_slot *s) {
    struct rp_pool_range r[3];
    for (int i = 0; i < 3; i++) r[i] = (struct rp_pool_range){0x100000000ull + (uint64_t)i * (32ull << 20), 0x7000000000ull + (uint64_t)i * (32ull << 20), 16ull << 20};
    gm_serial = 100; gm_history = hist; gm_count = 0;
    for (int i = 0; i < 3; i++) for (uint64_t a = 0; a < (16ull << 20); a += 64u << 10) {   /* 上一张表：同址同长、刚访问过 */
        struct gm_piece *h = &hist[++gm_count];
        h->r = (struct rp_pool_range){r[i].guest + a, r[i].cpu + a, 64u << 10}; h->seen = gm_serial;
    }
    *s = (struct gm_slot){0}; s->pieces = pieces;
    return gm_plan(s, r, 3, limit);
}
int main(void) {
    struct gm_slot s;
    int ok = plan(2147483647ull, &s);
    printf("big %d %d %llu\n", ok, s.count, (unsigned long long)s.used);
    printf("small %d\n", plan(41943040ull, &s));
    for (int i = 0; i < 5; i++) {
        struct rp_pool_range r = {0x101000, 0x201000, 0x11000};
        if (i == 1) { r.guest += 16; r.bytes -= 16; }
        if (i == 2) r.cpu += 16;
        if (i == 3) r.bytes -= 16;
        if (i == 4) r.bytes -= 1;
        printf("page%d %d\n", i, gm_plan(&s, &r, 1, 1ull << 30));
    }
    struct rp_pool_range pools[] = {
        {0x10000000, 0x20000000, (56u << 20) + 0x15f80},
        {0x14000000, 0x24000000, 0x10080},
        {0x15000000, 0x25000000, 0x1000},
        {0x16000000, 0x26000000, 0x80},
    };
    int exact = gm_plan(&s, pools, 4, 1ull << 30), j = 1;
    for (int i = 0; exact == 1 && i < 4; i++) {
        uint64_t off = 0;
        while (j <= s.count && off < pools[i].bytes) {
            struct rp_pool_range r = pieces[j++].r;
            if (r.guest != pools[i].guest + off || r.cpu != pools[i].cpu + off ||
                (r.bytes < 4096 && pools[i].bytes >= 4096) || r.bytes > GM_PIECE_MAX) exact = 0;
            off += r.bytes;
        }
        if (off != pools[i].bytes) exact = 0;
    }
    printf("tails %d\n", exact == 1 && j == s.count + 1);
    nvn_gpu_caps c1 = {2147483647ull, 4294967296ull}, c2 = {4294967295ull, 1073741824ull}, c3 = {0, 268435456ull};
    printf("budget %llu %llu %llu\n", (unsigned long long)gm_budget(&c1), (unsigned long long)gm_budget(&c2), (unsigned long long)gm_budget(&c3));
    return 0;
}
"""
WANT = {"page0": "1", "page1": "-1", "page2": "-1", "page3": "1", "page4": "0", "tails": "1",
        "big": "1 768 50595840", "small": "0", "budget": "2147483647 1073741824 268435456"}

def run(body):
    with tempfile.TemporaryDirectory() as td:
        t = Path(td); (t / "d.c").write_text(DRIVER.replace("@BODY@", body))
        cc = subprocess.run(["cc", "-O1", "-o", str(t / "d"), str(t / "d.c")], capture_output=True, text=True)
        if cc.returncode: print(cc.stderr[-2000:]); return None
        out = subprocess.run([str(t / "d")], capture_output=True, text=True, timeout=60).stdout
        return {l.split(" ", 1)[0]: (l.split(" ", 1)[1] if " " in l else "") for l in out.splitlines()}

ck("从 rp_gmem.h 抽出 enum / 结构 / gm_order / gm_same / gm_budget / gm_plan", all(parts))
body = "\n".join(p for p in parts if p)
r = run(body) if all(parts) else None
ck("编译并跑起", r is not None)
if r:
    for k, w in WANT.items(): ck(f"{k}：期望「{w}」读到「{r.get(k)}」", r.get(k) == w)
print("【负对照开始】", flush=True)
m1, n1 = re.subn(r"if \(used > limit\) return 0;", "if (used > limit || used > (32u << 20)) return 0;", body)
r1 = run(m1) if n1 == 1 else None
ck(f"④ 负对照：加回固定 32 MiB 预算 → big 红（变异体读到「{r1 and r1.get('big')}」）", r1 is not None and r1.get("big") != WANT["big"])
m2, n2 = re.subn(r"& 4095u", "& 15u", body)
r2 = run(m2) if n2 == 1 else None
ck("起点改为 16 字节对齐时，两个非整页起点都被误收", r2 is not None and r2.get("page1") == r2.get("page2") == "1")
m3, n3 = re.subn(r"size = step - 4096;", "size = step;", body)
r3 = run(m3) if n3 == 1 else None
ck("固定步长切出 128 字节尾片 → tails 红", r3 is not None and r3.get("tails") == "0")
print("【负对照结束】", flush=True)
print("全部通过" if not bad else f"有 {bad} 项红")
sys.exit(1 if bad else 0)
