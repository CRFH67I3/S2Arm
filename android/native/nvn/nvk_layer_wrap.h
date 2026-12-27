// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
#pragma once
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "../../../graphics/third_party/spirv_cross/spirv.h"

// NVN 层号回绕（真机硬件语义，nvk 后端在管线创建时按附件层数 D 改写模块，不改采样器 / 采样坐标）：
//   分层通道里顶点阶段写 BuiltIn Layer 的层号超出附件层数 D 时，NVN 硬件把它回绕进第 0 层（实测 32 层 3D 调色 LUT：
//   VS 写 instance+1 = 1..32，第 32 层的输出落在第 0 层；片元读 BuiltIn Layer 拿到的仍是写进去的原值 32，不是回绕后的 0）。
//   Vulkan 分层通道把越界层号直接丢掉 → 第 0 层没人写，采样 REPEAT 绕回第 0 层时读到 0（太阳中心的黑盘）。
//   · 顶点阶段（写 BuiltIn Layer 的输出变量）：每次 OpStore 到该变量的值改成 OpSMod(val, D)（有符号 int）/ OpUMod（无符号），
//     越界值落回 [0,D)；范围内的值不变。给了位置号 loc 时，同一处再把原值写进新加的整型输出（Location loc）。
//   · 片元阶段（读 BuiltIn Layer 的输入变量）：每次 OpLoad 改从新加的整型输入（Location loc、Flat）读——拿到的就是顶点阶段写的原值，
//     与真机「片元读到写进去的原值」一致；不论游戏从 0 还是从 1 起写层号都对。没有位置号时片元不改（返回 0）。
//   loc 由调用方取「顶点输出、片元输入两边都没占用的下一个位置号」（nvk_lw_next_location），两阶段用同一个。
//   不改 Layer 读写处以外的东西。形状认不出就返回 0（不改，调用方照旧用原模块）；分配失败 -1。
//
// 返回角色（nvk_layer_wrap_role）：0 = 没读写 BuiltIn Layer，1 = 写（Output 变量的 OpStore），2 = 读（Input 变量的 OpLoad）。
#define NVK_LW_NO_LOC 0xffffffffu

static inline int nvk_lw_find_layer(const uint32_t *w, size_t n, uint32_t *var_out, uint32_t *ptr_type_out,
                                    uint32_t *storage_out) {
    uint32_t var = 0;
    size_t functions = 0;
    for (size_t i = 5; i < n;) {
        const uint32_t size = w[i] >> 16, op = w[i] & 0xffffu;
        if (!size || size > n - i) return 0;
        if (op == SpvOpDecorate && size == 4 && w[i + 2] == SpvDecorationBuiltIn && w[i + 3] == SpvBuiltInLayer) {
            if (var) return 0;
            var = w[i + 1];
        }
        if (op == SpvOpFunction) { functions = i; break; }
        i += size;
    }
    if (!var || !functions) return 0;
    // 变量必须在函数的全局区：%var = OpVariable %ptr_type [StorageClass]
    for (size_t i = 5; i < functions;) {
        const uint32_t size = w[i] >> 16, op = w[i] & 0xffffu;
        if (op == SpvOpVariable && size >= 4 && w[i + 2] == var) {
            const uint32_t ptr_type = w[i + 1];
            uint32_t storage = w[i + 3];
            for (size_t k = 5; k < functions; k += w[k] >> 16)
                if ((w[k] & 0xffffu) == SpvOpTypePointer && w[k] >> 16 == 4 && w[k + 1] == ptr_type) storage = w[k + 2];
            *var_out = var; *ptr_type_out = ptr_type; *storage_out = storage;
            return 1;
        }
        i += size;
    }
    return 0;
}

static inline int nvk_layer_wrap_role(const uint32_t *w, size_t n) {
    if (!w || n < 5 || w[0] != SpvMagicNumber || w[4]) return 0;
    uint32_t var = 0, ptr_type = 0, storage = 0;
    if (!nvk_lw_find_layer(w, n, &var, &ptr_type, &storage)) return 0;
    int stores = 0, loads = 0;
    for (size_t i = 5; i < n;) {
        const uint32_t size = w[i] >> 16, op = w[i] & 0xffffu;
        if (!size || size > n - i) return 0;
        if (op == SpvOpStore && size >= 3 && w[i + 1] == var) stores = 1;
        if (op == SpvOpLoad && size >= 4 && w[i + 3] == var) loads = 1;
        i += size;
    }
    if (storage == SpvStorageClassOutput && stores) return 1;
    if (storage == SpvStorageClassInput && loads) return 2;
    return 0;
}

#define NVK_LW_EMIT(dst, op, ...) do { \
    const uint32_t operands_[] = {__VA_ARGS__}; \
    const uint32_t count_ = (uint32_t)(sizeof operands_ / sizeof operands_[0]); \
    *(dst)++ = ((1u + count_) << 16) | (op); \
    memcpy((dst), operands_, sizeof operands_); \
    (dst) += count_; \
} while (0)

// 常量查找：OpConstant %type %id value（32 位整数）。找到返回 1 并给 id。
static inline int nvk_lw_const(const uint32_t *w, size_t n, uint32_t type, uint32_t value, uint32_t *id_out) {
    for (size_t i = 5; i < n;) {
        const uint32_t size = w[i] >> 16, op = w[i] & 0xffffu;
        if (!size || size > n - i) return 0;
        if (op == SpvOpFunction) break;
        if (op == SpvOpConstant && size == 4 && w[i + 1] == type && w[i + 3] == value) { *id_out = w[i + 2]; return 1; }
        i += size;
    }
    return 0;
}

// 整数类型：OpTypeInt 32 位；返回有符号标志（word[3] == 1）。
static inline int nvk_lw_int_type(const uint32_t *w, size_t n, uint32_t type, int *ok) {
    *ok = 0;
    for (size_t i = 5; i < n;) {
        const uint32_t size = w[i] >> 16, op = w[i] & 0xffffu;
        if (!size || size > n - i) break;
        if (op == SpvOpFunction) break;
        if (op == SpvOpTypeInt && size == 4 && w[i + 1] == type) { *ok = w[i + 2] == 32; return w[i + 3] == 1; }
        i += size;
    }
    return 0;
}

// 位置号占用：模块里某存储类（Input / Output）的用户接口变量（非 BuiltIn）占到的位置号上界（最后一个占用号 + 1；没有为 0）。
//   按类型算占几个位置：标量 / 向量 1 个（64 位三、四分量 2 个）、矩阵按列、数组按长度、结构按成员和。认不出返回 -1。
struct nvk_lw_id { uint32_t op, a, b, c; uint32_t loc; uint8_t builtin, has_loc; };
static inline long nvk_lw_span(const struct nvk_lw_id *t, uint32_t bound, const uint32_t *w, size_t n, uint32_t id, int depth) {
    if (!id || id >= bound || depth > 8) return -1;
    const struct nvk_lw_id *e = &t[id];
    switch (e->op) {
    case SpvOpTypeInt: case SpvOpTypeFloat: case SpvOpTypeBool: return 1;
    case SpvOpTypeVector: { const int wide = e->a < bound && t[e->a].op != SpvOpTypeBool && t[e->a].b == 64; return wide && e->b > 2 ? 2 : 1; }
    case SpvOpTypeMatrix: { const long c = nvk_lw_span(t, bound, w, n, e->a, depth + 1); return c < 0 ? -1 : c * (long)e->b; }
    case SpvOpTypeArray: {
        const long c = nvk_lw_span(t, bound, w, n, e->a, depth + 1);
        if (c < 0 || e->b >= bound || t[e->b].op != SpvOpConstant) return -1;
        return t[e->b].a > 4096 ? -1 : c * (long)t[e->b].a;
    }
    case SpvOpTypeStruct: {   // 成员表在原字里：e->a = 指令下标，e->b = 成员数
        long sum = 0;
        for (uint32_t k = 0; k < e->b; k++) { const long c = nvk_lw_span(t, bound, w, n, w[e->a + 2 + k], depth + 1); if (c < 0) return -1; sum += c; }
        return sum;
    }
    default: return -1;
    }
}
static inline long nvk_lw_next_location(const uint32_t *w, size_t n, uint32_t storage) {
    if (!w || n < 5 || w[0] != SpvMagicNumber || !w[3] || w[3] > (1u << 20)) return -1;
    const uint32_t bound = w[3];
    struct nvk_lw_id *t = calloc(bound, sizeof *t);
    if (!t) return -1;
    long end = 0;
    for (size_t i = 5; i < n;) {   // 第一遍：类型、常量、变量上的 Location / BuiltIn
        const uint32_t size = w[i] >> 16, op = w[i] & 0xffffu;
        if (!size || size > n - i) { end = -1; goto out; }
        if (op == SpvOpFunction) break;
        if (op == SpvOpDecorate && size >= 3 && w[i + 1] < bound) {
            if (w[i + 2] == SpvDecorationBuiltIn) t[w[i + 1]].builtin = 1;
            if (w[i + 2] == SpvDecorationLocation && size >= 4) { t[w[i + 1]].loc = w[i + 3]; t[w[i + 1]].has_loc = 1; }
        }
        if (op == SpvOpMemberDecorate && size >= 4 && w[i + 1] < bound && w[i + 3] == SpvDecorationBuiltIn) t[w[i + 1]].builtin = 1;
        const uint32_t rid = op == SpvOpTypeInt || op == SpvOpTypeFloat || op == SpvOpTypeBool || op == SpvOpTypeVector ||
                             op == SpvOpTypeMatrix || op == SpvOpTypeArray || op == SpvOpTypeStruct || op == SpvOpTypePointer ? (size >= 2 ? w[i + 1] : 0)
                           : op == SpvOpConstant || op == SpvOpVariable ? (size >= 3 ? w[i + 2] : 0) : 0;
        if (rid && rid < bound) {
            struct nvk_lw_id *e = &t[rid]; e->op = op;
            if (op == SpvOpTypeInt || op == SpvOpTypeFloat) e->b = size >= 3 ? w[i + 2] : 0;
            if ((op == SpvOpTypeVector || op == SpvOpTypeMatrix || op == SpvOpTypeArray) && size >= 4) { e->a = w[i + 2]; e->b = w[i + 3]; }
            if (op == SpvOpTypeStruct) { e->a = (uint32_t)i; e->b = size - 2; }
            if (op == SpvOpTypePointer && size >= 4) { e->a = w[i + 2]; e->b = w[i + 3]; }   // 存储类、指向类型
            if (op == SpvOpConstant && size >= 4) { e->a = w[i + 3]; }
            if (op == SpvOpVariable && size >= 4) { e->a = w[i + 1]; e->b = w[i + 3]; }   // 指针类型、存储类
        }
        i += size;
    }
    for (size_t i = 5; i < n;) {   // 第二遍：该存储类的用户接口变量
        const uint32_t size = w[i] >> 16, op = w[i] & 0xffffu;
        if (op == SpvOpFunction) break;
        if (op == SpvOpVariable && size >= 4 && w[i + 3] == storage && w[i + 2] < bound) {
            const uint32_t var = w[i + 2], pt = w[i + 1];
            if (pt >= bound || t[pt].op != SpvOpTypePointer) { end = -1; goto out; }
            const uint32_t ty = t[pt].b;
            if (t[var].builtin || (ty < bound && t[ty].builtin)) { i += size; continue; }   // gl_PerVertex / BuiltIn 变量
            if (ty < bound && t[ty].op == SpvOpTypeStruct && !t[var].has_loc) {
                // 成员各带 Location 的接口块：逐成员累计（没带的接着上一个往后排）
                long cur = -1;
                for (uint32_t m = 0; m < t[ty].b; m++) {
                    long ml = -1;
                    for (size_t k = 5; k < n;) {
                        const uint32_t ks = w[k] >> 16, kop = w[k] & 0xffffu;
                        if (!ks || ks > n - k || kop == SpvOpFunction) break;
                        if (kop == SpvOpMemberDecorate && ks >= 5 && w[k + 1] == ty && w[k + 2] == m && w[k + 3] == SpvDecorationLocation) ml = (long)w[k + 4];
                        k += ks;
                    }
                    if (ml >= 0) cur = ml; else if (cur < 0) { end = -1; goto out; }
                    const long sp = nvk_lw_span(t, bound, w, n, w[t[ty].a + 2 + m], 0);
                    if (sp < 0) { end = -1; goto out; }
                    cur += sp; if (cur > end) end = cur;
                }
            } else {
                if (!t[var].has_loc) { end = -1; goto out; }
                const long sp = nvk_lw_span(t, bound, w, n, ty, 0);
                if (sp < 0) { end = -1; goto out; }
                if ((long)t[var].loc + sp > end) end = (long)t[var].loc + sp;
            }
        }
        i += size;
    }
out:
    free(t);
    return end;
}

// 改写：depth = 附件层数 D（≥ 2），loc = 传原层号用的位置号（NVK_LW_NO_LOC = 不传：顶点只取模、片元不改）。
//   返回 1 已改写（*out / *out_n 为 malloc 的新模块）／0 不改（形状不认）／-1 失败。
static inline int nvk_layer_wrap_patch(const uint32_t *w, size_t n, uint32_t depth, uint32_t loc, uint32_t **out, size_t *out_n) {
    *out = NULL;
    if (out_n) *out_n = 0;
    if (!w || n < 5 || n > (1u << 22) || w[0] != SpvMagicNumber || w[4] || depth < 2) return 0;
    const uint32_t bound0 = w[3];
    if (!bound0 || bound0 > 0x3fffffu) return 0;
    uint32_t var = 0, ptr_type = 0, storage = 0;
    if (!nvk_lw_find_layer(w, n, &var, &ptr_type, &storage)) return 0;
    int role = 0;
    for (size_t i = 5; i < n;) {
        const uint32_t size = w[i] >> 16, op = w[i] & 0xffffu;
        if (!size || size > n - i) return 0;
        if (op == SpvOpStore && size >= 3 && w[i + 1] == var) role = storage == SpvStorageClassOutput ? 1 : 0;
        if (op == SpvOpLoad && size >= 4 && w[i + 3] == var) role = role ? role : (storage == SpvStorageClassInput ? 2 : 0);
        i += size;
    }
    if (!role || (role == 2 && loc == NVK_LW_NO_LOC)) return 0;

    // 层号变量指向的整数类型（从变量的指针类型取）。
    uint32_t itype = 0;
    for (size_t i = 5; i < n;) {
        const uint32_t size = w[i] >> 16, op = w[i] & 0xffffu;
        if (!size || size > n - i) break;
        if (op == SpvOpTypePointer && size == 4 && w[i + 1] == ptr_type) itype = w[i + 3];
        if (op == SpvOpFunction) break;
        i += size;
    }
    int ok = 0;
    const int is_signed = nvk_lw_int_type(w, n, itype, &ok);
    if (!ok) return 0;
    const int raw = loc != NVK_LW_NO_LOC;
    const uint32_t raw_sc = role == 1 ? SpvStorageClassOutput : SpvStorageClassInput;

    size_t functions_at = 0, decor_after = 0, entry_at = 0, entries = 0, extra = 0;
    uint32_t raw_ptr = 0, d_id = 0;
    for (size_t i = 5; i < n;) {
        const uint32_t size = w[i] >> 16, op = w[i] & 0xffffu;
        if (!size || size > n - i) return 0;
        if (op == SpvOpFunction && !functions_at) functions_at = i;
        if (op == SpvOpEntryPoint) { entries++; entry_at = i; }
        if (op == SpvOpDecorate && size == 4 && w[i + 1] == var && w[i + 2] == SpvDecorationBuiltIn) decor_after = i + size;
        if (!functions_at && op == SpvOpTypePointer && size == 4 && w[i + 2] == raw_sc && w[i + 3] == itype) raw_ptr = w[i + 1];
        if (op == SpvOpStore && size >= 3 && w[i + 1] == var) extra += 5 + (raw ? 3 : 0);
        i += size;
    }
    if (!functions_at || !decor_after) return 0;
    if (raw && entries != 1) return 0;   // 接口表只认单入口
    const int have_d = role == 1 && nvk_lw_const(w, n, itype, depth, &d_id);
    extra += 4 /*D*/ + 4 /*指针*/ + 4 /*变量*/ + 4 + 3 /*Location / Flat*/ + 1 /*入口接口*/ + 4;
    if (n + extra > (size_t)0x3fffff) return 0;

    uint32_t *patched = malloc((n + extra) * sizeof *patched);
    if (!patched) return -1;
    memcpy(patched, w, 5 * sizeof *patched);
    uint32_t *dst = patched + 5;
    uint32_t next = bound0;
    if (role == 1 && !have_d) d_id = next++;
    const int new_ptr = raw && !raw_ptr;
    if (new_ptr) raw_ptr = next++;
    const uint32_t raw_var = raw ? next++ : 0;
    for (size_t i = 5; i < n;) {
        const uint32_t size = w[i] >> 16, op = w[i] & 0xffffu;
        const uint32_t *inst = w + i;
        if (i == functions_at) {
            if (role == 1 && !have_d) NVK_LW_EMIT(dst, SpvOpConstant, itype, d_id, depth);
            if (new_ptr) NVK_LW_EMIT(dst, SpvOpTypePointer, raw_ptr, raw_sc, itype);
            if (raw) NVK_LW_EMIT(dst, SpvOpVariable, raw_ptr, raw_var, raw_sc);
        }
        if (i == decor_after && raw) {
            NVK_LW_EMIT(dst, SpvOpDecorate, raw_var, SpvDecorationLocation, loc);
            if (role == 2) NVK_LW_EMIT(dst, SpvOpDecorate, raw_var, SpvDecorationFlat);
        }
        if (raw && i == entry_at) {   // 入口接口表末尾补上新变量
            *dst++ = ((size + 1u) << 16) | op;
            memcpy(dst, inst + 1, (size - 1) * sizeof *dst); dst += size - 1;
            *dst++ = raw_var;
        } else if (op == SpvOpStore && size >= 3 && inst[1] == var && role == 1) {
            // 写入值改成 值 mod D；要传原值时另写一份进新输出
            const uint32_t wrapped = next++;
            NVK_LW_EMIT(dst, is_signed ? SpvOpSMod : SpvOpUMod, itype, wrapped, inst[2], d_id);
            *dst++ = (size << 16) | SpvOpStore; *dst++ = var; *dst++ = wrapped;
            for (uint32_t k = 3; k < size; k++) *dst++ = inst[k];   // 尾部（内存访问修饰等）原样
            if (raw) NVK_LW_EMIT(dst, SpvOpStore, raw_var, inst[2]);
        } else if (op == SpvOpLoad && size >= 4 && inst[3] == var && role == 2) {
            // 结果 ID 不变，改从原层号输入读
            memcpy(dst, inst, size * sizeof *dst);
            dst[3] = raw_var;
            dst += size;
        } else {
            memcpy(dst, inst, size * sizeof *dst);
            dst += size;
        }
        i += size;
    }
    patched[3] = next;
    *out = patched;
    if (out_n) *out_n = (size_t)(dst - patched);
    return 1;
}
#undef NVK_LW_EMIT
