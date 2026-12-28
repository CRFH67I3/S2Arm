// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
#ifndef NVN_VK_VARYING_PACK_H
#define NVN_VK_VARYING_PACK_H
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

// 顶点 → 片元接口打包（链接期，只在建管线失败后重试用）。
//   实测一款移动 GPU 的驱动：顶点着色器较重、11 个 vec4 输出槽全被片元读时 vkCreateGraphicsPipelines 报 VK_ERROR_OUT_OF_HOST_MEMORY；
//   同样的分量用 Component 装饰合进 9–10 个 Location 就能建成（真机：原管线 22 次全失败，打包后 6/6 建成）。
//   两端各自独立翻译、单独进离线库（顶点不知道配哪个片元），所以只能在建管线、两端都在手上时做。
// 认的形状：两端通用 varying 都是带 Location、不带 Component 的 vec4 float 变量，只经「单个常量下标」的 OpAccessChain 访问。
//   别的形状一律不动（返回 -1 和原因），调用方照原失败处理。
// 只有后端一处用，照 nvn_vk_point_size.h 等 SPIR-V 改写的写法整段放头文件（static），不另加编译单元。

enum { VP_OP_NAME = 5, VP_OP_ENTRY = 15, VP_OP_TFLOAT = 22, VP_OP_TVEC = 23, VP_OP_TPTR = 32, VP_OP_CONST = 43, VP_OP_FUNC = 54,
       VP_OP_VAR = 59, VP_OP_AC = 65, VP_OP_IBAC = 66, VP_OP_DECO = 71, VP_OP_MDECO = 72 };
enum { VP_D_LOC = 30, VP_D_COMP = 31, VP_D_BUILTIN = 11, VP_D_NOPERSP = 13, VP_D_FLAT = 14, VP_D_CENTROID = 16, VP_D_SAMPLE = 17 };
enum { VP_SC_IN = 1, VP_SC_OUT = 3, VP_SC_PRIV = 6 };
#define VP_LOCS 32

struct vp_mod {
    const uint32_t *w; uint32_t n, bound, f32, first_func;
    uint32_t *ptr_sc, *ptr_pt, *vec_ct, *vec_n, *c_ty, *c_val, *var_sc, *var_ty, *loc1;   // 按 id 索引；loc1 = Location + 1（0 = 无）
    uint8_t *is_const, *has_comp, *interp;
    int8_t *slot;                 // id → 本端通用 varying 下标（-1 = 不是）
    uint32_t var[VP_LOCS]; int nvar;
    uint8_t read[VP_LOCS];        // 按 Location：片元经访问链读到的分量位
};

static void vp_mod_free(struct vp_mod *m) {
    free(m->ptr_sc); free(m->ptr_pt); free(m->vec_ct); free(m->vec_n); free(m->c_ty); free(m->c_val); free(m->var_sc); free(m->var_ty); free(m->loc1);
    free(m->is_const); free(m->has_comp); free(m->interp); free(m->slot);
}

// 操作数里可能出现指针的指令：整变量读写 / 拷贝 / 传参 / 选择 / 原子 / 扩展指令（如 InterpolateAt*）/ 指针转换与带指针的访问链
static int vp_takes_pointer(uint32_t op) {
    switch (op) {
    case 12: case 57: case 61: case 62: case 63: case 64: case 65: case 66: case 67: case 68: case 70:
    case 83: case 117: case 124: case 169: case 245: case 400: return 1;
    default: return op >= 227 && op <= 242;
    }
}

// 解析一遍：类型 / 常量 / 变量 / 修饰；sc = VP_SC_IN 或 VP_SC_OUT 选本端通用 varying。返回 NULL 成功。
static const char *vp_mod_parse(struct vp_mod *m, const uint32_t *w, uint32_t n, uint32_t sc) {
    memset(m, 0, sizeof *m);
    if (!w || n < 5 || w[0] != 0x07230203u || w[3] == 0 || w[3] > (1u << 22)) return "SPIR-V 头非法";
    m->w = w; m->n = n; m->bound = w[3];
    const uint32_t b = m->bound;
    m->ptr_sc = calloc(b, 4); m->ptr_pt = calloc(b, 4); m->vec_ct = calloc(b, 4); m->vec_n = calloc(b, 4); m->c_ty = calloc(b, 4); m->c_val = calloc(b, 4);
    m->var_sc = calloc(b, 4); m->var_ty = calloc(b, 4); m->loc1 = calloc(b, 4); m->is_const = calloc(b, 1); m->has_comp = calloc(b, 1); m->interp = calloc(b, 1);
    m->slot = malloc(b);
    if (!m->ptr_sc || !m->ptr_pt || !m->vec_ct || !m->vec_n || !m->c_ty || !m->c_val || !m->var_sc || !m->var_ty || !m->loc1 || !m->is_const || !m->has_comp || !m->interp || !m->slot)
        return "内存不足";
    memset(m->slot, -1, b);
#define ID_OK(x) ((x) > 0 && (x) < b)
    for (uint32_t i = 5; i < n;) {
        const uint32_t wc = w[i] >> 16, op = w[i] & 0xffffu;
        if (wc == 0 || i + wc > n) return "指令长度非法";
        const uint32_t *o = w + i + 1;
        switch (op) {
        case VP_OP_TFLOAT: if (wc == 3 && o[1] == 32) m->f32 = o[0]; break;
        case VP_OP_TVEC: if (wc == 4 && ID_OK(o[0])) { m->vec_ct[o[0]] = o[1]; m->vec_n[o[0]] = o[2]; } break;
        case VP_OP_TPTR: if (wc == 4 && ID_OK(o[0])) { m->ptr_sc[o[0]] = o[1]; m->ptr_pt[o[0]] = o[2]; } break;
        case VP_OP_CONST: if (wc == 4 && ID_OK(o[1])) { m->is_const[o[1]] = 1; m->c_ty[o[1]] = o[0]; m->c_val[o[1]] = o[2]; } break;
        case VP_OP_VAR: if (wc >= 4 && ID_OK(o[1])) { m->var_ty[o[1]] = o[0]; m->var_sc[o[1]] = o[2]; } break;
        case VP_OP_FUNC: if (!m->first_func) m->first_func = i; break;
        case VP_OP_DECO:
            if (wc >= 3 && ID_OK(o[0])) {
                if (o[1] == VP_D_LOC && wc == 4) m->loc1[o[0]] = o[2] + 1;
                else if (o[1] == VP_D_COMP) m->has_comp[o[0]] = 1;
                else if (o[1] == VP_D_NOPERSP) m->interp[o[0]] |= 1;
                else if (o[1] == VP_D_FLAT) m->interp[o[0]] |= 2;
                else if (o[1] == VP_D_CENTROID) m->interp[o[0]] |= 4;
                else if (o[1] == VP_D_SAMPLE) m->interp[o[0]] |= 8;
            }
            break;
        default: break;
        }
        i += wc;
    }
    if (!m->first_func || !m->f32) return "没有函数或没有 32 位浮点类型";
    for (uint32_t id = 1; id < b; id++) {
        if (m->var_sc[id] != sc || !m->loc1[id]) continue;
        const uint32_t pt = m->ptr_pt[m->var_ty[id]];
        if (m->has_comp[id]) return "已有 Component 修饰";
        if (m->vec_ct[pt] != m->f32 || m->vec_n[pt] != 4) return "通用 varying 不是 vec4 float";
        if (m->loc1[id] - 1 >= VP_LOCS || m->nvar >= VP_LOCS) return "Location 超范围";
        for (int k = 0; k < m->nvar; k++) if (m->loc1[m->var[k]] == m->loc1[id]) return "Location 重复";
        m->slot[id] = (int8_t)m->nvar; m->var[m->nvar++] = id;
    }
    // 用法：只许单个常量下标的访问链；片元端记下读到的分量
    for (uint32_t i = 5; i < n;) {
        const uint32_t wc = w[i] >> 16, op = w[i] & 0xffffu;
        if ((op == VP_OP_AC || op == VP_OP_IBAC) && wc >= 4 && ID_OK(w[i + 3]) && m->slot[w[i + 3]] >= 0) {
            const uint32_t v = w[i + 3], ix = wc == 5 ? w[i + 4] : 0;
            if (wc != 5 || !ID_OK(ix) || !m->is_const[ix] || m->c_val[ix] > 3) return "通用 varying 的访问链不是单个常量下标";
            if (sc == VP_SC_IN) m->read[m->loc1[v] - 1] |= (uint8_t)(1u << m->c_val[ix]);
        } else if (vp_takes_pointer(op)) {   // 只查会拿指针作操作数的指令（别的指令里同值的字是字面量，不是用法）
            for (uint32_t k = 1; k < wc; k++) if (ID_OK(w[i + k]) && m->slot[w[i + k]] >= 0) return "通用 varying 有整变量用法";
        }
        i += wc;
    }
#undef ID_OK
    return NULL;
}

struct vp_buf { uint32_t *w; uint32_t n, cap; int bad; };
static void vp_put(struct vp_buf *b, uint32_t x) {
    if (b->bad) return;
    if (b->n == b->cap) { uint32_t c = b->cap ? b->cap * 2 : 4096; uint32_t *p = realloc(b->w, (size_t)c * 4); if (!p) { b->bad = 1; return; } b->w = p; b->cap = c; }
    b->w[b->n++] = x;
}
static void vp_put_ins(struct vp_buf *b, uint32_t op, int cnt, const uint32_t *ops) { vp_put(b, ((uint32_t)(cnt + 1) << 16) | op); for (int k = 0; k < cnt; k++) vp_put(b, ops[k]); }

struct vp_place { int8_t loc, comp, n; uint8_t mask; };   // 打包后：新 Location、起始分量、分量数、原分量位（loc < 0 = 片元不读，改私有）

struct vp_rw {   // 一端改写时新增的类型 / 常量 / 变量
    struct vp_mod *m; struct vp_buf extra; uint32_t next;
};
static uint32_t vp_rw_new(struct vp_rw *r) { return r->next++; }
static uint32_t vp_rw_vec(struct vp_rw *r, uint32_t n, uint32_t *cache) {
    if (n == 1) return r->m->f32;
    if (cache[n]) return cache[n];
    for (uint32_t id = 1; id < r->m->bound; id++) if (r->m->vec_ct[id] == r->m->f32 && r->m->vec_n[id] == n) return cache[n] = id;
    const uint32_t id = vp_rw_new(r), ops[3] = { id, r->m->f32, n }; vp_put_ins(&r->extra, VP_OP_TVEC, 3, ops); return cache[n] = id;
}
static uint32_t vp_rw_ptr(struct vp_rw *r, uint32_t sc, uint32_t pt, uint32_t (*cache)[3], int *ncache) {
    for (int k = 0; k < *ncache; k++) if (cache[k][0] == sc && cache[k][1] == pt) return cache[k][2];
    uint32_t id = 0;
    for (uint32_t x = 1; x < r->m->bound && !id; x++) if (r->m->ptr_pt[x] == pt && r->m->ptr_sc[x] == sc && r->m->ptr_pt[x]) id = x;
    if (!id) { id = vp_rw_new(r); const uint32_t ops[3] = { id, sc, pt }; vp_put_ins(&r->extra, VP_OP_TPTR, 3, ops); }
    if (*ncache < 16) { cache[*ncache][0] = sc; cache[*ncache][1] = pt; cache[*ncache][2] = id; (*ncache)++; }
    return id;
}
static uint32_t vp_rw_const(struct vp_rw *r, uint32_t ty, uint32_t v, uint32_t (*cache)[3], int *ncache) {
    for (int k = 0; k < *ncache; k++) if (cache[k][0] == ty && cache[k][1] == v) return cache[k][2];
    uint32_t id = 0;
    for (uint32_t x = 1; x < r->m->bound && !id; x++) if (r->m->is_const[x] && r->m->c_ty[x] == ty && r->m->c_val[x] == v) id = x;
    if (!id) { id = vp_rw_new(r); const uint32_t ops[3] = { ty, id, v }; vp_put_ins(&r->extra, VP_OP_CONST, 3, ops); }
    if (*ncache < 16) { cache[*ncache][0] = ty; cache[*ncache][1] = v; cache[*ncache][2] = id; (*ncache)++; }
    return id;
}

// 按 pl（按原 Location 索引）改写一端；sc = 本端存储类。先把要新增的类型 / 常量 / 垃圾变量全分配好，再一遍输出。
static uint32_t *vp_rewrite(struct vp_mod *m, uint32_t sc, const struct vp_place *pl, uint32_t *outn) {
    struct vp_rw r = { .m = m, .next = m->bound };
    uint32_t vcache[5] = {0}, pcache[16][3], ccache[16][3]; int np = 0, nc = 0;
    const int v14 = m->w[1] >= 0x00010400u;   // SPIR-V 1.4 起入口接口要列出全部全局变量（含私有）
    struct vp_buf vars = {0}, o = {0};
    for (int k = 0; k < m->nvar; k++) {        // 变量改类型（挪到第一个函数前，排在新类型之后）
        const uint32_t v = m->var[k]; const struct vp_place *p = &pl[m->loc1[v] - 1];
        const uint32_t pt = p->loc >= 0 ? vp_rw_ptr(&r, sc, vp_rw_vec(&r, (uint32_t)p->n, vcache), pcache, &np)
                                        : vp_rw_ptr(&r, VP_SC_PRIV, vp_rw_vec(&r, 4, vcache), pcache, &np);
        const uint32_t ops[3] = { pt, v, p->loc >= 0 ? sc : VP_SC_PRIV }; vp_put_ins(&vars, VP_OP_VAR, 3, ops);
    }
    const uint32_t pf_priv = vp_rw_ptr(&r, VP_SC_PRIV, m->f32, pcache, &np);
    uint32_t junk = 0;
    for (uint32_t i = 5; i < m->n; i += m->w[i] >> 16) {   // 预扫访问链：新下标常量、垃圾变量
        const uint32_t wc = m->w[i] >> 16, op = m->w[i] & 0xffffu; const uint32_t *in = m->w + i;
        if ((op != VP_OP_AC && op != VP_OP_IBAC) || wc != 5 || in[3] >= m->bound || m->slot[in[3]] < 0) continue;
        const struct vp_place *p = &pl[m->loc1[in[3]] - 1]; const uint32_t ci = m->c_val[in[4]];
        if (p->loc < 0) continue;
        if (!(p->mask & (1u << ci))) { if (!junk) junk = vp_rw_new(&r); continue; }
        uint32_t idx = 0; for (uint32_t c = 0; c < ci; c++) idx += (p->mask >> c) & 1u;
        if (p->n > 1) (void)vp_rw_const(&r, m->c_ty[in[4]], idx, ccache, &nc);
    }
    if (junk) { const uint32_t ops[3] = { pf_priv, junk, VP_SC_PRIV }; vp_put_ins(&vars, VP_OP_VAR, 3, ops); }
    for (uint32_t k = 0; k < 5; k++) vp_put(&o, m->w[k]);
    for (uint32_t i = 5; i < m->n;) {
        const uint32_t wc = m->w[i] >> 16, op = m->w[i] & 0xffffu; const uint32_t *in = m->w + i;
        i += wc;
        if (in == m->w + m->first_func) {        // 新类型 / 常量，再是改过的变量
            for (uint32_t k = 0; k < r.extra.n; k++) vp_put(&o, r.extra.w[k]);
            for (uint32_t k = 0; k < vars.n; k++) vp_put(&o, vars.w[k]);
        }
        if (op == VP_OP_VAR && wc >= 3 && in[2] < m->bound && m->slot[in[2]] >= 0) continue;   // 已挪走
        if (op == VP_OP_DECO && in[1] < m->bound && m->slot[in[1]] >= 0) {
            const struct vp_place *p = &pl[m->loc1[in[1]] - 1];
            if (p->loc < 0) continue;                                    // 改私有：修饰全去掉
            if (in[2] == VP_D_LOC) {
                const uint32_t a[3] = { in[1], VP_D_LOC, (uint32_t)p->loc }, c[3] = { in[1], VP_D_COMP, (uint32_t)p->comp };
                vp_put_ins(&o, VP_OP_DECO, 3, a); vp_put_ins(&o, VP_OP_DECO, 3, c); continue;
            }
        }
        if (op == VP_OP_ENTRY) {
            uint32_t j = 3; while (j < wc && (in[j] >> 24) != 0) j++;    // 名字字面量：最后一个字的最高字节是 0
            j++;
            const uint32_t start = o.n; vp_put(&o, 0);
            for (uint32_t k = 1; k < j && k < wc; k++) vp_put(&o, in[k]);
            for (uint32_t k = j; k < wc; k++) {
                const int dead = in[k] < m->bound && m->slot[in[k]] >= 0 && pl[m->loc1[in[k]] - 1].loc < 0;
                if (!dead || v14) vp_put(&o, in[k]);
            }
            if (v14 && junk) vp_put(&o, junk);
            if (!o.bad) o.w[start] = ((o.n - start) << 16) | VP_OP_ENTRY;
            continue;
        }
        if ((op == VP_OP_AC || op == VP_OP_IBAC) && wc == 5 && in[3] < m->bound && m->slot[in[3]] >= 0) {
            const uint32_t v = in[3], ci = m->c_val[in[4]]; const struct vp_place *p = &pl[m->loc1[v] - 1];
            if (p->loc < 0) { const uint32_t a[4] = { pf_priv, in[2], v, in[4] }; vp_put_ins(&o, op, 4, a); continue; }
            if (!(p->mask & (1u << ci))) { const uint32_t a[3] = { pf_priv, in[2], junk }; vp_put_ins(&o, op, 3, a); continue; }
            uint32_t idx = 0; for (uint32_t c = 0; c < ci; c++) idx += (p->mask >> c) & 1u;
            if (p->n == 1) { const uint32_t a[3] = { in[1], in[2], v }; vp_put_ins(&o, op, 3, a); }
            else { const uint32_t a[4] = { in[1], in[2], v, vp_rw_const(&r, m->c_ty[in[4]], idx, ccache, &nc) }; vp_put_ins(&o, op, 4, a); }
            continue;
        }
        for (uint32_t k = 0; k < wc; k++) vp_put(&o, in[k]);
    }
    const int bad = o.bad || r.extra.bad || vars.bad;
    free(vars.w); free(r.extra.w);
    if (bad) { free(o.w); return NULL; }
    o.w[3] = r.next; *outn = o.n; return o.w;
}

// 本模块 Input（output=0）或 Output（output=1）通用 varying 个数（带 Location 的变量）；非法 SPIR-V 返回 -1。
static int nvn_vk_vpack_count(const uint32_t *w, uint32_t n, int output) {
    struct vp_mod m; const char *e = vp_mod_parse(&m, w, n, output ? VP_SC_OUT : VP_SC_IN);
    const int r = e ? -1 : m.nvar; vp_mod_free(&m); return r;
}


// 按片元实际读到的分量把两端打包：片元读的分量重排进更少的 Location（插值修饰相同的才合槽）；片元不读的顶点输出改成私有变量，
//   顶点写了、片元不读的分量改写到私有垃圾变量。成功返回打包后的槽数（小于原片元读到的槽数），*ovs / *ofs 为 malloc 出的新模块（调用方 free）；
//   不能打包或不省槽返回 -1，*why 给原因（静态字符串）。
static int nvn_vk_vpack_link(const uint32_t *vs, uint32_t vn, const uint32_t *fs, uint32_t fn,
                      uint32_t **ovs, uint32_t *ovn, uint32_t **ofs, uint32_t *ofn, int *before, const char **why) {
    struct vp_mod a, b; int ret = -1; *ovs = *ofs = NULL; if (before) *before = 0;
    const char *e = vp_mod_parse(&a, vs, vn, VP_SC_OUT);
    const char *e2 = vp_mod_parse(&b, fs, fn, VP_SC_IN);
    if (e || e2) { *why = e ? e : e2; goto out; }
    struct vp_place pl[VP_LOCS]; memset(pl, -1, sizeof pl);
    int nread = 0, order[VP_LOCS], no = 0; uint8_t cls[VP_LOCS] = {0};
    for (int k = 0; k < b.nvar; k++) {
        const int L = (int)b.loc1[b.var[k]] - 1; if (!b.read[L]) continue;
        int have = 0; for (int j = 0; j < a.nvar; j++) if ((int)a.loc1[a.var[j]] - 1 == L) have = 1;
        if (!have) { *why = "片元读的 Location 顶点没写"; goto out; }
        pl[L].mask = b.read[L]; pl[L].n = (int8_t)__builtin_popcount(b.read[L]); cls[L] = b.interp[b.var[k]];
        order[no++] = L; nread++;
    }
    if (before) *before = nread;
    for (int x = 1; x < no; x++) for (int y = x; y > 0 && pl[order[y]].n > pl[order[y - 1]].n; y--) { int t = order[y]; order[y] = order[y - 1]; order[y - 1] = t; }
    int fill[VP_LOCS], scls[VP_LOCS], ns = 0;   // 首次适配（大的先放）；插值修饰不同的不合槽
    for (int x = 0; x < no; x++) {
        const int L = order[x]; int s = 0;
        for (; s < ns; s++) if (scls[s] == cls[L] && fill[s] + pl[L].n <= 4) break;
        if (s == ns) { fill[ns] = 0; scls[ns] = cls[L]; ns++; }
        pl[L].loc = (int8_t)s; pl[L].comp = (int8_t)fill[s]; fill[s] += pl[L].n;
    }
    if (ns >= nread) { *why = "打包不省槽"; goto out; }
    *ovs = vp_rewrite(&a, VP_SC_OUT, pl, ovn); *ofs = vp_rewrite(&b, VP_SC_IN, pl, ofn);
    if (!*ovs || !*ofs) { free(*ovs); free(*ofs); *ovs = *ofs = NULL; *why = "内存不足"; goto out; }
    ret = ns; *why = "";
out:
    vp_mod_free(&a); vp_mod_free(&b); return ret;
}

#endif
