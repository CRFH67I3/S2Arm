// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// Vulkan module rewrite: inline every function that (directly or through its callees) contains a subgroup operation
// into its callers, until no subgroup operation is left outside an entry point.
//
// Qualcomm's Adreno 7xx compiler (libllvm-qgl.so, several driver builds on Adreno 732 / 750) dies with a null read at
// +0x48 while building pipelines whose module has a subgroup operation inside a called function; the same modules build
// on Adreno 830 and elsewhere. Two kinds of such functions reach the device: the generator's helpers (SHFL is emitted as
// a helper that calls OpGroupNonUniformShuffle) and the game's own subroutines (Maxwell CAL / RET, translated to SPIR-V
// functions) that use VOTE / SHFL and call those helpers. The first version only took one callee shape (one block,
// OpReturnValue, no calls, id-only operands); a game subroutine (void, OpCompositeExtract with literal indices, eleven
// calls to the SHFL helper) made the whole module "unsupported", it went to the driver unchanged and crashed (D-Y6PJ).
//
// Now: S = non-entry functions that contain a subgroup operation or call a function in S. Functions in S are processed
// callees first (call graph order; recursion is invalid SPIR-V and is rejected), every call into S is inlined, and the
// functions in S are removed. Inlining a call site:
//   - the callee's OpVariables move to the start of the caller's first block, one set per call site;
//   - every id the callee defines is renumbered per call site, parameters become the call's arguments, decorations on
//     the callee's ids are copied to the new ids (NoContraction / RelaxedPrecision keep their meaning);
//   - one block that ends in its only return: the body is spliced in place, the call's result is an OpCopyObject;
//   - several blocks, one return that is outside every construct of the callee: the call's block is split at the call,
//     the callee's blocks follow, the return becomes a branch to the rest of the block (a new block);
//   - otherwise (several returns, or a return inside a selection): the callee's blocks are wrapped in a loop that runs
//     once (header -> callee entry; every return -> break to the loop's merge, which starts the rest of the block; the
//     result comes from an OpPhi there). A return inside a loop of the callee would need a two-level break: rejected.
//   - when the call's block is a loop header and the callee has several blocks, the header keeps its OpPhis and
//     OpLoopMerge and branches to a new block that holds the rest (the header must stay the back edge's target).
//   - a block that was split: OpPhis that named it as a predecessor now name the block that ends with its terminator.
// Every operand is classified by opcode (ids are renumbered, literals are not). An opcode this file does not know,
// inside a function in S, rejects the module (it would be unsafe to guess which words are ids).
//
// Done on the device for every module, so the offline library already shipped inside .s2arm packs is covered without
// re-packing. Result: NVK_SGI_INLINED with the rewritten module, NVK_SGI_UNCHANGED (no function in S), or
// NVK_SGI_UNSUPPORTED (module left as it is; nvn_vk_sg_inline_ex also says why and, for an unknown opcode, which).
#pragma once
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

enum { NVK_SGI_UNCHANGED = 0, NVK_SGI_INLINED = 1, NVK_SGI_UNSUPPORTED = -1 };
enum { NVK_SGI_MAX_FN = 512, NVK_SGI_MAX_BLOCKS = 8192 };
#define NVK_SGI_MAX_WORDS (1u << 24)
enum {
    NVK_SGI_WHY_NONE = 0, NVK_SGI_WHY_INPUT, NVK_SGI_WHY_LIMIT, NVK_SGI_WHY_RECURSION, NVK_SGI_WHY_OPCODE,
    NVK_SGI_WHY_RETURN_IN_LOOP, NVK_SGI_WHY_SWITCH64, NVK_SGI_WHY_GROUP_DECORATE, NVK_SGI_WHY_MEMORY,
};
static inline const char *nvk_sgi_why_name(int why) {
    switch (why) {
    case NVK_SGI_WHY_INPUT: return "malformed module";
    case NVK_SGI_WHY_LIMIT: return "size limit";
    case NVK_SGI_WHY_RECURSION: return "recursive calls";
    case NVK_SGI_WHY_OPCODE: return "unknown opcode in a function to inline";
    case NVK_SGI_WHY_RETURN_IN_LOOP: return "return inside a loop of a function to inline";
    case NVK_SGI_WHY_SWITCH64: return "64-bit OpSwitch in a function to inline";
    case NVK_SGI_WHY_GROUP_DECORATE: return "OpGroupDecorate on an id of a function to inline";
    case NVK_SGI_WHY_MEMORY: return "out of memory";
    default: return "none";
    }
}

static inline int nvk_sgi_subgroup_op(uint32_t op) {
    return (op >= 261 && op <= 270) || (op >= 333 && op <= 366) || op == 4421 || op == 4422 || (op >= 4428 && op <= 4432) ||
           op == 5296;
}
static inline int nvk_sgi_terminator(uint32_t op) { return (op >= 249 && op <= 255) || op == 4416; }

// Opcodes whose every word after the opcode word is an id (result type, result, operands), or that have no operands.
static inline int nvk_sgi_ids_only(uint32_t op) {
    if (op == 0 || op == 1 || op == 57 || op == 60 || op == 65 || op == 66 || op == 67 || op == 69 || op == 70) return 1;
    if (op == 77 || op == 78 || op == 80 || op == 83 || op == 84 || op == 86 || op == 100) return 1;
    if (op >= 103 && op <= 107) return 1;                              // image queries
    if (op >= 109 && op <= 124) return 1;                              // conversions, Bitcast
    if (op >= 126 && op <= 152) return 1;                              // arithmetic, Dot, carries
    if (op >= 154 && op <= 191) return 1;                              // Any .. FUnordGreaterThanEqual (incl. Select)
    if (op >= 194 && op <= 205) return 1;                              // shifts, bitwise, bit field, BitReverse, BitCount
    if (op >= 207 && op <= 215) return 1;                              // derivatives
    if (op >= 218 && op <= 220) return 1;                              // EmitVertex, EndPrimitive, EmitStreamVertex
    if (op == 224 || op == 225) return 1;                              // barriers (scope / semantics are ids)
    if (op >= 227 && op <= 242) return 1;                              // atomics
    if (op == 245 || op == 248 || op == 249 || (op >= 252 && op <= 255)) return 1;  // Phi, Label, Branch, Kill, Return(Value), Unreachable
    if (op == 261 || op == 262 || op == 263) return 1;                 // GroupAll / Any / Broadcast
    if (op == 316 || op == 317) return 1;                              // ImageSparseTexelsResident, NoLine
    if ((op >= 333 && op <= 341) || (op >= 343 && op <= 348) || op == 365 || op == 366) return 1;
    if (op >= 400 && op <= 403) return 1;                              // CopyLogical, PtrEqual / NotEqual / Diff
    if (op == 4416 || op == 4421 || op == 4422 || (op >= 4428 && op <= 4432)) return 1;
    if (op == 5056 || op == 5296 || op == 5380 || op == 5381 || op == 6035) return 1;
    return 0;
}
// Where the result id sits (2: after the result type; 1: OpLabel; 0: no result). Only for opcodes nvk_sgi_remap knows.
static inline uint32_t nvk_sgi_res(uint32_t op) {
    if (op == 248) return 1;
    if (op == 0 || op == 8 || op == 317 || (op >= 62 && op <= 64) || op == 99 || (op >= 218 && op <= 220) || op == 224 ||
        op == 225 || op == 228 || (op >= 246 && op <= 257) || op == 4416 || op == 5380)
        return 0;
    return 2;
}
// Image operands mask position of the image instructions (0: not one).
static inline uint32_t nvk_sgi_image_mask(uint32_t op) {
    switch (op) {
    case 87: case 88: case 91: case 92: case 95: case 98: case 305: case 306: case 309: case 310: case 313: case 320: return 5;
    case 89: case 90: case 93: case 94: case 96: case 97: case 307: case 308: case 311: case 312: case 314: case 315: return 6;
    case 99: return 4;
    default: return 0;
    }
}

struct nvk_sgi_buf { uint32_t *p; size_t n, cap; };
static inline uint32_t *nvk_sgi_take(struct nvk_sgi_buf *b, size_t k) {
    if (b->n + k > NVK_SGI_MAX_WORDS) return NULL;
    if (b->n + k > b->cap) {
        size_t c = b->cap ? b->cap : 256;
        while (c < b->n + k) c *= 2;
        uint32_t *p = realloc(b->p, c * sizeof *p);
        if (!p) return NULL;
        b->p = p; b->cap = c;
    }
    uint32_t *r = b->p + b->n; b->n += k; return r;
}
static inline int nvk_sgi_put(struct nvk_sgi_buf *b, const uint32_t *s, size_t k) {
    uint32_t *d = nvk_sgi_take(b, k); if (!d) return -1;
    memcpy(d, s, k * sizeof *s); return 0;
}

// Per-module state. Id arrays grow with the bound.
struct nvk_sgi_fninfo {
    uint32_t id, beg, end;         // offsets in the input module
    int entry, sg, in_s, state;    // state: 0 unvisited, 1 on the DFS stack, 2 done
    struct nvk_sgi_buf body;       // processed body (functions in S)
    // Shape of the processed body (functions in S): offsets into body.p
    uint32_t rt, nonvoid, nparam, param0, vb, ve, nblock, nret, ret_label, ret_val;
    int single, nowrap;
    uint32_t *blk;                 // per block: label offset, terminator offset
    uint32_t *locs; uint32_t nlocs;
};
struct nvk_sgi_ctx {
    uint32_t next, cap, gen, bound;
    uint32_t *map, *stamp, *dhead;
    uint8_t *sloc;                 // id defined in a function in S (input ids only)
    struct nvk_sgi_buf decw;       // decoration instructions on ids of functions in S and on their copies
    uint32_t *doff, *dnext; uint32_t ndec, dcap;
    uint32_t *fidx;                // function id -> 1 + index
    uint32_t void_t[8]; uint32_t nvoid;
    int why; uint32_t detail;
};
static inline int nvk_sgi_ids(struct nvk_sgi_ctx *c, uint32_t need) {
    if (need <= c->cap) return 0;
    if (need > NVK_SGI_MAX_WORDS) { c->why = NVK_SGI_WHY_LIMIT; return -1; }
    uint32_t nc = c->cap ? c->cap : 1024;
    while (nc < need) nc *= 2;
    uint32_t *m = realloc(c->map, (size_t)nc * sizeof *m); if (!m) goto oom; c->map = m;
    uint32_t *s = realloc(c->stamp, (size_t)nc * sizeof *s); if (!s) goto oom; c->stamp = s;
    uint32_t *h = realloc(c->dhead, (size_t)nc * sizeof *h); if (!h) goto oom; c->dhead = h;
    memset(c->stamp + c->cap, 0, (size_t)(nc - c->cap) * sizeof *s);
    memset(c->dhead + c->cap, 0, (size_t)(nc - c->cap) * sizeof *h);
    c->cap = nc;
    return 0;
oom:
    c->why = NVK_SGI_WHY_MEMORY; return -1;
}
static inline uint32_t nvk_sgi_m(const struct nvk_sgi_ctx *c, uint32_t id) {
    return id < c->cap && c->stamp[id] == c->gen ? c->map[id] : id;
}
// Decoration store: one chain per target id.
static inline int nvk_sgi_dec_add(struct nvk_sgi_ctx *c, const uint32_t *ins, uint32_t target) {
    if (c->ndec == c->dcap) {
        uint32_t nc = c->dcap ? c->dcap * 2 : 64;
        uint32_t *o = realloc(c->doff, nc * sizeof *o); if (!o) return -1; c->doff = o;
        uint32_t *x = realloc(c->dnext, nc * sizeof *x); if (!x) return -1; c->dnext = x;
        c->dcap = nc;
    }
    const uint32_t off = (uint32_t)c->decw.n;
    if (nvk_sgi_put(&c->decw, ins, ins[0] >> 16)) return -1;
    c->decw.p[off + 1] = target;
    c->doff[c->ndec] = off; c->dnext[c->ndec] = c->dhead[target]; c->dhead[target] = ++c->ndec;
    return 0;
}
static inline int nvk_sgi_dec_clone(struct nvk_sgi_ctx *c, uint32_t from, uint32_t to) {
    for (uint32_t e = from < c->cap ? c->dhead[from] : 0; e; e = c->dnext[e - 1]) {
        uint32_t tmp[64]; const uint32_t *src = c->decw.p + c->doff[e - 1]; const uint32_t wc = src[0] >> 16;
        if (wc > 64) { c->why = NVK_SGI_WHY_LIMIT; return -1; }
        memcpy(tmp, src, wc * sizeof *tmp);   // the store may move while appending
        if (nvk_sgi_dec_add(c, tmp, to)) { c->why = NVK_SGI_WHY_MEMORY; return -1; }
    }
    return 0;
}

// Copy one instruction, renumbering its id operands through the current call site's map. -1: unknown layout.
static inline int nvk_sgi_memops(const struct nvk_sgi_ctx *c, uint32_t *d, const uint32_t *s, uint32_t k, uint32_t wc, int sets) {
    for (int set = 0; set < sets && k < wc; set++) {
        const uint32_t mask = s[k++];
        if (mask & 0x2) k++;                                        // Aligned: literal
        if (mask & 0x8) { if (k >= wc) return -1; d[k] = nvk_sgi_m(c, s[k]); k++; }    // MakePointerAvailable: scope id
        if (mask & 0x10) { if (k >= wc) return -1; d[k] = nvk_sgi_m(c, s[k]); k++; }   // MakePointerVisible: scope id
    }
    return k == wc ? 0 : -1;
}
static inline int nvk_sgi_remap(const struct nvk_sgi_ctx *c, uint32_t *d, const uint32_t *s) {
    const uint32_t wc = s[0] >> 16, op = s[0] & 0xffff;
    memcpy(d, s, wc * sizeof *s);
#define NVK_SGI_M(k) do { if ((k) < wc) d[k] = nvk_sgi_m(c, s[k]); } while (0)
    uint32_t mi = nvk_sgi_image_mask(op);
    if (mi) {
        if (wc < mi) return -1;
        for (uint32_t k = 1; k < wc; k++) if (k != mi) NVK_SGI_M(k);
        return 0;
    }
    switch (op) {
    case 59: NVK_SGI_M(1); NVK_SGI_M(2); NVK_SGI_M(4); return wc >= 4 && wc <= 5 ? 0 : -1;   // Variable: storage class literal
    case 61: NVK_SGI_M(1); NVK_SGI_M(2); NVK_SGI_M(3); return wc < 4 ? -1 : nvk_sgi_memops(c, d, s, 4, wc, 1);
    case 62: NVK_SGI_M(1); NVK_SGI_M(2); return wc < 3 ? -1 : nvk_sgi_memops(c, d, s, 3, wc, 1);
    case 63: NVK_SGI_M(1); NVK_SGI_M(2); return wc < 3 ? -1 : nvk_sgi_memops(c, d, s, 3, wc, 2);
    case 64: NVK_SGI_M(1); NVK_SGI_M(2); NVK_SGI_M(3); return wc < 4 ? -1 : nvk_sgi_memops(c, d, s, 4, wc, 2);
    case 68: NVK_SGI_M(1); NVK_SGI_M(2); NVK_SGI_M(3); return wc == 5 ? 0 : -1;   // ArrayLength: member literal
    case 79: for (uint32_t k = 1; k <= 4; k++) NVK_SGI_M(k); return wc >= 5 ? 0 : -1;   // VectorShuffle: components
    case 81: for (uint32_t k = 1; k <= 3; k++) NVK_SGI_M(k); return wc >= 4 ? 0 : -1;   // CompositeExtract: indices
    case 82: for (uint32_t k = 1; k <= 4; k++) NVK_SGI_M(k); return wc >= 5 ? 0 : -1;   // CompositeInsert: indices
    case 12: NVK_SGI_M(1); NVK_SGI_M(2); NVK_SGI_M(3); for (uint32_t k = 5; k < wc; k++) NVK_SGI_M(k); return wc >= 5 ? 0 : -1;
    case 8: NVK_SGI_M(1); return wc == 4 ? 0 : -1;                                     // Line: line / column literals
    case 246: NVK_SGI_M(1); NVK_SGI_M(2); return wc >= 4 ? 0 : -1;                    // LoopMerge: control + parameters
    case 247: NVK_SGI_M(1); return wc == 3 ? 0 : -1;                                  // SelectionMerge: control
    case 250: NVK_SGI_M(1); NVK_SGI_M(2); NVK_SGI_M(3); return wc >= 4 ? 0 : -1;     // BranchConditional: weights
    case 251:                                                                         // Switch, 32-bit selector
        if (wc < 3 || (wc - 3) % 2) return -1;
        NVK_SGI_M(1); NVK_SGI_M(2);
        for (uint32_t k = 4; k < wc; k += 2) NVK_SGI_M(k);
        return 0;
    case 256: case 257: NVK_SGI_M(1); return wc == 3 ? 0 : -1;                       // LifetimeStart / Stop: size
    case 342: case 349: case 350: case 351: case 352: case 353: case 354: case 355: case 356: case 357: case 358: case 359:
    case 360: case 361: case 362: case 363: case 364: case 264: case 265: case 266: case 267: case 268: case 269: case 270:
        // GroupOperation literal at word 4 (BallotBitCount, non-uniform arithmetic, Group* arithmetic)
        if (wc < 5) return -1;
        for (uint32_t k = 1; k < wc; k++) if (k != 4) NVK_SGI_M(k);
        return 0;
    default:
        if (!nvk_sgi_ids_only(op)) return -1;
        for (uint32_t k = 1; k < wc; k++) NVK_SGI_M(k);
        return 0;
    }
#undef NVK_SGI_M
}
static inline int nvk_sgi_copy(struct nvk_sgi_ctx *c, struct nvk_sgi_buf *o, const uint32_t *s) {
    uint32_t *d = nvk_sgi_take(o, s[0] >> 16);
    if (!d) { c->why = NVK_SGI_WHY_LIMIT; return -1; }
    if (nvk_sgi_remap(c, d, s)) { c->why = NVK_SGI_WHY_OPCODE; c->detail = s[0] & 0xffff; return -1; }
    return 0;
}
static inline int nvk_sgi_emit(struct nvk_sgi_ctx *c, struct nvk_sgi_buf *o, uint32_t wc_op, uint32_t a, uint32_t b, uint32_t x, uint32_t y) {
    const uint32_t v[5] = {wc_op, a, b, x, y};
    if (nvk_sgi_put(o, v, wc_op >> 16)) { c->why = NVK_SGI_WHY_LIMIT; return -1; }
    return 0;
}
static inline int nvk_sgi_is_void(const struct nvk_sgi_ctx *c, uint32_t t) {
    for (uint32_t i = 0; i < c->nvoid; i++) if (c->void_t[i] == t) return 1;
    return 0;
}

// Shape of a processed body of a function in S: parameters, first block's variables, blocks, returns, and whether the
// returns can be spliced without the run-once loop (dominators over the callee's own CFG).
static inline int nvk_sgi_shape(struct nvk_sgi_ctx *c, struct nvk_sgi_fninfo *f) {
    const uint32_t *b = f->body.p; const uint32_t n = (uint32_t)f->body.n;
    f->rt = b[1]; f->nonvoid = !nvk_sgi_is_void(c, b[1]);
    uint32_t i = b[0] >> 16, nb = 0, nl = 0;
    for (uint32_t j = i; j < n; j += b[j] >> 16) {
        const uint32_t op = b[j] & 0xffff;
        if (op == 248) nb++;
        if (op != 56) nl++;
    }
    if (!nb || nb > NVK_SGI_MAX_BLOCKS) { c->why = NVK_SGI_WHY_LIMIT; return -1; }
    f->blk = malloc((size_t)nb * 2 * sizeof *f->blk); f->locs = malloc((size_t)(nl ? nl : 1) * sizeof *f->locs);
    if (!f->blk || !f->locs) { c->why = NVK_SGI_WHY_MEMORY; return -1; }
    f->nparam = 0; f->param0 = 0; f->nblock = 0; f->nret = 0; f->nlocs = 0; f->vb = f->ve = 0;
    for (uint32_t j = i; j < n; j += b[j] >> 16) {
        const uint32_t op = b[j] & 0xffff, wc = b[j] >> 16;
        if (op == 55) { if (!f->nparam++) f->param0 = j; continue; }
        if (op == 56) break;
        if (op == 248) {
            f->blk[2 * f->nblock] = j; f->blk[2 * f->nblock + 1] = 0; f->nblock++;
            if (f->nblock == 1) {
                uint32_t k = j + wc;
                f->vb = k;
                while (k < n && ((b[k] & 0xffff) == 59 || (b[k] & 0xffff) == 8 || (b[k] & 0xffff) == 317)) k += b[k] >> 16;
                f->ve = k;
            }
        } else if (nvk_sgi_terminator(op) && f->nblock) {
            f->blk[2 * (f->nblock - 1) + 1] = j;
            if (op == 253 || op == 254) { f->nret++; f->ret_label = f->nblock - 1; f->ret_val = op == 254 ? b[j + 1] : 0; }
        }
        const uint32_t r = nvk_sgi_res(op);
        if (r && r < wc) f->locs[f->nlocs++] = b[j + r];
    }
    for (uint32_t k = 0; k < f->nblock; k++) if (!f->blk[2 * k + 1]) { c->why = NVK_SGI_WHY_INPUT; return -1; }
    f->single = f->nblock == 1 && f->nret == 1;
    f->nowrap = f->single;
    if (f->nblock == 1) return 0;
    // Dominators (bit sets) of the callee's blocks; label -> block through a sorted index.
    const uint32_t nbk = f->nblock, ww = (nbk + 63) / 64;
    uint64_t *dom = malloc((size_t)nbk * ww * sizeof *dom);
    uint32_t *lab = malloc((size_t)nbk * 2 * sizeof *lab), *pred = NULL, *npred = calloc(nbk + 1, sizeof *npred);
    uint64_t *tmp = malloc((size_t)ww * sizeof *tmp);
    int rc = -1;
    if (!dom || !lab || !npred || !tmp) { c->why = NVK_SGI_WHY_MEMORY; goto out; }
    for (uint32_t k = 0; k < nbk; k++) { lab[2 * k] = b[f->blk[2 * k] + 1]; lab[2 * k + 1] = k; }
    for (uint32_t k = 1; k < nbk; k++)   // insertion sort by label id (blocks are few)
        for (uint32_t m = k; m && lab[2 * (m - 1)] > lab[2 * m]; m--) {
            uint32_t t0 = lab[2 * m], t1 = lab[2 * m + 1];
            lab[2 * m] = lab[2 * (m - 1)]; lab[2 * m + 1] = lab[2 * (m - 1) + 1]; lab[2 * (m - 1)] = t0; lab[2 * (m - 1) + 1] = t1;
        }
#define NVK_SGI_BLK(id, out) do { uint32_t lo_ = 0, hi_ = nbk; (out) = UINT32_MAX; \
        while (lo_ < hi_) { uint32_t mid_ = (lo_ + hi_) / 2; if (lab[2 * mid_] < (id)) lo_ = mid_ + 1; else hi_ = mid_; } \
        if (lo_ < nbk && lab[2 * lo_] == (id)) (out) = lab[2 * lo_ + 1]; } while (0)
    // Edges: count, then fill (pred lists in CSR form).
    for (int pass = 0; pass < 2; pass++) {
        uint32_t *fill = NULL;
        if (pass) {
            for (uint32_t k = 0; k < nbk; k++) npred[k + 1] += npred[k];
            pred = malloc((size_t)(npred[nbk] ? npred[nbk] : 1) * sizeof *pred);
            fill = calloc(nbk, sizeof *fill);
            if (!pred || !fill) { free(fill); c->why = NVK_SGI_WHY_MEMORY; goto out; }
        }
        for (uint32_t k = 0; k < nbk; k++) {
            const uint32_t t = f->blk[2 * k + 1], op = b[t] & 0xffff, wc = b[t] >> 16;
            uint32_t succ[2] = {0, 0}, ns = 0;
            if (op == 249) { succ[0] = b[t + 1]; ns = 1; }
            else if (op == 250) { succ[0] = b[t + 2]; succ[1] = b[t + 3]; ns = 2; }
            for (uint32_t e = 0; e < ns || (op == 251 && e < 1 + (wc - 3) / 2); e++) {
                const uint32_t to = op == 251 ? (e ? b[t + 2 + 2 * e] : b[t + 2]) : succ[e];
                uint32_t s; NVK_SGI_BLK(to, s);
                if (s == UINT32_MAX) { free(fill); c->why = NVK_SGI_WHY_INPUT; goto out; }
                if (!pass) npred[s + 1]++;
                else pred[npred[s] + fill[s]++] = k;
            }
        }
        free(fill);
    }
#undef NVK_SGI_BLK
    for (uint32_t k = 0; k < nbk; k++) memset(dom + (size_t)k * ww, k ? 0xff : 0, ww * sizeof *dom);
    dom[0] = 1;
    for (int changed = 1; changed;) {
        changed = 0;
        for (uint32_t k = 1; k < nbk; k++) {
            if (npred[k] == npred[k + 1]) continue;   // unreachable: dominated by everything
            memset(tmp, 0xff, ww * sizeof *tmp);
            for (uint32_t p = npred[k]; p < npred[k + 1]; p++)
                for (uint32_t x = 0; x < ww; x++) tmp[x] &= dom[(size_t)pred[p] * ww + x];
            tmp[k / 64] |= 1ull << (k % 64);
            if (memcmp(tmp, dom + (size_t)k * ww, ww * sizeof *tmp)) { memcpy(dom + (size_t)k * ww, tmp, ww * sizeof *tmp); changed = 1; }
        }
    }
    // A return inside a construct: its block is dominated by the header and not by the header's merge block.
    int inside_sel = 0;
    for (uint32_t k = 0; k < nbk; k++) {
        const uint32_t t = f->blk[2 * k + 1], op = b[t] & 0xffff;
        if (op != 253 && op != 254) continue;
        for (uint32_t h = 0; h < nbk; h++) {
            const uint32_t ht = f->blk[2 * h + 1];
            // merge instruction of block h (if it is a header)
            uint32_t mj = 0;
            for (uint32_t j = f->blk[2 * h]; j < ht; j += b[j] >> 16) if ((b[j] & 0xffff) == 246 || (b[j] & 0xffff) == 247) mj = j;
            if (!mj) continue;
            uint32_t mb = UINT32_MAX;
            for (uint32_t q = 0; q < nbk; q++) if (b[f->blk[2 * q] + 1] == b[mj + 1]) mb = q;
            const int hd = (int)(dom[(size_t)k * ww + h / 64] >> (h % 64) & 1);
            const int md = mb != UINT32_MAX && (int)(dom[(size_t)k * ww + mb / 64] >> (mb % 64) & 1);
            if (hd && !md) {
                if ((b[mj] & 0xffff) == 246) { c->why = NVK_SGI_WHY_RETURN_IN_LOOP; goto out; }
                inside_sel = 1;
            }
        }
    }
    f->nowrap = f->nret == 1 && !inside_sel;
    rc = 0;
out:
    free(dom); free(lab); free(pred); free(npred); free(tmp);
    return rc;
}

// Inline one call site (s points at the OpFunctionCall) of callee f into o; hoisted variables go to hv.
// *cur is the label of the block being written; it changes when the block is split.
static inline int nvk_sgi_site(struct nvk_sgi_ctx *c, const struct nvk_sgi_fninfo *f, const uint32_t *s,
                               struct nvk_sgi_buf *o, struct nvk_sgi_buf *hv, uint32_t *cur) {
    const uint32_t *b = f->body.p;
    if ((s[0] >> 16) != 4 + f->nparam) { c->why = NVK_SGI_WHY_INPUT; return -1; }
    if (nvk_sgi_ids(c, c->next + f->nlocs + 8)) return -1;
    // Map the callee's ids (previous site's entries go stale with the generation).
    if (++c->gen == 0) { memset(c->stamp, 0, (size_t)c->cap * sizeof *c->stamp); c->gen = 1; }
    uint32_t p = f->param0;
    for (uint32_t k = 0; k < f->nparam; k++, p += b[p] >> 16) {
        const uint32_t id = b[p + 2];
        if (id >= c->cap) { c->why = NVK_SGI_WHY_INPUT; return -1; }
        c->map[id] = s[4 + k]; c->stamp[id] = c->gen;
    }
    for (uint32_t k = 0; k < f->nlocs; k++) {
        const uint32_t id = f->locs[k];
        if (id >= c->cap) { c->why = NVK_SGI_WHY_INPUT; return -1; }
        c->map[id] = c->next++; c->stamp[id] = c->gen;
        if (nvk_sgi_dec_clone(c, id, c->map[id])) return -1;
    }
    for (uint32_t j = f->vb; j < f->ve; j += b[j] >> 16)
        if ((b[j] & 0xffff) == 59 && nvk_sgi_copy(c, hv, b + j)) return -1;
    const uint32_t res_t = s[1], res = s[2];
    if (f->single) {
        const uint32_t t = f->blk[1];
        for (uint32_t j = f->ve; j < t; j += b[j] >> 16) if (nvk_sgi_copy(c, o, b + j)) return -1;
        if (f->nonvoid && nvk_sgi_emit(c, o, 4u << 16 | 83, res_t, res, nvk_sgi_m(c, b[t + 1]), 0)) return -1;
        return 0;
    }
    const uint32_t first = nvk_sgi_m(c, b[f->blk[0] + 1]);
    const uint32_t hdr = f->nowrap ? 0 : c->next++, cont = f->nowrap ? 0 : c->next++, rest = c->next++;
    if (f->nowrap) {
        if (nvk_sgi_emit(c, o, 2u << 16 | 249, first, 0, 0, 0)) return -1;
    } else {
        if (nvk_sgi_emit(c, o, 2u << 16 | 249, hdr, 0, 0, 0) || nvk_sgi_emit(c, o, 2u << 16 | 248, hdr, 0, 0, 0) ||
            nvk_sgi_emit(c, o, 4u << 16 | 246, rest, cont, 0, 0) || nvk_sgi_emit(c, o, 2u << 16 | 249, first, 0, 0, 0))
            return -1;
    }
    struct nvk_sgi_buf phi = {0};
    int rc = -1;
    if (f->nonvoid && !f->nowrap && !nvk_sgi_take(&phi, 3)) { c->why = NVK_SGI_WHY_MEMORY; goto out; }
    for (uint32_t k = 0; k < f->nblock; k++) {
        const uint32_t lb = f->blk[2 * k], t = f->blk[2 * k + 1], top = b[t] & 0xffff;
        if (nvk_sgi_copy(c, o, b + lb)) goto out;
        for (uint32_t j = lb + (b[lb] >> 16); j < t; j += b[j] >> 16) {
            if (k == 0 && j >= f->vb && j < f->ve && (b[j] & 0xffff) == 59) continue;
            if (nvk_sgi_copy(c, o, b + j)) goto out;
        }
        if (top == 253 || top == 254) {
            if (f->nonvoid && !f->nowrap) {
                uint32_t *e = nvk_sgi_take(&phi, 2);
                if (!e) { c->why = NVK_SGI_WHY_MEMORY; goto out; }
                e[0] = nvk_sgi_m(c, b[t + 1]); e[1] = nvk_sgi_m(c, b[lb + 1]);
            }
            if (nvk_sgi_emit(c, o, 2u << 16 | 249, rest, 0, 0, 0)) goto out;
        } else if (nvk_sgi_copy(c, o, b + t)) goto out;
    }
    if (!f->nowrap && (nvk_sgi_emit(c, o, 2u << 16 | 248, cont, 0, 0, 0) || nvk_sgi_emit(c, o, 2u << 16 | 249, hdr, 0, 0, 0)))
        goto out;
    if (nvk_sgi_emit(c, o, 2u << 16 | 248, rest, 0, 0, 0)) goto out;
    if (f->nonvoid) {
        if (f->nowrap) {
            const uint32_t rt = f->blk[2 * f->ret_label + 1];
            if (nvk_sgi_emit(c, o, 4u << 16 | 83, res_t, res, nvk_sgi_m(c, b[rt + 1]), 0)) goto out;
        } else if (phi.n > 3) {
            phi.p[0] = (uint32_t)phi.n << 16 | 245; phi.p[1] = res_t; phi.p[2] = res;
            if (phi.n > 0xffff) { c->why = NVK_SGI_WHY_LIMIT; goto out; }
            if (nvk_sgi_put(o, phi.p, phi.n)) { c->why = NVK_SGI_WHY_LIMIT; goto out; }
        } else if (nvk_sgi_emit(c, o, 3u << 16 | 1, res_t, res, 0, 0)) goto out;   // no return reaches here: OpUndef
    }
    *cur = rest;
    rc = 0;
out:
    free(phi.p);
    return rc;
}

// Process one function (input words s[0..n), OpFunction .. OpFunctionEnd): inline every call into S. *sites counts.
static inline int nvk_sgi_function(struct nvk_sgi_ctx *c, struct nvk_sgi_fninfo *fns, const uint32_t *s, uint32_t n,
                                   struct nvk_sgi_buf *out, uint32_t *sites) {
    struct nvk_sgi_buf o = {0}, hv = {0}, ren = {0};
    size_t hv_at = 0;
    int rc = -1, first = 1;
    uint32_t i = 0;
#define NVK_SGI_CALLEE(ins) (((ins)[0] & 0xffff) == 57 && ((ins)[0] >> 16) >= 4 && (ins)[3] < c->bound && c->fidx[(ins)[3]] && \
                             fns[c->fidx[(ins)[3]] - 1].in_s ? &fns[c->fidx[(ins)[3]] - 1] : NULL)
    while (i < n && (s[i] & 0xffff) != 248) {   // OpFunction, parameters
        if (nvk_sgi_put(&o, s + i, s[i] >> 16)) { c->why = NVK_SGI_WHY_LIMIT; goto out; }
        i += s[i] >> 16;
    }
    while (i < n) {
        const uint32_t op = s[i] & 0xffff;
        if (op == 56) { if (nvk_sgi_put(&o, s + i, 1)) { c->why = NVK_SGI_WHY_LIMIT; goto out; } break; }
        if (op != 248) { c->why = NVK_SGI_WHY_INPUT; goto out; }
        const uint32_t label = s[i + 1];
        uint32_t t = i;
        while (t < n && !nvk_sgi_terminator(s[t] & 0xffff)) t += s[t] >> 16;
        if (t >= n) { c->why = NVK_SGI_WHY_INPUT; goto out; }
        // Loop header calling a multi-block callee: the header keeps its phis and OpLoopMerge, the rest moves on.
        uint32_t lm = 0; int split_hdr = 0;
        for (uint32_t j = i; j < t; j += s[j] >> 16) {
            if ((s[j] & 0xffff) == 246) lm = j;
            const struct nvk_sgi_fninfo *f = NVK_SGI_CALLEE(s + j);
            if (f && !f->single) split_hdr = 1;
        }
        split_hdr = split_hdr && lm;
        if (nvk_sgi_put(&o, s + i, 2)) { c->why = NVK_SGI_WHY_LIMIT; goto out; }
        uint32_t cur = label, j = i + 2;
        if (first) {
            while (j < t && ((s[j] & 0xffff) == 59 || (s[j] & 0xffff) == 8 || (s[j] & 0xffff) == 317)) {
                if (nvk_sgi_put(&o, s + j, s[j] >> 16)) { c->why = NVK_SGI_WHY_LIMIT; goto out; }
                j += s[j] >> 16;
            }
            hv_at = o.n; first = 0;
        }
        if (split_hdr) {
            while (j < t && (s[j] & 0xffff) == 245) {
                if (nvk_sgi_put(&o, s + j, s[j] >> 16)) { c->why = NVK_SGI_WHY_LIMIT; goto out; }
                j += s[j] >> 16;
            }
            if (nvk_sgi_ids(c, c->next + 1)) goto out;
            const uint32_t nb = c->next++;
            if (nvk_sgi_put(&o, s + lm, s[lm] >> 16) || nvk_sgi_emit(c, &o, 2u << 16 | 249, nb, 0, 0, 0) ||
                nvk_sgi_emit(c, &o, 2u << 16 | 248, nb, 0, 0, 0))
                goto out;
            cur = nb;
        }
        for (; j <= t; j += s[j] >> 16) {
            if (split_hdr && j == lm) continue;
            const struct nvk_sgi_fninfo *f = NVK_SGI_CALLEE(s + j);
            if (f) {
                if (nvk_sgi_site(c, f, s + j, &o, &hv, &cur)) goto out;
                ++*sites;
            } else if (nvk_sgi_put(&o, s + j, s[j] >> 16)) { c->why = NVK_SGI_WHY_LIMIT; goto out; }
        }
        if (cur != label) {
            uint32_t *r = nvk_sgi_take(&ren, 2);
            if (!r) { c->why = NVK_SGI_WHY_MEMORY; goto out; }
            r[0] = label; r[1] = cur;
        }
        i = t + (s[t] >> 16);
    }
#undef NVK_SGI_CALLEE
    // Assemble: everything up to the first block's variables, the hoisted variables, the rest.
    if (nvk_sgi_put(out, o.p, hv_at) || (hv.n && nvk_sgi_put(out, hv.p, hv.n)) || nvk_sgi_put(out, o.p + hv_at, o.n - hv_at)) {
        c->why = NVK_SGI_WHY_LIMIT; goto out;
    }
    if (ren.n) {   // split blocks: predecessors named by OpPhi
        uint32_t *w = out->p + (out->n - o.n - hv.n);
        const size_t wn = o.n + hv.n;
        for (size_t k = 0; k < wn; k += w[k] >> 16) {
            if ((w[k] & 0xffff) != 245) continue;
            for (uint32_t m = 4; m < (w[k] >> 16); m += 2)
                for (size_t r = 0; r < ren.n; r += 2) if (w[k + m] == ren.p[r]) { w[k + m] = ren.p[r + 1]; break; }
        }
    }
    rc = 0;
out:
    free(o.p); free(hv.p); free(ren.p);
    return rc;
}

static inline uint32_t *nvn_vk_sg_inline_ex(const uint32_t *w, uint32_t n, uint32_t *out_words, uint32_t *sites, int *status,
                                            int *why, uint32_t *detail) {
    *status = NVK_SGI_UNSUPPORTED; *out_words = 0; *sites = 0; *why = NVK_SGI_WHY_INPUT; *detail = 0;
    if (!w || n < 5 || w[0] != 0x07230203u || w[3] == 0 || w[3] > (1u << 22)) return NULL;
    const uint32_t bound = w[3];
    struct nvk_sgi_ctx c; memset(&c, 0, sizeof c);
    struct nvk_sgi_fninfo *fns = calloc(NVK_SGI_MAX_FN, sizeof *fns);
    uint32_t *entries = calloc(64, sizeof *entries), *order = calloc(NVK_SGI_MAX_FN, sizeof *order), *stack = NULL;
    struct nvk_sgi_buf out = {0}, kept = {0};
    uint32_t nfn = 0, nentry = 0, first_fn = 0, annot_end = 0, pre_end = 0, norder = 0, tail = 0;
    int ok = 0, has64 = 0;
    c.why = NVK_SGI_WHY_NONE;
    if (!fns || !entries || !order) { c.why = NVK_SGI_WHY_MEMORY; goto done; }
    c.fidx = calloc(bound, sizeof *c.fidx); c.sloc = calloc(bound, 1);
    if (!c.fidx || !c.sloc || nvk_sgi_ids(&c, bound + 64)) { if (!c.why) c.why = NVK_SGI_WHY_MEMORY; goto done; }
    c.next = bound; c.bound = bound; c.gen = 1;
    // Pass 1: sections, functions, entry points, own subgroup operations.
    struct nvk_sgi_fninfo *cur = NULL;
    for (uint32_t i = 5; i < n;) {
        const uint32_t wc = w[i] >> 16, op = w[i] & 0xffff;
        if (!wc || i + wc > n) { c.why = NVK_SGI_WHY_INPUT; goto done; }
        if (!cur && !first_fn) {
            if (op == 71 || op == 72 || op == 73 || op == 74 || op == 75 || op == 332 || op == 5632 || op == 5633) annot_end = i + wc;
            else if (!pre_end && !(op == 17 || op == 10 || op == 11 || op == 14 || op == 15 || op == 16 || op == 331 || op == 7 ||
                                   op == 4 || op == 3 || op == 2 || op == 5 || op == 6 || op == 330 || op == 0 || op == 8 || op == 317))
                pre_end = i;
            if (op == 21 && wc >= 3 && w[i + 2] == 64) has64 = 1;
            if (op == 19 && wc >= 2 && c.nvoid < 8) c.void_t[c.nvoid++] = w[i + 1];
        }
        if (op == 15 && wc >= 3) { if (nentry == 64) { c.why = NVK_SGI_WHY_LIMIT; goto done; } entries[nentry++] = w[i + 2]; }
        else if (op == 54) {
            if (cur || wc != 5 || w[i + 2] >= bound) { c.why = NVK_SGI_WHY_INPUT; goto done; }
            if (nfn == NVK_SGI_MAX_FN) { c.why = NVK_SGI_WHY_LIMIT; goto done; }
            if (!first_fn) first_fn = i;
            cur = &fns[nfn++]; cur->id = w[i + 2]; cur->beg = i; c.fidx[cur->id] = nfn;
        } else if (op == 56) {
            if (!cur) { c.why = NVK_SGI_WHY_INPUT; goto done; }
            cur->end = i; cur = NULL; tail = i + 1;
        } else if (cur && nvk_sgi_subgroup_op(op)) cur->sg = 1;
        i += wc;
    }
    if (cur) { c.why = NVK_SGI_WHY_INPUT; goto done; }
    if (!annot_end) annot_end = pre_end ? pre_end : first_fn;
    if (!first_fn) { *status = NVK_SGI_UNCHANGED; goto done; }
    for (uint32_t f = 0; f < nfn; f++) for (uint32_t e = 0; e < nentry; e++) if (entries[e] == fns[f].id) fns[f].entry = 1;
    // S: fixed point over calls.
    for (int changed = 1; changed;) {
        changed = 0;
        for (uint32_t f = 0; f < nfn; f++) {
            if (fns[f].entry || fns[f].in_s) continue;
            int in = fns[f].sg;
            for (uint32_t i = fns[f].beg; !in && i < fns[f].end; i += w[i] >> 16)
                if ((w[i] & 0xffff) == 57 && (w[i] >> 16) >= 4 && w[i + 3] < bound && c.fidx[w[i + 3]] && fns[c.fidx[w[i + 3]] - 1].in_s) in = 1;
            if (in) { fns[f].in_s = 1; changed = 1; }
        }
    }
    uint32_t ns = 0;
    for (uint32_t f = 0; f < nfn; f++) ns += (uint32_t)fns[f].in_s;
    if (!ns) { *status = NVK_SGI_UNCHANGED; goto done; }
    // Ids of functions in S; every instruction in them must have a known operand layout.
    for (uint32_t f = 0; f < nfn; f++) {
        if (!fns[f].in_s) continue;
        c.sloc[fns[f].id] = 1;
        for (uint32_t i = fns[f].beg + (w[fns[f].beg] >> 16); i < fns[f].end; i += w[i] >> 16) {
            const uint32_t op = w[i] & 0xffff, wc = w[i] >> 16;
            if (op != 55 && !nvk_sgi_ids_only(op) && !nvk_sgi_image_mask(op)) {
                // layouts nvk_sgi_remap knows besides the id-only ones
                switch (op) {
                case 59: case 61: case 62: case 63: case 64: case 68: case 79: case 81: case 82: case 12: case 8: case 246: case 247:
                case 248: case 250: case 251: case 256: case 257: case 342: case 264: case 265: case 266: case 267: case 268: case 269: case 270:
                    break;
                default:
                    if (op >= 349 && op <= 364) break;
                    c.why = NVK_SGI_WHY_OPCODE; c.detail = op; goto done;
                }
            }
            if (op == 251 && has64) { c.why = NVK_SGI_WHY_SWITCH64; goto done; }
            const uint32_t r = op == 55 ? 2 : nvk_sgi_res(op);
            if (r && r < wc) { if (w[i + r] >= bound) { c.why = NVK_SGI_WHY_INPUT; goto done; } c.sloc[w[i + r]] = 1; }
        }
    }
    // Decorations on ids of functions in S go to the store (copied per call site, dropped with the function).
    for (uint32_t i = 5; i < first_fn; i += w[i] >> 16) {
        const uint32_t op = w[i] & 0xffff, wc = w[i] >> 16;
        if ((op == 71 || op == 332 || op == 5632) && wc >= 3 && w[i + 1] < bound && c.sloc[w[i + 1]]) {
            if (nvk_sgi_dec_add(&c, w + i, w[i + 1])) { c.why = NVK_SGI_WHY_MEMORY; goto done; }
        }
        if (op == 74) for (uint32_t k = 2; k < wc; k++) if (w[i + k] < bound && c.sloc[w[i + k]]) { c.why = NVK_SGI_WHY_GROUP_DECORATE; goto done; }
    }
    // Callees first: DFS post-order over calls inside S.
    stack = malloc((size_t)NVK_SGI_MAX_FN * 2 * sizeof *stack);
    if (!stack) { c.why = NVK_SGI_WHY_MEMORY; goto done; }
    for (uint32_t r = 0; r < nfn; r++) {
        if (!fns[r].in_s || fns[r].state) continue;
        uint32_t sp = 0;
        stack[sp++] = r; stack[sp++] = fns[r].beg; fns[r].state = 1;
        while (sp) {
            const uint32_t f = stack[sp - 2];
            uint32_t i = stack[sp - 1];
            uint32_t next_f = UINT32_MAX;
            while (i < fns[f].end) {
                const uint32_t op = w[i] & 0xffff;
                const uint32_t at = i; i += w[i] >> 16;
                if (op == 57 && (w[at] >> 16) >= 4 && w[at + 3] < bound && c.fidx[w[at + 3]]) {
                    const uint32_t g = c.fidx[w[at + 3]] - 1;
                    if (!fns[g].in_s) continue;
                    if (fns[g].state == 1) { c.why = NVK_SGI_WHY_RECURSION; goto done; }
                    if (!fns[g].state) { next_f = g; break; }
                }
            }
            stack[sp - 1] = i;
            if (next_f != UINT32_MAX) {
                if (sp + 2 > NVK_SGI_MAX_FN * 2) { c.why = NVK_SGI_WHY_LIMIT; goto done; }
                stack[sp++] = next_f; stack[sp++] = fns[next_f].beg; fns[next_f].state = 1;
            } else {
                fns[f].state = 2; order[norder++] = f; sp -= 2;
            }
        }
    }
    // Functions in S (callees first), then the module with the kept functions.
    uint32_t total = 0;
    for (uint32_t k = 0; k < norder; k++) {
        struct nvk_sgi_fninfo *f = &fns[order[k]];
        if (nvk_sgi_function(&c, fns, w + f->beg, f->end + 1 - f->beg, &f->body, &total)) goto done;
        if (nvk_sgi_shape(&c, f)) goto done;
    }
    const uint32_t kept_start = c.next;
    total = 0;   // call sites counted where they end up: in the kept functions (nested sites count once per copy)
    for (uint32_t f = 0; f < nfn; f++) {
        if (fns[f].in_s) continue;
        if (nvk_sgi_function(&c, fns, w + fns[f].beg, fns[f].end + 1 - fns[f].beg, &kept, &total)) goto done;
    }
    {
        uint32_t *h = nvk_sgi_take(&out, 5);
        if (!h) { c.why = NVK_SGI_WHY_LIMIT; goto done; }
        memcpy(h, w, 5 * sizeof *w);
    }
    for (uint32_t i = 5; i < first_fn;) {
        const uint32_t op = w[i] & 0xffff, wc = w[i] >> 16;
        if (i == annot_end) {
            // decorations of the inlined copies (store entries whose target lives in a kept function)
            for (uint32_t e = 0; e < c.ndec; e++) {
                const uint32_t *d = c.decw.p + c.doff[e];
                if (d[1] >= kept_start && nvk_sgi_put(&out, d, d[0] >> 16)) { c.why = NVK_SGI_WHY_LIMIT; goto done; }
            }
        }
        int drop = 0;
        if ((op == 5 || op == 6) && wc >= 2 && w[i + 1] < bound && c.sloc[w[i + 1]]) drop = 1;
        if ((op == 71 || op == 332 || op == 5632) && wc >= 2 && w[i + 1] < bound && c.sloc[w[i + 1]]) drop = 1;
        if (!drop && nvk_sgi_put(&out, w + i, wc)) { c.why = NVK_SGI_WHY_LIMIT; goto done; }
        i += wc;
    }
    if (annot_end >= first_fn)
        for (uint32_t e = 0; e < c.ndec; e++) {
            const uint32_t *d = c.decw.p + c.doff[e];
            if (d[1] >= kept_start && nvk_sgi_put(&out, d, d[0] >> 16)) { c.why = NVK_SGI_WHY_LIMIT; goto done; }
        }
    {
        const int bad = nvk_sgi_put(&out, kept.p, kept.n) || (tail < n && nvk_sgi_put(&out, w + tail, n - tail));
        if (bad) { c.why = NVK_SGI_WHY_LIMIT; goto done; }
    }
    out.p[3] = c.next;
    *out_words = (uint32_t)out.n; *sites = total; *status = NVK_SGI_INLINED; ok = 1;
done:
    *why = ok || *status == NVK_SGI_UNCHANGED ? NVK_SGI_WHY_NONE : (c.why ? c.why : NVK_SGI_WHY_INPUT);
    *detail = c.detail;
    if (!ok) { free(out.p); out.p = NULL; }
    if (fns) for (uint32_t f = 0; f < nfn; f++) { free(fns[f].body.p); free(fns[f].blk); free(fns[f].locs); }
    free(fns); free(entries); free(order); free(stack); free(kept.p);
    free(c.map); free(c.stamp); free(c.dhead); free(c.sloc); free(c.fidx); free(c.decw.p); free(c.doff); free(c.dnext);
    return out.p;
}
// Returns a malloc'd rewritten module and sets *out_words / *sites / *status = NVK_SGI_INLINED, or NULL with *status
// NVK_SGI_UNCHANGED / NVK_SGI_UNSUPPORTED (bad input counts as unsupported).
static inline uint32_t *nvn_vk_sg_inline(const uint32_t *w, uint32_t n, uint32_t *out_words, uint32_t *sites, int *status) {
    int why; uint32_t detail;
    return nvn_vk_sg_inline_ex(w, n, out_words, sites, status, &why, &detail);
}
