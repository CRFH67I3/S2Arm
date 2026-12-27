// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 计算着色器「分支里的 barrier」改写：某条 OpControlBarrier 所在块不支配所有出口（工作组里一部分线程到不了它），
// 把这条 barrier 提到包住它的最外层选择头之前，让全部线程都到达它。
//
// 来源：同 nvn_vk_cs_exit_barrier.h（Maxwell 的 BAR.SYNC 只等还活着的线程；Vulkan 下非一致控制流里的 barrier 是未定义行为，
// 935 上派发永不退休 → 驱动 WQ 耗尽 → 整卡重置丢设备）。那边是「if (c) return; barrier();」的形状，这里是
// 「if (c) { …; barrier(); … }」。例如部分读档卡死的计算着色器就是：条件来自按线程的 texelFetch，第三条 barrier 在它的真分支里。
//
// 改法（只认下面的形状，别的一律原样返回，*why 说原因）：
//   · 入口函数里恰有一条 barrier 所在块不支配所有出口块（OpReturn / OpReturnValue / OpKill / OpTerminateInvocation）。
//   · 这条 barrier 不在任何循环里（没有循环头支配它、而它不支配该循环的合并块），所在块不是循环头。
//   · 包住它的最外层选择头 H（H 支配屏障块、H 的合并块不支配屏障块；布局最前的）必须支配所有出口。
//   · 从 H 到这条 barrier 之间（布局上 H 之后、屏障块之前且被 H 支配的块，以及屏障块里屏障之前的指令）不能碰 Workgroup 内存
//     （访问链 / 读 / 写 / 原子）：原来这段排在 barrier 之前，提走后排到之后，读会看到别的线程屏障后写的值、写不再被屏障发布。
//     调用别的函数也算：被调函数碰共享内存就拒绝（指针参数按它的指针类型的存储类判，认不出的指针算碰）。函数里有 OpPhi 也拒绝。
//   · 改写 = 这 4 个字从原处挪到 H 的 OpSelectionMerge 之前；字数不变、不加 id。条件为假的线程原来到不了这条 barrier，现在也到达。
//   mode 2（定因用）：不挪，原处 4 个字换成 4 条 OpNop。
// 输入不改；返回 NULL 表示没动（不需要 / 不支持 / 分配失败）。
// nvn_vk_barrier_uniform_audit 返回不支配出口的 barrier 条数（结构不认识返回 -1）；单测用它判先红后绿。
#pragma once
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

enum {
    BUN_OpNop = 0, BUN_OpEntryPoint = 15, BUN_OpTypeBool = 20, BUN_OpTypePointer = 32, BUN_OpFunction = 54, BUN_OpFunctionParameter = 55,
    BUN_OpFunctionEnd = 56, BUN_OpFunctionCall = 57, BUN_OpVariable = 59, BUN_OpLoad = 61, BUN_OpStore = 62, BUN_OpAccessChain = 65, BUN_OpInBoundsAccessChain = 66,
    BUN_OpCopyObject = 83, BUN_OpControlBarrier = 224, BUN_OpAtomicLoad = 227, BUN_OpAtomicStore = 228, BUN_OpAtomicXor = 242, BUN_OpPhi = 245,
    BUN_OpLoopMerge = 246, BUN_OpSelectionMerge = 247, BUN_OpLabel = 248, BUN_OpBranch = 249, BUN_OpBranchConditional = 250, BUN_OpSwitch = 251,
    BUN_OpKill = 252, BUN_OpReturn = 253, BUN_OpReturnValue = 254, BUN_OpUnreachable = 255, BUN_OpTerminateInvocation = 4416,
};

struct bun_blk { uint32_t label, at, term, merge_op, merge_at, merge_to; };

static int bun_dom(const uint64_t *dom, uint32_t W, uint32_t a, uint32_t b) { return (int)((dom[(size_t)b * W + a / 64] >> (a % 64)) & 1); }

// 指针 id 是不是落在 Workgroup 内存上：返回 1 = 是，0 = 否，-1 = 认不出。
// 沿 AccessChain / InBoundsAccessChain / 指针型 CopyObject 的基址往上找；函数参数按它的指针类型的存储类判（Workgroup 4 / Generic 8 才算）。
static int bun_ptr_wg(const uint32_t *w, uint32_t nw, uint32_t bound, const uint8_t *wg, const uint8_t *other, const uint8_t *is_ptr, uint32_t id, int depth) {
    if (!id || id >= bound) return -1;
    if (wg[id]) return 1;
    if (other[id]) return 0;
    if (depth > 16) return -1;
    for (uint32_t p = 5; p < nw;) {
        uint32_t wc = w[p] >> 16, op = w[p] & 65535;
        if (!wc || wc > nw - p) break;
        if ((op == BUN_OpAccessChain || op == BUN_OpInBoundsAccessChain) && wc >= 4 && w[p + 2] == id && w[p + 3] < bound)
            return bun_ptr_wg(w, nw, bound, wg, other, is_ptr, w[p + 3], depth + 1);
        if (op == BUN_OpCopyObject && wc == 4 && w[p + 2] == id && is_ptr[w[p + 1]] && w[p + 3] < bound)
            return bun_ptr_wg(w, nw, bound, wg, other, is_ptr, w[p + 3], depth + 1);
        if (op == BUN_OpFunctionParameter && wc == 3 && w[p + 2] == id && is_ptr[w[p + 1]]) {
            for (uint32_t q = 5; q < nw;) {
                uint32_t qwc = w[q] >> 16;
                if (!qwc || qwc > nw - q) break;
                if ((w[q] & 65535) == BUN_OpTypePointer && qwc == 4 && w[q + 1] == w[p + 1]) return (w[q + 2] == 4 || w[q + 2] == 8) ? 1 : 0;
                q += qwc;
            }
            return -1;
        }
        p += wc;
    }
    return -1;
}

// 模块里每条 OpFunction 是否「脏」：碰 Workgroup 内存（访问链、读、写、原子，指针按存储类解析；认不出的指针也算脏）或调用了脏函数。fdirty[id] = 1 / 0。
static void bun_dirty_funcs(const uint32_t *w, uint32_t nw, uint32_t bound, const uint8_t *wg, const uint8_t *other, const uint8_t *is_ptr, uint8_t *fdirty) {
    for (uint32_t p = 5, f = 0; p < nw;) {
        uint32_t wc = w[p] >> 16, op = w[p] & 65535;
        if (!wc || wc > nw - p) break;
        if (op == BUN_OpFunction && wc == 5 && w[p + 2] < bound) f = w[p + 2];
        else if (op == BUN_OpFunctionEnd) f = 0;
        else if (f && wc >= 4) {
            if (op == BUN_OpAccessChain || op == BUN_OpInBoundsAccessChain || op == BUN_OpLoad) {
                int r = bun_ptr_wg(w, nw, bound, wg, other, is_ptr, w[p + 3], 0); if (r != 0) fdirty[f] = 1;
            } else if (op == BUN_OpStore && wc == 3) {
                int r = bun_ptr_wg(w, nw, bound, wg, other, is_ptr, w[p + 1], 0); if (r != 0) fdirty[f] = 1;
            } else if (op >= BUN_OpAtomicLoad && op <= BUN_OpAtomicXor) {
                int r = bun_ptr_wg(w, nw, bound, wg, other, is_ptr, w[p + (op == BUN_OpAtomicStore ? 1 : 3)], 0); if (r != 0) fdirty[f] = 1;
            }
        }
        p += wc;
    }
    for (int changed = 1; changed;) {
        changed = 0;
        for (uint32_t p = 5, f = 0; p < nw;) {
            uint32_t wc = w[p] >> 16, op = w[p] & 65535;
            if (!wc || wc > nw - p) break;
            if (op == BUN_OpFunction && wc == 5 && w[p + 2] < bound) f = w[p + 2];
            else if (op == BUN_OpFunctionEnd) f = 0;
            else if (f && op == BUN_OpFunctionCall && wc >= 4 && w[p + 3] < bound && fdirty[w[p + 3]] && !fdirty[f]) { fdirty[f] = 1; changed = 1; }
            p += wc;
        }
    }
}

// 一条指令对 Workgroup 内存的访问：0 不碰，1 只读（读 / 访问链），2 写（写 / 原子 / 调脏函数 / 认不出的指针，一律按写算）
static int bun_wg_acc(const uint32_t *w, uint32_t nw, uint32_t bound, const uint8_t *wg, const uint8_t *other, const uint8_t *is_ptr,
                      const uint8_t *fdirty, uint32_t p) {
    const uint32_t wc = w[p] >> 16, op = w[p] & 65535;
    int r;
    if (op == BUN_OpStore && wc == 3) return bun_ptr_wg(w, nw, bound, wg, other, is_ptr, w[p + 1], 0) ? 2 : 0;
    if ((op == BUN_OpLoad || op == BUN_OpAccessChain || op == BUN_OpInBoundsAccessChain) && wc >= 4) {
        r = bun_ptr_wg(w, nw, bound, wg, other, is_ptr, w[p + 3], 0); return r > 0 ? 1 : r < 0 ? 2 : 0;
    }
    if (op >= BUN_OpAtomicLoad && op <= BUN_OpAtomicXor && wc >= 4)
        return bun_ptr_wg(w, nw, bound, wg, other, is_ptr, w[p + (op == BUN_OpAtomicStore ? 1 : 3)], 0) ? 2 : 0;
    if (op == BUN_OpFunctionCall && wc >= 4 && w[p + 3] < bound && fdirty[w[p + 3]]) return 2;
    return 0;
}

static uint32_t *bun_run(const uint32_t *w, uint32_t nw, int mode, uint32_t *onw, uint32_t *nfix, const char **why, int *audit) {
    *onw = nw; *nfix = 0; *why = "";
    if (audit) *audit = -1;
    if (!w || nw < 5 || w[0] != 0x07230203 || !w[3] || w[3] > (1u << 22)) { *why = "不是 SPIR-V"; return NULL; }
    const uint32_t bound = w[3];
    uint32_t ep = 0, neps = 0, nbar = 0, fs = 0, fe = 0;
    for (uint32_t p = 5; p < nw;) {
        uint32_t wc = w[p] >> 16, op = w[p] & 65535;
        if (!wc || wc > nw - p) { *why = "指令长度不对"; return NULL; }
        if (op == BUN_OpEntryPoint && wc >= 3) { neps++; if (w[p + 1] == 5 /* GLCompute */) ep = w[p + 2]; }
        if (op == BUN_OpControlBarrier) nbar++;
        if (op == BUN_OpFunction && wc == 5 && ep && w[p + 2] == ep) fs = p;
        if (op == BUN_OpFunctionEnd && fs && !fe) fe = p;
        p += wc;
    }
    if (!nbar) { *why = "没有 barrier"; if (audit) *audit = 0; return NULL; }
    if (neps != 1 || !ep || !fs || !fe) { *why = "不是单入口计算着色器"; return NULL; }
    for (uint32_t p = 5; p < nw; p += w[p] >> 16)
        if ((w[p] & 65535) == BUN_OpControlBarrier && (p < fs || p > fe)) { *why = "入口函数外有 barrier"; return NULL; }
    // 块表
    uint32_t nblk = 0;
    for (uint32_t p = fs; p < fe; p += w[p] >> 16) if ((w[p] & 65535) == BUN_OpLabel) nblk++;
    if (!nblk) { *why = "入口函数没有块"; return NULL; }
    struct bun_blk *b = calloc(nblk, sizeof *b);
    uint32_t *bix = calloc(bound, sizeof *bix), *exitb = calloc(nblk, sizeof *exitb), *ef = NULL, *et = NULL;
    uint64_t *dom = NULL, *acc = NULL;
    uint8_t *wg = calloc(bound, 1), *other = calloc(bound, 1), *is_ptr = calloc(bound, 1), *fdirty = calloc(bound, 1);
    uint32_t *out = NULL;
    if (!b || !bix || !exitb || !wg || !other || !is_ptr || !fdirty) { *why = "分配失败"; goto done; }
    {
        int k = -1;
        for (uint32_t p = fs; p < fe; p += w[p] >> 16) {
            uint32_t op = w[p] & 65535, wc = w[p] >> 16;
            if (op == BUN_OpLabel) {
                if (wc != 2 || !w[p + 1] || w[p + 1] >= bound) { *why = "标签不对"; goto done; }
                k++; b[k].label = w[p + 1]; b[k].at = p; bix[w[p + 1]] = (uint32_t)k + 1;
            } else if (k >= 0) {
                if ((op == BUN_OpLoopMerge || op == BUN_OpSelectionMerge) && wc >= 3) { b[k].merge_op = op; b[k].merge_at = p; b[k].merge_to = w[p + 1]; }
                if (op == BUN_OpBranch || op == BUN_OpBranchConditional || op == BUN_OpSwitch || op == BUN_OpKill || op == BUN_OpReturn ||
                    op == BUN_OpReturnValue || op == BUN_OpUnreachable || op == BUN_OpTerminateInvocation) b[k].term = p;
            }
        }
        for (uint32_t i = 0; i < nblk; i++) if (!b[i].term) { *why = "块没有终结指令"; goto done; }
    }
    // 边（只看终结指令；合并块的前驱来自内部块的跳转，不用另加）
    {
        uint32_t cap = 0;
        for (uint32_t i = 0; i < nblk; i++) { uint32_t op = w[b[i].term] & 65535; cap += op == BUN_OpBranch ? 1 : op == BUN_OpBranchConditional ? 2 : op == BUN_OpSwitch ? (w[b[i].term] >> 16) / 2 : 0; }
        ef = calloc(cap ? cap : 1, sizeof *ef); et = calloc(cap ? cap : 1, sizeof *et);
        if (!ef || !et) { *why = "分配失败"; goto done; }
        uint32_t ne = 0;
        for (uint32_t i = 0; i < nblk; i++) {
            uint32_t t = b[i].term, op = w[t] & 65535, wc = w[t] >> 16, tg[2] = {0}, nt = 0;
            if (op == BUN_OpBranch) tg[nt++] = w[t + 1];
            else if (op == BUN_OpBranchConditional) { tg[nt++] = w[t + 2]; tg[nt++] = w[t + 3]; }
            else if (op == BUN_OpSwitch) {
                if (wc < 3) { *why = "switch 不对"; goto done; }
                tg[nt++] = w[t + 2];
                for (uint32_t q = t + 3; q + 1 < t + wc; q += 2) {
                    if (!w[q + 1] || w[q + 1] >= bound || !bix[w[q + 1]]) { *why = "switch 标签不对"; goto done; }
                    if (ne < cap) { ef[ne] = i; et[ne] = bix[w[q + 1]] - 1; ne++; }
                }
            }
            for (uint32_t j = 0; j < nt; j++) {
                if (!tg[j] || tg[j] >= bound || !bix[tg[j]]) { *why = "跳转标签不对"; goto done; }
                if (ne < cap) { ef[ne] = i; et[ne] = bix[tg[j]] - 1; ne++; }
            }
        }
        // 支配集（迭代到不动点）：入口 = {0}，其余 = 全集初值
        const uint32_t W = (nblk + 63) / 64;
        dom = calloc((size_t)nblk * W, sizeof *dom); acc = calloc(W, sizeof *acc);
        if (!dom || !acc) { *why = "分配失败"; goto done; }
        for (size_t i = 0; i < (size_t)nblk * W; i++) dom[i] = ~(uint64_t)0;
        for (uint32_t q = 0; q < W; q++) dom[q] = 0;
        dom[0] = 1;
        int changed = 1;
        for (int it = 0; changed && it <= (int)nblk + 1; it++) {
            changed = 0;
            for (uint32_t i = 1; i < nblk; i++) {
                int has = 0;
                for (uint32_t q = 0; q < W; q++) acc[q] = ~(uint64_t)0;
                for (uint32_t e = 0; e < ne; e++) if (et[e] == i) {
                    has = 1; for (uint32_t q = 0; q < W; q++) acc[q] &= dom[(size_t)ef[e] * W + q];
                }
                if (!has) continue;   // 不可达块保持全集
                acc[i / 64] |= (uint64_t)1 << (i % 64);
                uint64_t *d = dom + (size_t)i * W;
                for (uint32_t q = 0; q < W; q++) if (d[q] != acc[q]) { d[q] = acc[q]; changed = 1; }
            }
        }
        if (changed) { *why = "支配集没收敛"; goto done; }
        // 出口块
        uint32_t nexit = 0;
        for (uint32_t i = 0; i < nblk; i++) { uint32_t op = w[b[i].term] & 65535; if (op == BUN_OpReturn || op == BUN_OpReturnValue || op == BUN_OpKill || op == BUN_OpTerminateInvocation) exitb[nexit++] = i; }
        // 不支配出口的 barrier
        uint32_t nnon = 0, kb = 0, pb = 0;
        {
            int k = -1;
            for (uint32_t p = fs; p < fe; p += w[p] >> 16) {
                uint32_t op = w[p] & 65535;
                if (op == BUN_OpLabel) k++;
                if (op != BUN_OpControlBarrier || k < 0) continue;
                int uni = 1;
                for (uint32_t e = 0; e < nexit; e++) if (!bun_dom(dom, W, (uint32_t)k, exitb[e])) { uni = 0; break; }
                if (!uni) { nnon++; kb = (uint32_t)k; pb = p; }
            }
        }
        if (audit) { *audit = (int)nnon; goto done; }
        // 变量表：指针类型；Workgroup / 其他存储类的变量
        for (uint32_t p = 5; p < nw; p += w[p] >> 16) {
            uint32_t wc = w[p] >> 16, op = w[p] & 65535;
            if (op == BUN_OpTypePointer && wc == 4 && w[p + 1] < bound) is_ptr[w[p + 1]] = 1;
            if (op == BUN_OpVariable && wc >= 4 && w[p + 2] < bound) { if (w[p + 3] == 4) wg[w[p + 2]] = 1; else other[w[p + 2]] = 1; }
        }
        if (!nnon) { *why = "barrier 都支配所有出口"; goto done; }
        if (nnon > 1) { *why = "多条 barrier 不支配出口"; goto done; }
        // 屏障块得可达（有前驱）
        {
            int has = kb == 0;
            for (uint32_t e = 0; e < ne && !has; e++) if (et[e] == kb) has = 1;
            if (!has) { *why = "barrier 块不可达"; goto done; }
        }
        for (uint32_t p = fs; p < fe; p += w[p] >> 16) if ((w[p] & 65535) == BUN_OpPhi) { *why = "函数里有 OpPhi"; goto done; }
        if (b[kb].merge_op == BUN_OpLoopMerge) { *why = "barrier 在循环头块"; goto done; }
        // 不在任何循环里
        for (uint32_t i = 0; i < nblk; i++) {
            if (b[i].merge_op != BUN_OpLoopMerge || !b[i].merge_to || b[i].merge_to >= bound || !bix[b[i].merge_to]) continue;
            const uint32_t mi = bix[b[i].merge_to] - 1;
            if (bun_dom(dom, W, i, kb) && !bun_dom(dom, W, kb, mi)) { *why = "barrier 在循环里"; goto done; }
        }
        // 包住它的最外层选择头（布局最前）
        int H = -1;
        for (uint32_t i = 0; i <= kb; i++) {
            if (b[i].merge_op != BUN_OpSelectionMerge || !b[i].merge_to || b[i].merge_to >= bound || !bix[b[i].merge_to]) continue;
            const uint32_t mi = bix[b[i].merge_to] - 1;
            if (!bun_dom(dom, W, i, kb) || bun_dom(dom, W, mi, kb)) continue;
            H = (int)i; break;
        }
        if (H < 0) { *why = "找不到包住 barrier 的选择头"; goto done; }
        for (uint32_t e = 0; e < nexit; e++) if (!bun_dom(dom, W, (uint32_t)H, exitb[e])) { *why = "选择头不支配所有出口"; goto done; }
        const uint32_t ma = b[H].merge_at;
        if (!(ma < pb)) { *why = "布局顺序不对"; goto done; }
        if (mode == 2) goto rewrite;
        // 脏函数
        bun_dirty_funcs(w, nw, bound, wg, other, is_ptr, fdirty);
        // A 区：布局上 [H, kb) 被 H 支配的块 + 屏障块里屏障之前的指令，不能写共享内存 / 调脏函数 / 认不出的指针
        for (uint32_t i = (uint32_t)H; i <= kb; i++) {
            if (!bun_dom(dom, W, (uint32_t)H, i)) continue;
            const uint32_t end = i == kb ? pb : b[i].term + (w[b[i].term] >> 16);
            for (uint32_t p = b[i].at; p < end; p += w[p] >> 16) {
                uint32_t wc = w[p] >> 16, op = w[p] & 65535;
                if (op == BUN_OpStore && wc == 3) {
                    int r = bun_ptr_wg(w, nw, bound, wg, other, is_ptr, w[p + 1], 0);
                    if (r) { *why = r > 0 ? "barrier 之前的分支里有共享内存写" : "barrier 之前的分支里有认不出的指针写"; goto done; }
                } else if (op == BUN_OpLoad && wc >= 4) {   // 读共享内存也不行：屏障提前后，这段的读可能看到别的线程屏障后写进去的值
                    int r = bun_ptr_wg(w, nw, bound, wg, other, is_ptr, w[p + 3], 0);
                    if (r) { *why = r > 0 ? "barrier 之前的分支里有共享内存读" : "barrier 之前的分支里有认不出的指针读"; goto done; }
                } else if ((op == BUN_OpAccessChain || op == BUN_OpInBoundsAccessChain) && wc >= 4) {
                    int r = bun_ptr_wg(w, nw, bound, wg, other, is_ptr, w[p + 3], 0);
                    if (r) { *why = r > 0 ? "barrier 之前的分支里有共享内存访问链" : "barrier 之前的分支里有认不出的访问链基址"; goto done; }
                } else if (op >= BUN_OpAtomicLoad && op <= BUN_OpAtomicXor && wc >= 4) {
                    int r = bun_ptr_wg(w, nw, bound, wg, other, is_ptr, w[p + (op == BUN_OpAtomicStore ? 1 : 3)], 0);
                    if (r) { *why = r > 0 ? "barrier 之前的分支里有共享内存原子" : "barrier 之前的分支里有认不出的原子指针"; goto done; }
                } else if (op == BUN_OpFunctionCall && wc >= 4 && w[p + 3] < bound && fdirty[w[p + 3]]) {
                    *why = "barrier 之前的分支里调用了碰共享内存的函数"; goto done;
                }
            }
        }
        // 另一侧：原机（BAR.SYNC 只等还活着、还没到屏障的线程）上，条件为假的线程先跑完「选择里不归屏障支配的块」和「合并块起到下一条
        //   barrier 为止」这两段（F 区），条件为真的线程才越过屏障跑「屏障之后、合并之前」（C 区）。提前之后两段并发：
        //   一侧写共享内存、另一侧碰共享内存，结果就和原机不同 → 不改。（读读不冲突，照改。）
        {
            const uint32_t mi = bix[b[H].merge_to] - 1;
            int cacc = 0, facc = 0;
            for (uint32_t i = (uint32_t)H; i < nblk; i++) {
                if (!bun_dom(dom, W, (uint32_t)H, i)) continue;
                const int in_sel = !bun_dom(dom, W, mi, i);
                if (in_sel && !bun_dom(dom, W, kb, i) && i <= kb) continue;   // A 区（屏障之前），上面已核过不碰
                const int cside = in_sel && bun_dom(dom, W, kb, i);
                if (!in_sel && i < mi) continue;
                const uint32_t from = i == kb ? pb + 4 : b[i].at, end = b[i].term + (w[b[i].term] >> 16);
                int stop = 0;
                for (uint32_t p = from; p < end; p += w[p] >> 16) {
                    if (!in_sel && (w[p] & 65535) == BUN_OpControlBarrier) { stop = 1; break; }
                    const int a = bun_wg_acc(w, nw, bound, wg, other, is_ptr, fdirty, p);
                    if (cside) { if (a > cacc) cacc = a; } else if (a > facc) facc = a;
                }
                if (stop) break;
            }
            if ((cacc == 2 && facc) || (facc == 2 && cacc)) {
                *why = "屏障之后的分支与条件为假的线程在下一条 barrier 前都碰共享内存（且有写）：提前会与原机先后不同"; goto done;
            }
        }
    rewrite:
        out = malloc((size_t)nw * 4);
        if (!out) { *why = "分配失败"; goto done; }
        memcpy(out, w, (size_t)nw * 4);
        if (mode == 2) {
            for (int q = 0; q < 4; q++) out[pb + (uint32_t)q] = 1u << 16;   // 4 条 OpNop
            *why = "非均匀 barrier 换成 OpNop（定因）";
        } else {
            for (uint32_t q = pb; q > ma; q--) out[q + 3] = out[q - 1];   // [ma, pb) 整体后移 4 字（从后往前，覆盖原屏障）
            memcpy(out + ma, w + pb, 16);
            *why = "非均匀 barrier 提到选择头之前";
        }
        *nfix = 1;
    }
done:
    free(b); free(bix); free(exitb); free(ef); free(et); free(dom); free(acc); free(wg); free(other); free(is_ptr); free(fdirty);
    return out;
}

static uint32_t *nvn_vk_barrier_uniform(const uint32_t *w, uint32_t nw, int mode, uint32_t *onw, uint32_t *nfix, const char **why) {
    return bun_run(w, nw, mode, onw, nfix, why, NULL);
}

static int nvn_vk_barrier_uniform_audit(const uint32_t *w, uint32_t nw) {
    uint32_t onw, nfix; const char *why; int a = -1;
    uint32_t *o = bun_run(w, nw, 1, &onw, &nfix, &why, &a);
    free(o);
    return a;
}