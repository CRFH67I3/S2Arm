// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// A tiled surface may submit only the pieces touching the original frustum.
// Complete the widened margins in its own render pass, with this draw's
// transforms and textures. Do not keep guest memory or bindings across passes.
#include "nvn_wide_grid.h"

typedef struct {
    uint64_t pass, program, last, generation;
    uint32_t levels;
    uint16_t shared, local, args[16];
    nvn_grid_cone cones[2];
    unsigned cells;
    int tile, level, parent;
    uint16_t tile_arg, level_arg, parent_arg;
    int camera;
    uint64_t projection;
    float x, z, first;
} nvn_grid_pass;
static nvn_grid_pass g_grid_pass;

static int grid_uniform(int r, void *dst, unsigned n) {
    const p_bind_buf *u=&S.ubo[0][r];
    uint64_t ptr=g_wd_b[0][r].ptr;
    if (!ptr || n>UINT64_MAX-ptr || ptr!=u->addr || n>u->size || n>g_wd_b[0][r].len) return 0;
    if (g_wd_viewm[0]&(1u<<r)) memcpy(dst,g_wd_cbv[0][r],n);
    else {
        if (pend_hits(ptr,n) || (g_nubd && ubd_hits(ptr,ptr+n))) return 0;
        void *buffer;
        uint64_t offset;
        if (!nvn_be_addr(ptr,n,&buffer,&offset)) return 0;
        const uint8_t *src=[(__bridge id<MTLBuffer>)buffer contents];
        if (!src) return 0;
        memcpy(dst,src+offset,n);
    }
    return 1;
}

// Only vertex-private transforms are eligible. A shared projection is
// required, and neither stage may write storage or use a feedback image.
static int grid_layout(__unsafe_unretained NvProg *pr,nvn_grid_pass *p) {
    uint32_t mask[2]={0,0};
    for (int stage=0;stage<2;stage++) {
        __unsafe_unretained NvShader *sh=pr->sh[stage];
        if (!sh || sh->layer_out) return 0;
        int texture=0;
        for (int j=0;j<sh->rf.nb;j++) {
            const nvn_rbind *b=&sh->rf.b[j];
            switch (b->kind) {
            case NVN_RB_CBUF:
                if (b->reg>=16 || (mask[stage]&(1u<<b->reg))) return 0;
                if (!stage) p->args[b->reg]=b->aid;
                mask[stage]|=1u<<b->reg;
                break;
            case NVN_RB_TEX: texture=1; break;
            case NVN_RB_C1: case NVN_RB_SAMP: case NVN_RB_SAMPT:
            case NVN_RB_LB: case NVN_RB_UBOLEN: case NVN_RB_UVX:
            case NVN_RB_SUPPORT: case NVN_RB_PUSH: break;
            default: return 0;
            }
        }
        if (!texture) return 0;
    }
    // Cache only what the program proves. A later draw in the same
    // pass may bind a different camera or supply a missing local buffer.
    unsigned local=mask[0]&~mask[1];
    if (!(mask[0]&mask[1]) || __builtin_popcount(local)<3) return 0;
    __unsafe_unretained NvShader *vs=pr->sh[0];
    int tile=0, pair=0;
    for (unsigned m=local;m;m&=m-1) {
        int r=__builtin_ctz(m);
        uint64_t n=cb_want(vs,r);
        if (n==sizeof(nvn_grid_tile)) tile=1;
        if (n>=64 && (local&(2u<<r)) && cb_want(vs,r+1)==n) pair=1;
    }
    if (!tile || !pair) return 0;
    p->local=local; p->shared=mask[0]&mask[1];
    return 1;
}

static int grid_binding(__unsafe_unretained NvProg *pr,nvn_grid_pass *p,int camera) {
    unsigned local=p->local&g_wd_bound[0]&~g_wd_had[0];
    if (__builtin_popcount(local)<3) return 0;
    p->camera=camera; p->projection=g_wd_gpu[0][camera];
    float view[28];
    if (!grid_uniform(camera,view,sizeof view) || !nvn_grid_eye(view,sizeof view,&p->x,&p->z)) return 0;
    int tall=g_wd_taller;
    float ext=tall?(float)g_pass.th/R.rt.depth->d.height:(float)g_pass.tw/R.rt.depth->d.width;
    for (int i=0;i<2;i++) p->cones[i]=nvn_grid_band(view,tall,i,ext);
    p->level=p->tile=-1;
    for (unsigned m=local;m;m&=m-1) {
        int r=__builtin_ctz(m);
        unsigned n=g_wd_b[0][r].len;
        if (n==sizeof(nvn_grid_tile)) {
            nvn_grid_tile t;
            if (grid_uniform(r,&t,sizeof t) && nvn_grid_patch(t)) {
                if (p->tile>=0) return 0;
                p->tile=r; p->tile_arg=p->args[r];
            }
        } else if (n>=64 && r<15 && (local&(2u<<r)) && g_wd_b[0][r+1].len==n) {
            nvn_grid_level a,b;
            if (grid_uniform(r,&a,sizeof a) && grid_uniform(r+1,&b,sizeof b) &&
                nvn_grid_nested(a,b,p->x,p->z)) {
                if (p->level>=0) return 0;
                p->level=r; p->parent=r+1;
                p->level_arg=p->args[r]; p->parent_arg=p->args[r+1];
            }
        }
    }
    if (p->level<0 || p->tile<0) return 0;
    __unsafe_unretained NvShader *vs=pr->sh[0];
    return cb_want(vs,p->tile)==sizeof(nvn_grid_tile) &&
           cb_want(vs,p->level)==cb_want(vs,p->parent) &&
           cb_want(vs,p->level)==g_wd_b[0][p->level].len;
}

static int grid_pitch(const p_draw_idx *di,id<MTLBuffer> ib,NSUInteger off,nvn_grid_tile tile) {
    if (!ib.contents || di->ibuf>UINT64_MAX-4 || off>ib.length || ib.length-off<4 ||
        pend_hits(di->ibuf,4) || (g_nubd && ubd_hits(di->ibuf,di->ibuf+4))) return 0;
    uint16_t indices[2];
    memcpy(indices,(const uint8_t *)ib.contents+off,4);
    float uv[4];
    for (int i=0;i<2;i++) {
        uint32_t vertex=indices[i]+(uint32_t)di->base_vertex;
        uint64_t addr=S.vbuf[0].address+(uint64_t)vertex*8;
        if (addr<S.vbuf[0].address || addr>UINT64_MAX-8 || (g_nubd && ubd_hits(addr,addr+8))) return 0;
        for (int j=0;j<2;j++) {
            uint32_t word;
            if (!wdg_attr(NULL,0,j,vertex,0,&word)) return 0;
            memcpy(uv+2*i+j,&word,4);
        }
    }
    return nvn_grid_cells(tile,uv);
}

typedef struct {
    uint64_t gen,vb;
    unsigned cells;
} nvn_grid_buffers;
static nvn_grid_buffers g_grid_buffers;
static nvn_grid_buffers grid_buffers(unsigned n) {
    nvn_grid_buffers b = g_grid_buffers;
    if (b.gen==g_arena_gen && b.cells==n) return b;
    __unsafe_unretained id<MTLBuffer> buf;
    size_t at=arena_alloc_u((n+1)*(n+1)*8,&buf);
    float *cpu=(float*)(g_cur_arena->cpu+at);
    float axis[NVN_GRID_MAX+1];
    for (unsigned j=0;j<=n;j++) axis[j]=(float)j/n;
    for (unsigned y=0;y<=n;y++) for (unsigned x=0;x<=n;x++) {
        *cpu++=axis[x]; *cpu++=axis[y];
    }
    b=(nvn_grid_buffers){g_arena_gen,g_cur_arena->gpu+at,n};
    g_grid_buffers = b;
    return b;
}

static void grid_margins(id en,__unsafe_unretained NvProg *pr,const p_draw_idx *di,
                         id<MTLBuffer> ib,NSUInteger off) {
    if (!g_wd_had[0] || !g_wd_had[1] || !R.has_rt || !R.rt.depth || !S.prog ||
        !S.ds.dt || !S.ds.dw || S.ds.st || (S.color.blend_en&1) || S.tf_on || S.rast_discard ||
        g_mtk.on || g_handle_read_failed || di->instances!=1 || di->base_instance || di->base_vertex<0 ||
        di->itype!=1 || di->ind || di->mdi_cnt || di->count<3 || di->count%3 ||
        S.attr[0].stream || S.attr[0].offset || vfmt(S.attr[0].fmt)!=MTLVertexFormatFloat2 ||
        S.stream[0].divisor || S.stream[0].stride!=8 || !S.vbuf[0].address || rs_on() || g_rp_aw ||
        (g_ed.ok&(ED_SC|ED_VP))!=(ED_SC|ED_VP) || g_ed.sc.x || g_ed.sc.y ||
        g_ed.sc.width!=g_pass.tw || g_ed.sc.height!=g_pass.th) return;
    uint32_t w=R.rt.depth->d.width,h=R.rt.depth->d.height;
    if (!w || !h || !S.has_vp || S.vp[0][0]!=0 || S.vp[0][1]!=0 ||
        S.vp[0][2]!=w || S.vp[0][3]!=h) return;
    if (g_wd_taller ? (g_pass.th<=h+1 || g_pass.tw!=w) : (g_pass.tw<=w+1 || g_pass.th!=h)) return;
    nvn_grid_pass *p=&g_grid_pass;
    if (p->pass!=g_pass.serial || p->program!=S.prog->serial || p->generation!=g_arena_gen) {
        *p=(nvn_grid_pass){.pass=g_pass.serial,.program=S.prog->serial,.generation=g_arena_gen,.tile=-1};
        if (!grid_layout(pr,p)) return;
    }
    unsigned proj=p->shared&g_wd_had[0]&g_wd_had[1];
    if (!proj || (proj&(proj-1))) return;
    int camera=__builtin_ctz(proj);
    if (g_wd_b[0][camera].ptr!=g_wd_b[1][camera].ptr) return;
    if (p->tile<0 || p->camera!=camera || p->projection!=g_wd_gpu[0][camera]) {
        if (!grid_binding(pr,p,camera)) { p->tile=-1; return; }
        p->last=0; p->levels=p->cells=0;
    }
    if (p->last==g_wd_b[0][p->level].ptr) return;
    uint32_t patch=(1u<<p->tile)|(1u<<p->level)|(1u<<p->parent);
    if ((g_wd_bound[0]&patch)!=patch || (g_wd_had[0]&patch) ||
        g_wd_b[0][p->tile].len!=sizeof(nvn_grid_tile) ||
        g_wd_b[0][p->parent].len!=g_wd_b[0][p->level].len ||
        g_wd_b[0][p->level].len!=cb_want(pr->sh[0],p->level)) return;
    nvn_grid_level child,parent;
    nvn_grid_tile tile;
    if (!grid_uniform(p->tile,&tile,sizeof tile) || !nvn_grid_tile_valid(tile) ||
        !grid_uniform(p->level,&child,sizeof child) || !grid_uniform(p->parent,&parent,sizeof parent) ||
        !nvn_grid_nested(child,parent,p->x,p->z)) return;
    if (!p->cells) {
        p->cells=grid_pitch(di,ib,off,tile);
        if (!p->cells) return;
        p->first=child.size;
    }
    __unsafe_unretained NvShader *vs=pr->sh[0];
    int vb=VB_SLOT(0);
    if (!vs || !vs->ab_buf || !vs->ab_buf.contents || !vs->ab_gpu || vs->ab_pass!=g_pass.serial ||
        !vs->arg_len || vs->arg_len%8 || vs->arg_len>NVN_REFL_MAXARG*8 ||
        vs->ab_off>vs->ab_buf.length || vs->arg_len>vs->ab_buf.length-vs->ab_off ||
        !(g_vt_valid&(1u<<vb)) || !g_vt_addr[vb] || vs->rf.abi==vb ||
        p->level_arg>=vs->arg_len/8 || p->parent_arg>=vs->arg_len/8 || p->tile_arg>=vs->arg_len/8) return;
    const uint64_t *live=(const uint64_t*)((const uint8_t*)vs->ab_buf.contents+vs->ab_off);
    if (!live[p->tile_arg] || !live[p->level_arg] || !live[p->parent_arg] ||
        live[p->level_arg]==live[p->parent_arg]) return;
    float level=child.size/p->first;
    if (!(level>=1 && level<=1024)) return;
    unsigned mask=(unsigned)roundf(level);
    if ((mask&(mask-1)) || !nvn_grid_near(level,mask)) return;
    p->last=g_wd_b[0][p->level].ptr;
    if (p->levels&mask) return;
    p->levels|=mask;
    // The finest level covers the eye. A coarser ring may be omitted
    // altogether by guest culling, but its data is still the live parent
    // of the next finer mesh. Use it once, without changing the game's table.
    nvn_grid_buffers b=grid_buffers(p->cells);
    uint64_t saved=g_vt_addr[vb];
    size_t len=arena_aligned(vs->arg_len);
    unsigned n=p->cells;
    size_t step=arena_aligned(nvn_grid_capacity(n)*sizeof(uint16_t));
    unsigned span=(g_wd_taller ? g_pass.th-h : g_pass.tw-w)/2;
    if (g_enc_vis) { enc_r_visibility(en,MTLVisibilityResultModeDisabled,0); g_enc_vis=0; }
    enc_r_vbuf(en,vb,b.vb);
    for (int ring=mask!=1;ring<=1;ring++) {
        __unsafe_unretained id<MTLBuffer> buf;
        size_t at=arena_alloc_u(len+256+2*step,&buf);
        uint8_t *cpu=g_cur_arena->cpu+at;
        uint64_t addr=g_cur_arena->gpu+at;
        const float uv[4]={1,1,0,0};
        uint64_t *table=(uint64_t*)cpu;
        memcpy(table,live,vs->arg_len);
        table[p->tile_arg]=addr+len;
        if (ring) table[p->level_arg]=live[p->parent_arg];
        memset(cpu+len,0,256); memcpy(cpu+len,uv,sizeof uv);
        enc_r_args(en,MTLRenderStageVertex,addr,vs->rf.abi);
        for (int end=0;end<2;end++) {
            MTLScissorRect sc=g_ed.sc;
            if (g_wd_taller) { if (end) sc.y=sc.height-span; sc.height=span; }
            else { if (end) sc.x=sc.width-span; sc.width=span; }
            size_t offset=len+256+step*end;
            nvn_grid_level l=ring?parent:child;
            int side=end^(g_wd_taller && g_ed.vp.height<0);
            unsigned count=nvn_grid_strip((uint16_t*)(cpu+offset),&p->cones[side],n,ring,
                                          n*(p->x-l.x)/l.size,n*(p->z-l.z)/l.size);
            if (!count) continue;
            enc_r_scissor(en,sc);
            enc_r_draw_indexed(en,MTLPrimitiveTypeTriangleStrip,count,MTLIndexTypeUInt16,
                               addr+offset,count*2,1,0,0);
        }
    }
    enc_r_scissor(en,g_ed.sc);
    enc_r_vbuf(en,vb,saved);
    enc_r_args(en,MTLRenderStageVertex,vs->ab_gpu,vs->rf.abi);
}
