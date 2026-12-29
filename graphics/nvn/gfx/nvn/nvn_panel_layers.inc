// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// A tiled plane and symmetric bands may reveal more of the original surface
// on the first frame. Require the inset round trip before growing the producer.
// Cross-frame state stores geometry and the live destination serial only.
#include "nvn_panel_math.h"
typedef struct {
    uint32_t w, h, source_w, margin, rows;
    uint64_t frame;
    unsigned screen;
    uint64_t composite;
} wd_plan;
typedef struct {
    uint64_t frame, source, target, inner, backdrop;
    unsigned cover, shade_top, shade_bottom;
    nvn_panel_sides guards;
    nvn_panel_border border;
    nvn_panel_inset inset;
    float lateral;
    nvn_panel_matte matte;
    uint64_t scene;
    int scene_full;
    uint32_t page_w, page_h, page_rows;
    int still, extendable, live, dimmed;
    unsigned grid_axes;
    uintptr_t pool;
    int64_t off;
    uint32_t sw, h, tw, tiles, top, bottom, first_rows;
    int verified, tiled, expanded, composed, matched, stacked;
    nvn_panel_image filter;
    nvn_panel_box tile, row, rail;
    double min_y, max_y;
    float upper_sheet, lower_sheet, shift_x;
} wd_panel_frame;
static wd_plan g_panel_plan;
typedef struct {
    uint32_t w,h,sw,actual,screen;
    uint64_t frame,target;
    int alpha;
} wd_columns;
static wd_columns g_columns;
static id<MTLTexture> g_panel_underlay;
static nvn_quad_cache g_overlay_run;
static uint64_t g_panel_return = ~0ull;
static wd_panel_frame g_panel;
typedef struct {
    uint64_t target, copy, output;
    nvn_panel_image wide_copy;
    uint32_t full_width;
    uint32_t w, h, rows, inside;
    nvn_panel_box left, right;
    nvn_panel_mask mask;
    uint32_t mask_source;
    int sampled, sides, outer, band, live;
    int wing, caps;
    uint32_t material_w, material_h;
    uint64_t wing_draw, program;
    nvn_panel_aperture aperture;
} wd_bezel;
static wd_bezel g_bezel;
static int g_panel_caps_pending, g_panel_fringe;
static float g_panel_shift, g_panel_copy, g_panel_fit, g_panel_dx, g_panel_dw;
static int g_panel_crop, g_panel_extend_side;
static int g_panel_dim, g_panel_clip;
static int g_panel_on = -1, g_panel_debug;
static uint64_t g_panel_proofs, g_panel_paints, g_panel_adjusted, g_panel_inner;
static int wd_geom_data(float *xy);
static void wd_index_bindings(__unsafe_unretained NvShader *sh);
static void panel_reset(void) {
    memset(&g_overlay_run,0,sizeof g_overlay_run);
    g_panel_plan=(wd_plan){0}; g_columns=(wd_columns){0}; g_tile_coverage.pass=0;
    g_panel_underlay=nil;
    g_panel_return=~0ull;
    g_panel=(wd_panel_frame){0};
    g_bezel=(wd_bezel){0};
    g_panel_dx=g_panel_dw=g_panel_shift=g_panel_copy=g_panel_fit=0; g_panel_extend_side=g_panel_crop=g_panel_clip=0;
    g_panel_dim=g_panel_caps_pending=g_panel_fringe=0;
}
static void panel_begin(void) {
    if (g_panel_on < 0) {
        g_panel_on = getenv("S2A_PANEL_OFF") == NULL;
        g_panel_debug = getenv("S2A_PANEL_TRACE") != NULL;
    }
    if (g_panel.frame != g_wd_frame) {
        if (g_panel_underlay) g_panel_underlay=nil;
        g_panel = (wd_panel_frame){.frame = g_wd_frame};
        g_bezel = (wd_bezel){0};
    }
}
static int panel_current(void) {
    return g_panel_plan.rows && g_panel_plan.screen == g_wd_gen &&
           (g_wd_frame - g_panel_plan.frame <= 1 || g_panel_return == g_wd_frame);
}
static int panel_target(const tex_t *t) {
    return t && t->serial && R.has_rt && !R.rt.depth && R.rt.n == 1 && R.rt.color[0] == t &&
           t->d.target == NVN_TEXTURE_TARGET_2D && t->d.samples <= 1 &&
           (!R.rt.has_cview[0] || ((!R.rt.cview[0].set_levels || !R.rt.cview[0].base_level) &&
             (!R.rt.cview[0].set_layers || !R.rt.cview[0].min_layer) &&
             (!R.rt.cview[0].set_target || R.rt.cview[0].target == t->d.target) &&
             !R.rt.cview[0].set_swizzle && !R.rt.cview[0].set_dsmode &&
             (!R.rt.cview[0].set_format || R.rt.cview[0].format==t->d.format))) &&
           S.has_vp && S.vp[0][0] == 0 && S.vp[0][1] == 0 &&
           S.vp[0][2] == t->d.width && S.vp[0][3] == t->d.height &&
           !S.ds.dt && !S.ds.st && !S.rast_discard && !S.tf_on && !rs_on();
}
static int panel_pass_x(const tex_t *t, int partial) {
    return panel_target(t) &&
           (!R.has_sc || (R.sc.y <= 0 && (partial || (R.sc.x <= 0 && (int64_t)R.sc.x + R.sc.w >= (int)t->d.width)) &&
                         (int64_t)R.sc.y + R.sc.h >= (int)t->d.height));
}
static int panel_pass(const tex_t *t) { return panel_pass_x(t, 0); }
// A compatible size by itself does not identify a projection. Check the live
// binding before allocating extra rows and again before transforming a draw.
static const float *panel_projection(const tex_t *t, __unsafe_unretained NvProg *pr,
                                     int bound, int *slot, uint32_t *bytes) {
    if (!pr || !pr->sh[0] || !pr->sh[1] || pr->sh[0]->layer_out || !t->pool) return NULL;
    __unsafe_unretained NvShader *vs = pr->sh[0];
    if (!vs->wd_indexed) wd_index_bindings(vs);
    for (uint32_t m = vs->wd_cbuf; m; m &= m-1) {
        int r = __builtin_ctz(m);
        const p_bind_buf *u = &S.ubo[0][r];
        if (!u->addr || u->size < 64) continue;
        uint32_t n = (uint32_t)cb_len(vs, r, u->size);
        if (n < 64 || n > sizeof g_wd_scr || n > u->size || pend_hits(u->addr, n) ||
            (g_nubd && ubd_hits(u->addr, u->addr+n))) continue;
        if (bound && (!(g_wd_bound[0] & (1u << r)) || g_wd_b[0][r].ptr != u->addr ||
                      g_wd_b[0][r].len != n || g_wd_gpu[0][r])) continue;
        const float *p = (const float *)(uintptr_t)u->addr;
        if (!nvn_panel_ortho(p, n, t->d.width, t->d.height)) continue;
        if (slot) *slot = r;
        if (bytes) *bytes = n;
        return p;
    }
    return NULL;
}
// A physical layer can remain allocated, as with the other wide targets. The
// binding is registered only for a canvas whose physical backing really grew.
static uint32_t panel_rows(const tex_t *t) {
    if (g_panel_on != 1 || g_wd != S2A_WIDEN_ALL) return 0;
    if (g_panel.frame == g_wd_frame && g_panel.first_rows &&
        t->d.width == g_panel.tw && t->d.height + 2*g_panel.top == g_panel.h &&
        g_panel.top && g_panel.top == g_panel.bottom && panel_pass(t)) return g_panel.first_rows;
    if (!panel_current() || !panel_pass(t)) return 0;
    if (t->d.width == g_panel_plan.source_w && t->d.height == g_panel_plan.h) {
        // Do not start a lookup, compile or prefetch to prove a layer.
        const prog_t *sp = S.prog;
        __unsafe_unretained NvProg *pr = sp && sp->serial ? serial_get(sp->serial) : nil;
        if (!pr || pr->pend || prog_depth_stale(pr, atomic_load(&g_depth_zero))) return 0;
        return panel_projection(t, pr, 0, NULL, NULL) ? g_panel_plan.rows : 0;
    }
    if (t->d.width == g_panel_plan.w && t->d.height + 2 * g_panel_plan.margin == g_panel_plan.h &&
        g_panel.frame == g_wd_frame && g_panel.composed &&
        g_panel.top == g_panel_plan.margin && g_panel.bottom == g_panel_plan.margin) return g_panel_plan.rows;
    return 0;
}
static int panel_column_target(const tex_t *t) {
    return g_columns.actual && g_columns.screen==g_wd_gen &&
        g_columns.frame+1==g_wd_frame && g_columns.sw==t->d.width &&
        g_columns.h==t->d.height && g_columns.sw<g_columns.actual;
}
static int wd_frag_tex(__unsafe_unretained NvShader *fs,s2a_widen_tex *tx,tex_t *txt);
static unsigned panel_columns(const tex_t *t, unsigned *rw, unsigned *rh) {
    int layer=panel_column_target(t);
    int inside=g_panel.frame==g_wd_frame && g_bezel.target && g_bezel.w==t->d.width &&
        nvn_panel_mask_closed(g_bezel.mask,g_bezel.h,t->d.height);
    if ((!layer && !inside) || !panel_pass(t)) return 0;
    const prog_t *sp=S.prog;
    __unsafe_unretained NvProg *pr=sp && sp->serial ? serial_get(sp->serial) : nil;
    if (!pr || pr->pend || prog_depth_stale(pr,atomic_load(&g_depth_zero))) return 0;
    if (layer && panel_projection(t,pr,0,NULL,NULL)) {
        *rw=g_columns.w; *rh=g_columns.h;
        return g_columns.actual;
    }
    if (inside && pr->sh[1]) {
        s2a_widen_tex inputs[64];
        rmu_lock();
        int n=wd_frag_tex(pr->sh[1],inputs,NULL);
        rmu_unlock();
        if (n==1 && inputs[0].id==(uint32_t)g_bezel.target && inputs[0].w==(int)g_bezel.w &&
            inputs[0].h==(int)g_bezel.h && g_bezel.full_width>g_bezel.w) {
            *rw=g_bezel.w; *rh=g_bezel.h;
            return g_bezel.full_width;
        }
    }
    return 0;
}
static int panel_source(const tex_t *t, NvProg *pr, int bound) {
    if (!t || !nvn_panel_source_size(t->d.width, t->d.height) || !panel_pass(t) ||
        g_wd_inst != 1 || g_wd_vc != 6) return 0;
    int r; uint32_t n;
    const float *p = panel_projection(t, pr, bound, &r, &n);
    if (!p) return 0;
    if (g_panel.source != t->serial) {
        g_panel = (wd_panel_frame){.frame = g_wd_frame, .source = t->serial,
            .pool = (uintptr_t)t->pool, .off = t->off, .sw = t->d.width, .h = t->d.height};
        g_panel.expanded = bound && (g_wd_wider ?
            panel_column_target(t) && wd_tex_r(t)==g_columns.actual :
            panel_current() && wd_tex_h(t)==g_panel.h+g_panel_plan.rows);
        if (!g_panel.expanded) {
            float xy[12]; nvn_panel_box rect;
            g_panel.verified = wd_geom_data(xy) > 0 && nvn_panel_quad(xy, 6, &rect) &&
                fabsf(rect.left + 1)<.001f && fabsf(rect.right - 1)<.001f &&
                fabsf(rect.top - 1)<.001f && fabsf(rect.bottom + 1)<.001f;
        }
        return 1;  // the first quad is the backing plane
    }
    if (!g_panel.expanded) {
        if (!g_panel.verified) return 1;
        float xy[12]; nvn_panel_box q;
        if (wd_geom_data(xy) < 1 || !nvn_panel_quad(xy, 6, &q)) return 1;
        if (!g_panel.tiles) g_panel.row = g_panel.tile = q;
        nvn_panel_box b = g_panel.tile;
        if (g_panel.tiles && nvn_panel_same_sheet(b, q)) g_panel.matched = 1;
        if (fabsf((q.right-q.left) - (b.right-b.left)) < .001f &&
            fabsf((q.top-q.bottom) - (b.top-b.bottom)) < .001f) {
            if (fabsf(q.left - b.right) < .001f && fabsf(q.top - b.top) < .001f) g_panel.tiled |= 1;
            if (fabsf(q.top - b.bottom) < .001f && fabsf(q.left - b.left) < .001f) g_panel.tiled |= 2;
            if (fabsf(q.right - b.left) < .001f && fabsf(q.top - b.top) < .001f) g_panel.tiled |= 1;
            if (fabsf(q.bottom - b.top) < .001f && fabsf(q.left - b.left) < .001f) g_panel.tiled |= 2;
            nvn_panel_extend_row(&g_panel.row, q);
            g_panel.min_y = fmin(g_panel.min_y, q.bottom); g_panel.max_y = fmax(g_panel.max_y, q.top);
            ++g_panel.tiles;
        }
        return 1;
    }
    // Recheck the moving grid from a bounded prefix of the current pass.
    if (g_wd_wider && g_panel_underlay && g_columns.alpha && g_pass.serial && g_pass.cw==g_columns.actual &&
        !g_pass.hd && !g_pass.hs && g_pass.ch==g_panel.h) {
        if (g_tile_coverage.pass!=g_pass.serial) {
                id<MTLTexture> dst=tex_mtl(t);
                if (dst && dst!=g_panel_underlay && dst.pixelFormat==g_panel_underlay.pixelFormat &&
                    !dst.parentTexture && !g_panel_underlay.parentTexture)
                    g_tile_coverage=(typeof(g_tile_coverage)){g_pass.serial,g_panel.sw,g_columns.actual,0,0,0};
            }
        if (g_tile_coverage.pass==g_pass.serial && g_panel.grid_axes!=3 && g_panel.tiles<8) {
            float xy[12]; nvn_panel_box q;
            if (wd_geom_data(xy)>0 && nvn_panel_quad(xy,6,&q)) {
                if (!g_panel.tiles) g_panel.tile=q;
                else {
                    nvn_panel_box a=g_panel.tile;
                    if (fabsf((q.right-q.left)-(a.right-a.left))<.0001f &&
                        fabsf((q.top-q.bottom)-(a.top-a.bottom))<.0001f) {
                        if (fabsf(q.top-a.top)<.0001f && (fabsf(q.left-a.right)<.0001f ||
                            fabsf(q.right-a.left)<.0001f)) g_panel.grid_axes|=1;
                        if (fabsf(q.left-a.left)<.0001f && (fabsf(q.top-a.bottom)<.0001f ||
                            fabsf(q.bottom-a.top)<.0001f)) g_panel.grid_axes|=2;
                        if (g_panel.grid_axes==3 && nvn_panel_cell_envelope(a,g_columns.w,g_panel.sw,
                                &g_tile_coverage.left,&g_tile_coverage.right)) g_tile_coverage.draws=3;
                    }
                }
            }
        }
    }
    // Every tile of this orthographic surface must use the same viewport.
    // The projection below already cancels the taller viewport. Centering
    // individual quads as well re-scales only part of a continuous surface.
    g_wd_mode = S2A_WIDEN_SCALEK;
    wd_uvx_set(g_wd_mode);
    memset(g_wd_push,0,sizeof g_wd_push);
    // Change only a transient copy. Do not modify the original projection or the
    // shadow cache shared with later non-panel draws.
    __unsafe_unretained id<MTLBuffer> arena;
    size_t at = arena_alloc_u(n, &arena);
    float *out = (float *)(g_cur_arena->cpu + at);
    memcpy(out,p,n);
    if (g_wd_wider) out[0]*=(float)t->d.width/wd_tex_r(t);
    else out[5]*=(float)t->d.height/wd_tex_h(t);
    // cbuf_slot also needs the length and pointer for padded uniforms. This
    // transient projection must never become the cached result of Frame.Emit.
    g_wd_last[0][r] = (typeof(g_wd_last[0][0])){.len = n, .data = (const uint8_t *)out, .sub = ~0ull};
    g_wd_gpu[0][r] = g_cur_arena->gpu + at;
    g_wd_had[0] |= (uint16_t)(1u << r); g_args_dirty[0] = 1;
    ++g_panel.tiles;
    return 1;
}
// Control backplates are sampled out of the live, already moved layer.
// Recenter the copy about the same edge before compositing it back.
static void panel_subcopy(const tex_t *t, const s2a_widen_tex *tx) {
    if (g_panel.frame!=g_wd_frame || !g_panel.expanded || !g_panel.composed ||
        !g_panel.top || g_panel.top!=g_panel.bottom || g_panel.inner || !g_panel.target ||
        g_wd_inst!=1 || g_wd_vc!=6 || tx->id!=(uint32_t)g_panel.target ||
        tx->h!=(int)g_panel.h || tx->w!=(int)g_panel.tw ||
        (!g_panel.upper_sheet && !g_panel.lower_sheet) || !panel_pass(t)) return;
    g_panel_crop=nvn_panel_capture(t->d.width,t->d.height,g_panel.tw,g_panel.h,
                                    g_panel.upper_sheet,g_panel.lower_sheet);
    if (g_panel_crop) g_args_dirty[1]=1;
}
static int panel_copy(const tex_t *t, int ntex, const s2a_widen_tex *tx) {
    if (g_bezel.target && t->d.width==g_bezel.w && ntex==1 &&
        tx[0].id==(uint32_t)g_bezel.target && tx[0].w==(int)g_bezel.w && tx[0].h==(int)g_bezel.h &&
        (nvn_panel_enclosure(g_bezel.left, g_bezel.right, g_bezel.h, t->d.height) ||
         nvn_panel_mask_closed(g_bezel.mask,g_bezel.h,t->d.height)) && panel_pass(t)) {
        g_bezel.copy=t->serial;
        g_bezel.inside=t->d.height;
    }
    if (!g_panel.composed || !g_panel.top || g_panel.top != g_panel.bottom ||
        t->d.height + 2*g_panel.top != g_panel.h || t->d.width != g_panel.tw ||
        !panel_pass(t) || ntex != 1 || tx[0].id != (uint32_t)g_panel.target ||
        tx[0].w != (int32_t)g_panel.tw || tx[0].h != (int32_t)g_panel.h) return 0;
    g_panel.inner = t->serial;
    uint32_t rows = g_panel.first_rows ? g_panel.first_rows : g_panel_plan.rows;
    if (g_panel.expanded && wd_tex_h(t) == t->d.height + rows) {
        // The copied area grows by the same number of rows as the source.
        // Transform about the midpoint of the normalized sampling interval.
        wd_uvx_set(S2A_WIDEN_KEEP);
        g_panel_copy = nvn_panel_copy_scale(g_panel.h, t->d.height, rows);
        g_args_dirty[1] = 1;
        ++g_panel_inner;
    }
    return 1;
}
// Some views are completely bounded by a rigid mask. Only preserve a fixed
// frame after paired wings or four interlocking corners, the inset round trip,
// then both horizontal bands and the actual final output are observed.
static int panel_clamped(__unsafe_unretained NvShader *fs, uint64_t serial);
static void panel_enclosure(const tex_t *t, __unsafe_unretained NvProg *pr, int ntex, const s2a_widen_tex *tx,
                            float x, float y, uint32_t h1) {
    uint32_t h=t->d.height;
    if (g_panel.source || g_panel.composed || g_wd_inst!=1 || !ntex) return;
    float xy[12]; nvn_panel_box b;
    if (!x && !y && !g_bezel.copy && ntex==1 && tx[0].id &&
        g_panel.scene==t->serial && g_panel.cover!=3 &&
        g_wd_push[3] && wd_geom_data(xy)>0 && nvn_panel_quad(xy,6,&b)) {
        nvn_panel_mask mask={0};
        if (g_bezel.target==t->serial && g_bezel.mask_source==tx[0].id) mask=g_bezel.mask;
        if (nvn_panel_mask_add(&mask,b,h)) {
            if (t->serial!=g_bezel.target)
                g_bezel=(wd_bezel){.target=t->serial,.w=t->d.width,.h=h,.rows=h1-h};
            g_bezel.mask_source=tx[0].id; g_bezel.mask=mask;
            // Keep the provenance of this particular frame. An unrelated
            // fullscreen copy may become the most recent scene before its
            // horizontal borders and final composite are drawn.
            g_bezel.live=g_panel.scene_full;
            // An asymmetric corner is not a stretchable background.
            memset(g_wd_push,0,sizeof g_wd_push);
        }
    }
    if (y==0 && fabsf(fabsf(x)-1)<.001f && !g_bezel.copy && ntex==1) {
        if (wd_geom_data(xy)<1 || !nvn_panel_quad(xy,6,&b)) return;
        int side=nvn_panel_side(b);
        if (!side) return;
        if (t->serial!=g_bezel.target)
            g_bezel=(wd_bezel){.target=t->serial,.w=t->d.width,.h=h,.rows=h1-h};
        if (side<0) g_bezel.left=b;
        else g_bezel.right=b;
        // Only an adjacent pair with matching materials over a live scene
        // can supply the two new arcs. Never extend a single side element.
        if (!g_bezel.caps && g_panel.scene_full && g_panel.scene==t->serial && panel_pass(t) &&
            S.prog && S.prog->serial && tx[0].id && tx[0].w>0 && tx[0].h>0 &&
            panel_clamped(pr->sh[1],tx[0].id)) {
            if (g_bezel.wing==-side && g_bezel.wing_draw+1==g_wd_draws &&
                g_bezel.program==S.prog->serial && g_bezel.material_w==(uint32_t)tx[0].w &&
                g_bezel.material_h==(uint32_t)tx[0].h &&
                nvn_panel_aperture_fit(g_bezel.left,g_bezel.right,t->d.width,h,h1,
                    (uint32_t)tx[0].w,(uint32_t)tx[0].h,&g_bezel.aperture))
                g_panel_caps_pending=1;
            g_bezel.wing=side; g_bezel.wing_draw=g_wd_draws; g_bezel.program=S.prog->serial;
            g_bezel.material_w=(uint32_t)tx[0].w; g_bezel.material_h=(uint32_t)tx[0].h;
        }
    }
    if (t->serial!=g_bezel.target || !g_bezel.copy || x!=0) return;
    if (y==0 && !g_bezel.sampled) {
        for(int i=0;i<ntex;++i) if(tx[i].id==(uint32_t)g_bezel.copy &&
                tx[i].w==(int)g_bezel.w && tx[i].h==(int)g_bezel.inside) {
            if(wd_geom_data(xy)>0 && nvn_panel_quad(xy,6,&b) &&
               fabsf(b.left+1)<.001f && fabsf(b.right-1)<.001f &&
               fabsf(b.top*h-g_bezel.inside)<.25f && fabsf(b.bottom*h+g_bezel.inside)<.25f)
            {
                g_bezel.sampled=1;
                memset(g_wd_push,0,sizeof g_wd_push);
            }
            break;
        }
    } else if (g_bezel.sampled && g_bezel.sides!=3 && fabsf(fabsf(y)-1)<.001f) {
        unsigned margin;
        if(wd_geom_data(xy)>0 && nvn_panel_quad(xy,6,&b)) {
            int side=nvn_panel_margin(b,h,&margin);
            if(side && 2*margin+g_bezel.inside==h) {
                g_bezel.sides|=side<0?1:2;
                g_bezel.band=side;
            }
        }
    }
}
static int panel_animation(const tex_t *t, const tex_t *src) {
    if (g_wd_inst<2 || !S.prog || !S.prog->serial || !src->serial || src->serial==t->serial ||
        (g_wd_mode!=S2A_WIDEN_HOR && g_wd_mode!=S2A_WIDEN_SCALEK) ||
        g_wd_side_on || g_wd_row_on || g_wd_uvext || t->d.width*9!=t->d.height*16 ||
        wd_tex_h(t)<=t->d.height || !panel_pass(t)) return 0;
    int verified=g_wd_mode==S2A_WIDEN_HOR;
    if (!verified && (g_wd_had[0] || g_wd_had[1])) return 0;
    for (uint32_t m=g_wd_bound[0];m;m&=m-1) {
        unsigned r=__builtin_ctz(m);
        if (g_wd_b[0][r].len!=16*sizeof(float) || (!!g_wd_gpu[0][r])!=verified) continue;
        uint64_t ptr=g_wd_b[0][r].ptr;
        int view=g_wd_viewm[0]>>r&1;
        if (!view && (!ptr || pend_hits(ptr,64) || (g_nubd && ubd_hits(ptr,ptr+64)))) continue;
        const float *p=view?(const float*)g_wd_cbv[0][r]:(const float*)(uintptr_t)ptr;
        if (verified) {
            const typeof(g_wd_last[0][0]) *prior=&g_wd_last[0][r];
            if (prior->sub!=g_arena_gen || prior->gpu!=g_wd_gpu[0][r] || prior->len!=64 ||
                !nvn_quad_centered(p,(const float*)prior->data,t->d.height,wd_tex_h(t))) continue;
        }
        nvn_quad_key key={t->serial,src->serial,S.prog->serial,g_wd_gen,g_wd_inst,r,t->d.width,t->d.height};
        if (nvn_quad_carry(&g_overlay_run,g_wd_frame,key,p,verified)) {
            // The original transform is still in use. A centered viewport
            // preserves its animation without changing the shape of any glyph.
            g_wd_mode=S2A_WIDEN_CENTER;
            wd_uvx_set(g_wd_mode);
            memset(g_wd_push,0,sizeof g_wd_push);
            return 1;
        }
    }
    return 0;
}
// During a transition the original plane may be filtered and composited
// a second time. Follow the actual full-viewport copies so a blend never
// mixes two different scales of the same image.
static int panel_filtered(const tex_t *t, const s2a_widen_tex *tx) {
    return t && tx->w>0 && tx->h>0 &&
        nvn_panel_input(g_panel.filter,t->serial,(uintptr_t)t->pool,t->off,tx->w,tx->h);
}
static void panel_filter_step(const tex_t *t, const s2a_widen_tex *tx, const tex_t *src) {
    if (tx->w<=0 || tx->h<=0) return;
    nvn_panel_image root={g_panel.target,0,0,g_panel.tw,g_panel.h};
    nvn_panel_image in={src->serial,(uintptr_t)src->pool,src->off,(uint32_t)tx->w,(uint32_t)tx->h};
    nvn_panel_image out={t->serial,(uintptr_t)t->pool,t->off,t->d.width,t->d.height};
    if (nvn_panel_filter_link(root,g_panel.filter,in,out) && panel_pass(t) &&
        (g_wd_wider ? wd_tex_r(t)>t->d.width : wd_tex_h(t)>t->d.height)) g_panel.filter=out;
}

// Before there is a reusable layout, the texture coordinates still
// refer to the original canvas. Let the source sampler extend only the
// edge texels, preserving a 1:1 correspondence throughout the interior.
static int panel_clamped(__unsafe_unretained NvShader *fs, uint64_t serial) {
    int ok=0;
    rmu_lock();
    for (int i=0;i<fs->rf.nb;i++) {
        const nvn_rbind *b=&fs->rf.b[i];
        if (b->kind!=NVN_RB_TEX) continue;
        uint64_t h=tex_slot_h(S.tex[1],S.img[1],b->reg);
        int tid=(int)(h&0xfffff), sid=(int)((h>>20)&0xfffff);
        if (tid>=g_ntreg || !g_treg[tid].ok || g_treg[tid].t.serial!=serial) continue;
        ok=sid>0 && sid<g_nsreg && g_sreg_ok[sid] && g_sreg[sid].wt==NVN_WRAP_MODE_CLAMP_TO_EDGE;
        break;
    }
    rmu_unlock();
    return ok;
}
// Small blur targets do not need UI classification. They still have to advance
// (or invalidate) a filter path started by an expanded panel in this frame.
static void panel_track_filter(const tex_t *t, int ntex, const s2a_widen_tex *tx, const tex_t *txt) {
    if (g_panel.composed && g_panel.expanded && !g_panel.top && !g_panel.bottom &&
        !g_panel.inner && t && t->serial && t->serial!=g_panel.target) {
        // A write to the last intermediate breaks its provenance, even
        // when the new draw is not itself a filter.
        if (nvn_panel_input(g_panel.filter,t->serial,(uintptr_t)t->pool,t->off,t->d.width,t->d.height))
            g_panel.filter=(nvn_panel_image){0};
        if (ntex==1 && g_wd_inst==1 && (g_wd_vc==6 || g_wd_vc==3) &&
            g_wd_mode==S2A_WIDEN_SCALEK) panel_filter_step(t,tx,txt);
    }
}

// A filtered, full-canvas backing can alternate between Hor and ScaleK
// during a handoff. Observe both. Only the following geometrically verified
// border pieces may change, never the ScaleK backing itself.
static int panel_scaled_backing(const tex_t *t, int count, const s2a_widen_tex *tx) {
    return g_wd_mode==S2A_WIDEN_SCALEK && g_wd_inst==1 && count==1 &&
           g_wd_had[0] && (g_wd_push[3] || g_wd_push[0] || g_wd_uvext) &&
           tx[0].id && tx[0].id!=(uint32_t)t->serial && !g_panel.composed && !g_bezel.target &&
           nvn_panel_backing_size(t->d.width,t->d.height,tx[0].w,tx[0].h);
}

static int panel_border_piece(const tex_t *t,int count,const s2a_widen_tex *tx,float x,float y) {
    if (count!=1 || g_wd_inst!=1 || g_panel.composed || !tx[0].id || g_bezel.target ||
        !(g_wd_push[3] || g_wd_push[0] || g_wd_uvext)) return 0;
    int size=tx[0].w;
    if (size!=tx[0].h) {
        if (x || y || !nvn_panel_backing_size(t->d.width,t->d.height,size,tx[0].h)) return 0;
        float xy[12]; nvn_panel_box b;
        if (wd_geom_data(xy)>0 && nvn_panel_quad(xy,6,&b) && nvn_panel_layer(b,0))
            g_panel.border=(nvn_panel_border){.target=t->serial,.draw=g_wd_draws};
        return 0;
    }
    if (size<=1 || (uint64_t)size*2>=t->d.height ||
        !nvn_panel_border_next(&g_panel.border,t->serial,g_wd_draws,tx[0].id,x,y)) return 0;
    float xy[12]; nvn_panel_box frame;
    if (wd_geom_data(xy)<1 || !nvn_panel_quad(xy,6,&frame) ||
        !nvn_panel_frame_piece(frame,x,y,t->d.width,t->d.height)) return 0;
    g_panel_fringe=g_wd_wider ?
        nvn_panel_fringe(frame.left,frame.right,t->d.width,wd_tex_r(t)) :
        nvn_panel_fringe(-frame.top,-frame.bottom,t->d.height,wd_tex_h(t));
    memset(g_wd_push,0,sizeof g_wd_push);
    wd_uvext_set(0);
    return 1;
}

// A clip-space overlay can carry a copy of the screen dimensions even
// when its vertex positions are unchanged. Compare the live shadow with
// this draw's emitted bytes. Never dereference a pending guest binding.
static int panel_unprojected(const tex_t *t, int wider) {
    uint32_t mask = g_wd_had[0];
    if (!mask) return 1;
    if ((mask & (mask-1)) || !(mask & g_wd_viewm[0] & g_wd_bound[0])) return 0;
    int r = __builtin_ctz(mask);
    const typeof(g_wd_last[0][0]) *last = &g_wd_last[0][r];
    if (!last->gpu || last->sub != g_arena_gen || last->gpu != g_wd_gpu[0][r] ||
        last->ptr != g_wd_b[0][r].ptr || last->len != g_wd_b[0][r].len ||
        last->len > sizeof g_wd_scr) return 0;
    return nvn_panel_extent_only(g_wd_cbv[0][r],last->data,last->len,
                                 wider ? t->d.width : t->d.height,
                                 wider ? g_columns.actual : wd_tex_h(t),wider);
}

// The plane is already in its final pixel grid. A local overlay supplied
// directly in clip space must not receive a second stretch of the viewport.
static int panel_screen_sprite(const tex_t *t, NvProg *pr, int count,
                               const s2a_widen_tex *tx, const tex_t *tex, int wider) {
    if (g_wd_mode!=S2A_WIDEN_SCALEK || g_wd_inst!=1 || count!=1 || !pr->sh[1] ||
        pr->sh[1]->fragc || !tex[0].serial || tex[0].serial==t->serial ||
        tx[0].w<=0 || tx[0].h<=0 || tx[0].w>=(int)t->d.width || tx[0].h>=(int)t->d.height ||
        g_wd_row_on || g_wd_side_on || !panel_unprojected(t,wider)) return 0;
    g_wd_mode=S2A_WIDEN_CENTER;
    memset(g_wd_push,0,sizeof g_wd_push);
    return 1;
}

// A clipped page keeps its original fade masks while it slides. Within
// a small inset, sprites submitted directly in clip space must instead
// inherit the pixel grid of the immediately preceding projected plane.
static int panel_clipped(const tex_t *t, NvProg *pr, int n,
                         const s2a_widen_tex *tx, const tex_t *tex) {
    if (!R.has_sc || !t || (R.sc.w==t->d.width && R.sc.h==t->d.height) ||
        !n || !tx[0].id || !tex[0].serial || tex[0].serial==t->serial ||
        g_wd_inst<1 || g_wd_vc<6 || g_wd_vc%6 || g_wd_row_on || g_wd_side_on ||
        !pr->sh[0] || !pr->sh[1] || pr->sh[0]->layer_out ||
        !(S.color.blend_en & 1)) return 0;
    unsigned w=t->d.width, h=t->d.height;
    float xy[12]; nvn_panel_box b;
    if (R.sc.y==0 && R.sc.h==h) {
        if (g_wd_mode!=S2A_WIDEN_HOR || g_wd_inst!=1 || g_wd_vc!=6 ||
            n!=3 || !pr->sh[0]->push || (g_wd_uvext && !g_wd_wider) ||
            tx[0].w!=(int)w || tx[0].h!=(int)h ||
            (nvn_panel_ramp(tx[1].w,tx[1].h) | nvn_panel_ramp(tx[2].w,tx[2].h))!=3)
            return 0;
        if (!panel_target(t) || wd_geom_data(xy)<1 || !nvn_panel_quad(xy,6,&b) ||
            !nvn_panel_slide(b,w,R.sc.x,R.sc.w)) return 0;
        __unsafe_unretained id<MTLTexture> src=tex_mtl(tex);
        if (!src || rs_cw(src)!=wd_tex_r(t) || rs_ch(src)!=wd_tex_h(t)) return 0;
        memset(g_wd_push,0,sizeof g_wd_push);
        // A horizontal extension on the source would clip the moving text twice.
        wd_uvext_set(0);
        wd_uvx_set(S2A_WIDEN_KEEP);
        return 1;
    }
    nvn_panel_inset key={t->serial,g_wd_draws,R.sc.x,R.sc.y,R.sc.w,R.sc.h};
    if (g_wd_mode==S2A_WIDEN_SCALEK && n==1 && !pr->sh[1]->fragc &&
        !g_wd_had[0] && !g_wd_uvext && tx[0].w>0 && tx[0].w<(int)w &&
        tx[0].h>0 && tx[0].h<(int)h && nvn_panel_inset_matches(g_panel.inset,key) &&
        panel_target(t)) {
        // The next sprite may be another draw with no intervening plane.
        g_panel.inset.draw=g_wd_draws;
        g_wd_mode=S2A_WIDEN_CENTER;
        memset(g_wd_push,0,sizeof g_wd_push);
        wd_uvx_set(g_wd_mode);
        return 1;
    }
    if (g_wd_mode==S2A_WIDEN_HOR && g_wd_inst==1 && g_wd_vc==6 &&
        g_wd_had[0] && 2ull*R.sc.w<=w && 2ull*R.sc.h<=h &&
        2LL*tx[0].w>=R.sc.w && 2LL*tx[0].h>=R.sc.h &&
        panel_target(t) && wd_geom_data(xy)>0 && nvn_panel_quad(xy,6,&b) &&
        nvn_panel_inset_plane(key,b,w,h,tx[0].w,tx[0].h)) g_panel.inset=key;
    return 0;
}

static void panel_draw(const tex_t *t, NvProg *pr, int ntex, const s2a_widen_tex *tx, const tex_t *txt) {
    panel_track_filter(t,ntex,tx,txt);
    if (panel_clipped(t,pr,ntex,tx,txt)) return;
    // A live full-screen source differentiates a viewfinder from an unscrolled
    // page using the very same border. Do not inherit proof from a previous frame.
    if (t && t->serial && g_wd_mode==S2A_WIDEN_SCALEK && ntex==1 &&
        g_wd_inst==1 && (g_wd_vc==3 || g_wd_vc==6) && txt[0].serial &&
        txt[0].serial!=t->serial && tx[0].w>0 && tx[0].h>=180 &&
        (uint64_t)tx[0].w*t->d.height==(uint64_t)tx[0].h*t->d.width &&
        (uint64_t)t->d.width*9==(uint64_t)t->d.height*16 && panel_pass(t)) {
        if (g_bezel.target==t->serial) g_bezel.live=0;
        g_panel.scene=t->serial;
        g_panel.scene_full=nvn_panel_full_source(tx[0].w,tx[0].h,tx[0].w,
            (int)wd_tex_h(&txt[0]),t->d.height,wd_tex_h(t));
        if (g_panel.backdrop==t->serial) g_panel.matte=(nvn_panel_matte){0};
    }
    // The last draw may be a format conversion into a different view. It
    // need not be a planar UI draw, but it must copy only the proven target
    // under a full viewport and scissor. Any later draw to this output cancels it.
    if (t && t->serial && (g_bezel.sides==3 || g_panel.matte.ready)) {
        int page=g_bezel.sides!=3 && !g_panel.source && !g_panel.composed &&
            g_panel.cover==1 && g_panel.backdrop!=g_panel.scene;
        uint64_t from=page ? g_panel.backdrop : g_bezel.target;
        uint32_t w=page ? g_panel.page_w : g_bezel.w, h=page ? g_panel.page_h : g_bezel.h;
        if (g_bezel.output==t->serial) g_bezel.output=0;
        if ((page || g_bezel.sides==3) && from && t->serial!=from && ntex==1 &&
            txt[0].serial==from && tx[0].w==(int)w && tx[0].h==(int)h && t->d.width==w &&
            t->d.height==h && g_wd_mode==S2A_WIDEN_SCALEK && g_wd_inst==1 &&
            (g_wd_vc==3 || g_wd_vc==6) && S.has_vp && S.vp[0][0]==0 &&
            S.vp[0][1]==0 && S.vp[0][2]==w && S.vp[0][3]==h &&
            (!R.has_sc || (R.sc.x<=0 && R.sc.y<=0 &&
             (int64_t)R.sc.x+R.sc.w>=w && (int64_t)R.sc.y+R.sc.h>=h))) {
            g_bezel.output=t->serial;
            if (page) { g_bezel.w=w; g_bezel.h=h; g_bezel.rows=g_panel.page_rows; }
        }
    }
    if (!t || g_wd_inst < 1 || g_wd_vc != 6 || !pr->sh[0] || !pr->sh[1] || pr->sh[0]->layer_out ||
        g_wd != S2A_WIDEN_ALL) return;
    int same_layer = g_panel.expanded && panel_current() && g_panel_plan.composite == t->serial;
    // An animated overlay can fill a framed opening even though the
    // game still clips it to the original rows. During a handoff, require
    // a centered backdrop and the preceding composite on the same target.
    if (R.has_sc && R.sc.y>0) {
        if (g_wd_mode!=S2A_WIDEN_HOR || g_wd_inst!=1 || ntex!=1 || !panel_target(t)) return;
        uint32_t w=t->d.width, h=t->d.height, h1=wd_tex_h(t);
        int live=g_bezel.target==t->serial && g_bezel.live && g_bezel.mask.corners==15;
        int known=!g_bezel.target && g_panel.cover==1 && g_panel.backdrop==t->serial &&
            g_panel_plan.frame+1==g_wd_frame && g_panel_plan.screen==g_wd_gen &&
            g_panel_plan.composite==t->serial && g_panel_plan.w==w &&
            g_panel_plan.h==h && h1>h && g_panel_plan.rows==h1-h;
        unsigned margin=live ? g_bezel.mask.margin : known ? g_panel_plan.margin : 0;
        float xy[12];
        if (nvn_panel_opening(w,h,h1,margin,R.sc.x,R.sc.y,R.sc.w,R.sc.h) &&
            wd_geom_data(xy)>0 && nvn_panel_oversized(xy)) g_panel_clip=h1-h;
        return;
    }
    if (!panel_pass_x(t, same_layer)) return;
    if ((same_layer || (g_panel.verified && !g_panel.stacked)) &&
        g_panel.composed && !g_panel.still && !g_panel.top &&
        !g_panel.bottom && !g_panel.inner && t->serial==g_panel.target &&
        panel_screen_sprite(t,pr,ntex,tx,txt,0)) return;
    if (ntex==1 && g_wd_inst>=2 &&
        !(pr->sh[1]->fragc && pr->sh[1]->exact!=0) && panel_animation(t,txt)) return;
    if (panel_copy(t, ntex, tx) || panel_source(t, pr, 1)) return;
    // A low-resolution backing can be drawn in the initial full-viewport
    // pass before the first rigid plane. Observe it without changing that draw.
    int fill=g_wd_mode==S2A_WIDEN_SCALEK && g_wd_inst==1 && ntex==1 &&
        g_wd_push[3] && tx[0].id && tx[0].w>0 && tx[0].h>0 &&
        (uint64_t)tx[0].w*2<t->d.width && (uint64_t)tx[0].h*2<t->d.height &&
        (uint64_t)tx[0].w*t->d.height!=(uint64_t)tx[0].h*t->d.width &&
        !g_panel.source && !g_panel.composed && !g_bezel.target && !g_panel.backdrop;
    if ((g_wd_mode!=S2A_WIDEN_HOR && !fill && !panel_scaled_backing(t,ntex,tx)) || !pr->sh[0]->push ||
        (uint64_t)t->d.width*9 != (uint64_t)t->d.height*16) return;
    uint32_t h = t->d.height, h1 = wd_tex_h(t);
    if (h1 <= h) return;
    float x = 0, y = 0;
    int planar = 0, center = 0;
    for (uint32_t m = g_wd_bound[0]; m; m &= m-1) {
        int r = __builtin_ctz(m);
        if (!g_wd_gpu[0][r]) continue;
        const float *p = (g_wd_viewm[0] & (1u<<r)) ? (const float *)g_wd_cbv[0][r] :
                          (const float *)(uintptr_t)g_wd_b[0][r].ptr;
        if (nvn_panel_anchor(p, g_wd_b[0][r].len, &x, &y)) {
            planar = 1; center = p[15] == 0 && x == 0 && y == 0; break;
        }
    }
    if (!planar) return;
    if (panel_border_piece(t,ntex,tx,x,y)) return;
    if (g_wd_mode!=S2A_WIDEN_HOR && !fill) return;
    if (fill) {
        float xy[12]; nvn_panel_box box;
        if (center && wd_geom_data(xy)>0 && nvn_panel_quad(xy,6,&box) &&
            nvn_panel_background(box)==1) {
            g_panel.backdrop=t->serial;
            g_panel.cover=1;
            nvn_panel_matte_add(&g_panel.matte,tx[0].id,1,0);
        }
        return;
    }
    g_bezel.band=0;
    panel_enclosure(t,pr,ntex,tx,x,y,h1);
    if (g_panel.filter.name && !g_panel.top && !g_panel.bottom && t->serial==g_panel.target &&
        g_wd_inst==1 && ntex>0 && !g_wd_uvext && y==0 && fabsf(x-g_panel.shift_x)<.001f &&
        panel_filtered(txt,tx)) {
        float xy[12]; nvn_panel_box b;
        __unsafe_unretained id<MTLTexture> src=tex_mtl(txt);
        if (src && nvn_panel_full_source(tx[0].w,tx[0].h,(int)rs_cw(src),(int)rs_ch(src),h,h1) &&
            wd_geom_data(xy)>0 && nvn_panel_quad(xy,6,&b) && nvn_panel_layer(b,x)) {
            float k=(float)h/h1;
            memset(g_wd_push,0,sizeof g_wd_push);
            g_wd_push[1]=.994009f*k*k; g_wd_push[3]=1-k;
            return;
        }
    }
    // A layered page can move horizontally during a transition. Use
    // the layer's own anchor, including while its center is off-screen.
    if (ntex>=2 && ntex<=3 && g_wd_inst==1 && y==0 && !g_wd_uvext &&
        !g_panel.source && !g_panel.composed && !g_bezel.target &&
        tx[0].w>0 && tx[0].h>=180 && (int64_t)tx[0].w*h==(int64_t)tx[0].h*t->d.width &&
        txt[0].serial &&
        txt[0].serial!=t->serial) {
        int axes=nvn_panel_ramp(tx[1].w,tx[1].h);
        if (axes && ntex==3) {
            int other=nvn_panel_ramp(tx[2].w,tx[2].h);
            axes=other && other!=axes ? 3 : 0;
        }
        if (axes) {
            float xy[12]; nvn_panel_box b;
            id<MTLTexture> src=tex_mtl(&txt[0]);
            if (src && nvn_panel_full_source(tx[0].w,tx[0].h,(int)rs_cw(src),(int)rs_ch(src),h,h1) &&
                wd_geom_data(xy)>0 && nvn_panel_quad(xy,6,&b) && nvn_panel_layer(b,x)) {
                memset(g_wd_push,0,sizeof g_wd_push);
                if (axes&2) wd_uvx_set(S2A_WIDEN_KEEP);
                else {
                    float k=(float)h/h1;
                    g_wd_push[1]=.994009f*k*k; g_wd_push[3]=1-k;
                }
                return;
            }
        }
    }
    // A rigid picture within a page can be backed by a taller texture.
    // Restore its central sampling interval. Horizontal repeat cannot
    // disprove a vertical remap. Keep non-expanded inputs untouched.
    if (g_wd_inst==1 && ntex>0 && !g_wd_uvext && tx[0].w>0 && tx[0].h>=180 &&
        llabs((int64_t)tx[0].w*9-(int64_t)tx[0].h*16)<=16) {
        int same=1;
        for (int j=0;j<ntex;++j) if (tx[j].w!=tx[0].w || tx[j].h!=tx[0].h ||
            !txt[j].serial || txt[j].serial==t->serial) {same=0;break;}
        float xy[12]; nvn_panel_box b;
        if(same && wd_geom_data(xy)>0 && nvn_panel_quad(xy,6,&b) &&
            nvn_panel_subview(b,t->d.width,h,tx[0].w,tx[0].h)) {
            for(int j=0;j<ntex;++j) {
                id<MTLTexture> src=tex_mtl(&txt[j]);
                if (src && rs_cw(src)==(NSUInteger)tx[j].w && rs_ch(src)>(NSUInteger)tx[j].h &&
                    fabs((double)rs_ch(src)*h-(double)h1*tx[j].h)<=h) {
                    wd_uvx_set(S2A_WIDEN_KEEP);
                    memset(g_wd_push,0,sizeof g_wd_push);
                    return;
                }
            }
        }
    }
    // A closed aperture with lateral masks cannot stretch vertically.
    // Keep the original aperture, and move only the exterior frame.
    if (g_bezel.sampled && g_bezel.sides && t->serial==g_bezel.target &&
        nvn_panel_enclosure(g_bezel.left,g_bezel.right,h,g_bezel.inside) &&
        !(g_bezel.rows&1) && !g_wd_row_on && !g_wd_side_on) {
        if (g_bezel.band) {
            // Extend just the full-width backing between the original inner
            // edge and the screen edge. All ornaments are rigidly translated.
            float k=(float)h/h1;
            memset(g_wd_push,0,sizeof g_wd_push);
            g_wd_push[1]=.994009f*k*k; g_wd_push[3]=1-k;
            g_bezel.outer=1;
            return;
        }
        if (fabsf(y)>=.5f*(float)g_bezel.inside/h && fabsf(y)<=1.001f) {
            memset(g_wd_push,0,sizeof g_wd_push);
            g_panel_shift=(y>0?-.5f:.5f)*(h1-h);
        }
        return;
    }
    // Full-size, already expanded scene copies need the full destination.
    // Otherwise a second copy (e.g. a blur) shrinks an already centered image.
    if (center && !g_panel.source && !g_bezel.target && ntex==1 && g_wd_inst==1 &&
        txt[0].serial && txt[0].serial!=t->serial && txt[0].d.target==NVN_TEXTURE_TARGET_2D &&
        tx[0].w>0 && tx[0].h>=180 && (int64_t)tx[0].w*9==(int64_t)tx[0].h*16 &&
        !g_wd_push[0] && !g_wd_push[2] && !g_wd_push[3]) {
        id<MTLTexture> src = tex_mtl(&txt[0]);
        if (src && nvn_panel_full_source(tx[0].w,tx[0].h,(int)rs_cw(src),(int)rs_ch(src),h,h1)) {
            float xy[12]; nvn_panel_box b;
            if (wd_geom_data(xy)>0 && nvn_panel_quad(xy,6,&b) &&
                fabsf(b.left+1)<.001f && fabsf(b.right-1)<.001f &&
                fabsf(b.top-1)<.001f && fabsf(b.bottom+1)<.001f) {
                float k=(float)h/h1;
                g_wd_push[1]=.994009f*k*k; g_wd_push[3]=1-k;
                return;
            }
        }
    }
    if (g_panel.matte.detail && !g_panel.matte.ready && g_panel.cover==1 &&
        g_panel.backdrop==t->serial && g_panel.scene!=t->serial &&
        ntex==1 && g_wd_inst==1 && y==0 && x!=0 && g_wd_push[3] && panel_pass(t)) {
        float xy[12]; nvn_panel_box b;
        if (wd_geom_data(xy)>0 && nvn_panel_quad(xy,6,&b) &&
            nvn_panel_matte_edge(&g_panel.matte,tx[0].id,b)) {
            g_panel.page_w=t->d.width; g_panel.page_h=h; g_panel.page_rows=h1-h;
        }
    }
    // An unscrolled page can be built directly on the destination. Collect
    // both types of background and an opposed pair of inner shadow strips.
    // Images, text and interactive items inside the frame stay at guest scale.
    int window=g_bezel.mask.corners==15 && g_bezel.target==t->serial &&
        g_bezel.live &&
        (g_bezel.caps || (!nvn_panel_side(g_bezel.left) && !nvn_panel_side(g_bezel.right)));
    if (!g_panel.source && !g_panel.composed && (!g_bezel.target || window) &&
        ntex>0 && g_wd_inst==1 && x==0 && panel_pass(t)) {
        float xy[12];
        nvn_panel_box b;
        if (!window && center && ntex==1 && g_panel.cover!=3 &&
            wd_geom_data(xy)>0 && nvn_panel_quad(xy,6,&b)) {
            unsigned cover=nvn_panel_background(b);
            if (cover) {
                if (g_panel.backdrop!=t->serial) {
                    g_panel.backdrop=t->serial;
                    g_panel.matte=(nvn_panel_matte){0};
                    g_panel.extendable=0;
                    g_panel.cover=g_panel.shade_top=g_panel.shade_bottom=0;
                }
                g_panel.cover|=cover;
                if (cover==1 && g_wd_push[3] && tx[0].w>0 && tx[0].h>0 &&
                    (uint64_t)tx[0].w*h==(uint64_t)tx[0].h*t->d.width)
                    g_panel.extendable=1;
                if (g_panel.cover==1 && g_panel.scene!=t->serial &&
                    nvn_panel_matte_add(&g_panel.matte,tx[0].id,g_wd_push[3]!=0,
                        tx[0].w>0 && tx[0].h>0 && (uint64_t)tx[0].w*h==(uint64_t)tx[0].h*t->d.width)) {
                    g_panel.page_w=t->d.width; g_panel.page_h=h; g_panel.page_rows=h1-h;
                }
            }
        }
        if ((window || ((g_panel.cover==3 || g_panel.extendable) && g_panel.backdrop==t->serial)) &&
            fabsf(y)>.66f && fabsf(y)<1 && wd_geom_data(xy)>0 && nvn_panel_quad(xy,6,&b)) {
            unsigned margin=nvn_panel_inner_strip(b,y,h);
            if (margin && (!window || margin==g_bezel.mask.margin)) {
                if (y>0) g_panel.shade_top=margin; else g_panel.shade_bottom=margin;
                int reuse=panel_current() && g_panel_plan.composite==t->serial &&
                    g_panel_plan.w==t->d.width && g_panel_plan.h==h &&
                    g_panel_plan.rows==h1-h && g_panel_plan.margin==margin;
                if (g_panel.shade_top && g_panel.shade_top==g_panel.shade_bottom) {
                    g_panel.composed=1; g_panel.target=t->serial; g_panel.tw=t->d.width;
                    g_panel.h=h; g_panel.top=g_panel.bottom=margin;
                    g_panel.sw=reuse ? g_panel_plan.source_w : 0;
                    g_panel.expanded=reuse;
                    g_panel.still=1; g_panel.live=window;
                    if (window && g_bezel.caps && !reuse) {
                        g_panel.first_rows=h1-h;
                        g_panel.expanded=1;
                    }
                }
                if (reuse || (window && g_bezel.caps)) {
                    memset(g_wd_push,0,sizeof g_wd_push);
                    g_panel_shift=(y>0?-.5f:.5f)*(h1-h);
                }
                return;
            }
        }
    }
    // A previously confirmed frame can be covered for several presents by a
    // different page. Require the very same live destination, an initial centered
    // plane, matching dimensions and the same screen generation before reusing it.
    if (center && g_panel_plan.rows && g_panel_plan.composite == t->serial &&
        g_panel_plan.screen == g_wd_gen && g_panel_plan.w == t->d.width &&
        g_panel_plan.h == h && g_panel_plan.rows == h1-h && !g_panel.source)
        g_panel_return = g_wd_frame;
    int known = panel_current() && g_panel_plan.w == t->d.width && g_panel_plan.h == h;
    int before = !g_panel.composed || g_panel.target != t->serial;
    float scale = (float)h/h1;
    if (before && g_panel.h == h && g_panel.sw > t->d.width && g_panel.tiles >= 2 &&
        (center || (same_layer && y == 0)) && g_wd_inst == 1) {
        for (int i = 0; i < ntex; ++i) {
            if (tx[i].w != (int32_t)g_panel.sw || tx[i].h != (int32_t)h) continue;
            int match = (txt[i].serial == g_panel.source ||
                         ((uintptr_t)txt[i].pool == g_panel.pool && txt[i].off == g_panel.off));
            if (!match) continue;
            {
                float xy[12]; nvn_panel_box box;
                if (!g_panel.expanded) {
                    int grid = g_panel.tiled == 3 && g_panel.min_y <= -1 && g_panel.max_y >= 1;
                    int row = g_panel.tiled == 1 && nvn_panel_row_covers(g_panel.row,
                        (float)t->d.width/g_panel.sw, (float)h1/h);
                    if (g_panel_debug && (g_wd_frame % 120 == 0 || row))
                        MLOG("[panel] coverage grid %d single-row %d x %.5f..%.5f y %.5f..%.5f",
                             grid, row, g_panel.row.left, g_panel.row.right, g_panel.row.bottom, g_panel.row.top);
                    if (!grid && !row) {
                        if (g_panel.tiled || !g_panel.matched) continue;
                        g_panel.stacked = 1;
                    }
                }
                if (wd_geom_data(xy) < 1 || !nvn_panel_quad(xy, 6, &box)) continue;
                if (same_layer) { box.left -= x; box.right -= x; }
                if (!nvn_panel_matches_view(box, g_panel.sw, t->d.width)) continue;
            }
            g_panel.composed = 1; g_panel.target = t->serial; g_panel.tw = t->d.width; g_panel.shift_x = x;
            if (known && g_panel.expanded) {
                g_wd_push[1] = .994009f * scale * scale;
                g_wd_push[3] = 1-scale;
                ++g_panel_paints;
            } else if (g_panel.verified && !g_panel.stacked) {
                // Native backing on first use. The middle must stay pixel-sized.
                memset(g_wd_push,0,sizeof g_wd_push);
                if (!g_wd_uvext && panel_clamped(pr->sh[1],txt[i].serial)) {
                    g_wd_push[1]=.994009f*scale*scale;
                    g_wd_push[3]=1-scale;
                    g_panel_fit=1.f/scale;
                    wd_uvx_set(S2A_WIDEN_KEEP);
                    g_args_dirty[1]=1;
                }
            }
            return;
        }
    }
    // During a page transition the backing quad, two edge bands and controls
    // can slide together. Horizontal clipping must not change their heights.
    int sliding = !before && same_layer && fabsf(g_panel.shift_x - x) <= .001f;
    if (same_layer && !sliding && !panel_pass(t)) return;
    if (sliding && x != 0 && y == 0) center = 1;
    if (!before && !g_panel.expanded && g_panel.verified && g_panel.tiled && !g_panel.stacked &&
        center && g_wd_inst==1 && ntex==1 && g_wd_push[3] && !g_panel.top && !g_panel.bottom) {
        float xy[12]; nvn_panel_box b;
        if (wd_geom_data(xy)>0 && nvn_panel_quad(xy,6,&b)) {
            unsigned m=nvn_panel_first_mask(b,g_panel.sw,t->d.width,h,h1);
            if (m) {
                float z=(1.f-2.f*m/h-.002f)*scale;
                g_wd_push[1]=z*z; g_wd_push[3]=1-scale;
                return;
            }
        }
    }
    if (known && center && g_wd_inst == 1 && !g_panel.top && !g_panel.bottom) {
        // Push only the ends of a background mask beyond the inset boundaries.
        if (g_wd_push[3] || (before && (g_panel_plan.frame+1 == g_wd_frame || g_panel_return == g_wd_frame))) {
            float z = (1.f - 2.f*g_panel_plan.margin/h - .002f)*scale;
            g_wd_push[1] = z*z; g_wd_push[3] = 1-scale;
            return;
        }
    }
    if (before) {
        // A single-sided element is not a full backdrop. Keep the vertices together.
        if (g_wd_push[3] && g_wd_inst == 1 && nvn_panel_edge_item(x, y, ntex > 0)) memset(g_wd_push,0,sizeof g_wd_push);
        return;
    }
    if (g_wd_inst == 1 && fabsf(fabsf(y) - 1) < .001f && (fabsf(x)<.001f || sliding) &&
        !(g_panel.top && g_panel.bottom)) {
        float xy[12]; nvn_panel_box box; unsigned rows;
        if (wd_geom_data(xy) > 0 && nvn_panel_quad(xy, 6, &box)) {
            if (sliding) { box.left -= x; box.right -= x; }
            int side = nvn_panel_margin(box, h, &rows);
            if (side>0) g_panel.top = rows;
            if (side<0) g_panel.bottom = rows;
            if (side && !g_panel.expanded && !g_panel.still && g_panel.verified &&
                !g_panel.stacked && g_panel.tiled && nvn_panel_first_view(h,h1,rows)) {
                g_panel.first_rows = h1-h;
                g_panel.expanded = 1;
            }
        }
    }
    int inset = 0;
    if (center && g_panel.inner && g_panel.top && g_panel.top == g_panel.bottom) {
        for (int i = 0; i < ntex; i++) if (tx[i].id == (uint32_t)g_panel.inner &&
            tx[i].w == (int32_t)g_panel.tw && tx[i].h == (int32_t)(h - 2*g_panel.top)) { inset=1; break; }
    }
    if (inset && g_panel.stacked && !nvn_panel_sheet_covers(g_panel.tile, g_panel.sw,
            t->d.width, h, h1, g_panel.top)) return;
    if (inset && g_panel.still) {
        float xy[12]; nvn_panel_box b;
        if (wd_geom_data(xy)<1 || !nvn_panel_quad(xy,6,&b) ||
            fabsf(b.left+1)>.001f || fabsf(b.right-1)>.001f ||
            fabsf(b.top*h-(h-2*g_panel.top))>.25f || fabsf(b.bottom*h+(h-2*g_panel.bottom))>.25f) return;
    }
    if (inset) {
        g_panel_plan = (wd_plan){t->d.width, h, g_panel.sw, g_panel.top, h1-h, g_wd_frame, g_wd_gen, t->serial};
        ++g_panel_proofs;
    }
    if (!g_panel.expanded || (!known && !g_panel.first_rows)) return;
    memset(g_wd_push,0,sizeof g_wd_push);
    if (inset) { g_wd_push[3] = 1-scale; return; }
    unsigned margin = g_panel.first_rows ? (g_panel.top ? g_panel.top : g_panel.bottom) : g_panel_plan.margin;
    float middle = .5f - (float)margin / h;
    if (!g_panel.top && !g_panel.bottom && !g_panel.inner && g_wd_inst==1) {
        if (!g_panel.rail.top && ntex>0 && fabsf(y)>.7f*2*middle && fabsf(y)<2*middle) {
            for (int i=0;i<ntex;++i) if (tx[i].h>0 && tx[i].w>=16*(int64_t)tx[i].h) {
                float xy[12]; nvn_panel_box b;
                if (wd_geom_data(xy)>0 && nvn_panel_quad(xy,6,&b) && nvn_panel_rail(b,2*middle)) g_panel.rail=b;
                break;
            }
        }
        if (g_panel.rail.top) {
            if (nvn_panel_rail_item(g_panel.rail,x,y)) {
                g_panel_shift=(y>0?-.5f:.5f)*(h1-h); ++g_panel_adjusted; return;
            }
            g_panel.rail=(nvn_panel_box){0};
        }
    }
    float *sheet = y > 0 ? &g_panel.upper_sheet : &g_panel.lower_sheet;
    if (!*sheet && !g_panel.inner && g_panel.top && g_panel.bottom &&
        g_wd_inst == 1 && fabsf(x) < .001f && fabsf(y) > middle && fabsf(y) < 2*middle) {
        float xy[12], inside;
        nvn_panel_box rect;
        if (wd_geom_data(xy) > 0 && nvn_panel_quad(xy,6,&rect) &&
            nvn_panel_sheet(rect,2*middle,&inside) == (y > 0 ? 1 : -1)) {
            // Anchor at pixel centers. Avoid excluding the inside edge itself
            // when rounded font or sprite coordinates straddle the boundary.
            *sheet = fmaxf(.0001f, inside - 2.f/h);
            if (g_panel_debug && (g_wd_frame%60==0))
                MLOG("[panel] sheet frame %llu bounds %.5f %.5f", (unsigned long long)g_wd_frame, rect.bottom, rect.top);
        }
    }
    if (*sheet) middle = fminf(middle, *sheet);
    if ((g_panel.top || g_panel.bottom) && fabsf(y) >= middle && fabsf(y) <= 1.001f) {
        // Only a proven full live plane can reveal pixels beyond the
        // original picture. Tint the surplus after its inner composite,
        // before the first horizontal border. Preserve the original alpha.
        if (!g_bezel.caps && g_panel.live && g_panel.inner && !g_panel.dimmed && fabsf(fabsf(y)-1)<.001f &&
            x==0 && !g_wd_row_on && !g_wd_side_on && ntex==1 &&
            nvn_panel_outside(h,h1,g_panel_plan.margin,g_wd_rows)) {
            memset(g_wd_sides,0,sizeof g_wd_sides);
            g_panel.dimmed=g_panel_dim=g_wd_row_on=1;
        }
        if (g_panel.still && g_panel.inner && !nvn_panel_rim(x,y,t->d.width,h,g_panel_plan.margin)) {
            // Side ornaments can pivot well inside the content. Require
            // physical contact with an outer edge before shifting them.
            float xy[12]; nvn_panel_box b;
            if (g_wd_inst!=1 || fabsf(x)<.5f || wd_geom_data(xy)<1 || !nvn_panel_quad(xy,6,&b) ||
                (fabsf(b.left+1)>.001f && fabsf(b.right-1)>.001f &&
                 fabsf(b.top-1)>.001f && fabsf(b.bottom+1)>.001f)) return;
        }
        g_panel_shift = (y>0 ? -.5f : .5f) * (h1-h); ++g_panel_adjusted;
    }
}

// Width expansion keeps rigid border pieces intact. Only the strips which
// bridge both sides span the new canvas. Coordinates are logical clip space.
static void panel_wide_span(nvn_panel_box b, uint32_t w, uint32_t w1, int side) {
    float half=.5f*(float)(w1-w);
    memset(g_wd_push,0,sizeof g_wd_push);
    wd_uvext_set(0);
    if (side) { g_panel_dx=half*side; return; }
    float ratio=(float)(w1-w)*2/(w*(b.right-b.left));
    g_panel_dw=w1*ratio;
    g_panel_dx=-.5f*g_panel_dw-.25f*w*ratio*(b.left+b.right);
}
static int panel_wide_color(const tex_t *t, uint32_t w, uint32_t h, uint32_t w1) {
    if (!t || !t->serial || !t->d.height || (uint64_t)t->d.width*h!=(uint64_t)t->d.height*w) return 0;
    id<MTLTexture> src=tex_mtl(t);
    return src && rs_ch(src)==t->d.height && rs_cw(src)>t->d.width &&
        fabs((double)rs_cw(src)*w-(double)w1*t->d.width)<=w;
}
static void panel_wide_draw(const tex_t *t, NvProg *pr, int count,
                            const s2a_widen_tex *tx,const tex_t *tex) {
    if (nvn_panel_source_size(t->d.width,t->d.height) && panel_source(t,pr,1)) return;
    panel_track_filter(t,count,tx,tex);
    if (panel_clipped(t,pr,count,tx,tex)) return;
    // Columns describe a proven tiled plane, not every draw under a border.
    // Require this frame, the current screen and target, before its inset copy.
    if (g_panel.composed && g_panel.frame==g_wd_frame && g_panel.target==t->serial &&
        g_panel.tiles>=2 && g_bezel.target==t->serial && g_bezel.mask.corners==15 &&
        !g_bezel.sampled && g_columns.target==t->serial && g_columns.frame==g_wd_frame &&
        g_columns.screen==g_wd_gen && g_columns.w==t->d.width && g_columns.h==t->d.height &&
        g_columns.actual>g_columns.w && g_wd_vc==6 && panel_pass(t) &&
        panel_screen_sprite(t,pr,count,tx,tex,1)) return;
    if (g_bezel.target && count==1 && t->d.width==g_bezel.w && tx[0].id==(uint32_t)g_bezel.target &&
        nvn_panel_mask_closed(g_bezel.mask,g_bezel.h,t->d.height) && panel_pass(t) &&
        wd_tex_r(t)==g_bezel.full_width && g_bezel.full_width>t->d.width) {
        g_bezel.wide_copy=(nvn_panel_image){t->serial,(uintptr_t)t->pool,t->off,t->d.width,t->d.height};
        g_wd_mode=S2A_WIDEN_SCALEK;
        wd_uvx_set(g_wd_mode);
        memset(g_wd_push,0,sizeof g_wd_push);
        return;
    }
    if (g_wd_mode==S2A_WIDEN_SCALEK && count==1 &&
        g_wd_inst==1 && (g_wd_vc==3 || g_wd_vc==6) && t->serial && tex[0].serial &&
        tex[0].serial!=t->serial && tx[0].h>=180 && t->d.height>=360 &&
        (uint64_t)t->d.width*9==(uint64_t)t->d.height*16 && panel_pass(t)) {
        g_panel.scene=t->serial;
        g_panel.scene_full=panel_wide_color(tex,t->d.width,t->d.height,wd_tex_r(t));
        g_panel.lateral=nvn_panel_visible_fraction(g_panel.guards,tx[0].w,tx[0].h);
    }
    if (!count || count>4 || g_wd_inst!=1 || g_wd_vc!=6 ||
        (g_wd_mode!=S2A_WIDEN_HOR && !panel_scaled_backing(t,count,tx)) ||
        !pr->sh[0] || !pr->sh[1] || pr->sh[0]->layer_out || !pr->sh[0]->push ||
        !t->serial || !tx[0].id || !tex[0].serial || tex[0].serial==t->serial ||
        !t->d.width || t->d.height<360 || (uint64_t)t->d.width*9!=(uint64_t)t->d.height*16 ||
        g_wd_row_on || g_wd_side_on || !panel_pass(t)) return;
    uint32_t w=t->d.width, h=t->d.height, w1=wd_tex_r(t);
    if (w1<=w || (w1-w)%2) return;
    float x=0,y=0; int planar=0;
    for (uint32_t m=g_wd_bound[0];m;m&=m-1) {
        int r=__builtin_ctz(m);
        if (!g_wd_gpu[0][r]) continue;
        const float *p=(g_wd_viewm[0] & (1u<<r)) ? (const float *)g_wd_cbv[0][r] :
                       (const float *)(uintptr_t)g_wd_b[0][r].ptr;
        if (nvn_panel_anchor(p,g_wd_b[0][r].len,&x,&y)) {planar=1;break;}
    }
    if (!planar) return;
    if (g_wd_mode!=S2A_WIDEN_HOR) {
        panel_border_piece(t,count,tx,x,y);
        return;
    }
    nvn_panel_box b;
    float xy[12];
    if (!g_bezel.mask.corners && g_panel.scene==t->serial && g_panel.scene_full &&
        fabsf(fabsf(x)-1)<.001f && fabsf(y)<1 && tx[0].w>0 && tx[0].h>0 &&
        wd_geom_data(xy)>0 && nvn_panel_quad(xy,6,&b)) {
        int side=nvn_panel_side(b);
        if (side && !y && count==1 && nvn_panel_subview(b,w,h,tx[0].w,tx[0].h)) {
            if (side>0) g_bezel.right=b; else g_bezel.left=b;
            g_bezel.target=t->serial;
            g_bezel.w=w;g_bezel.h=h;
            panel_wide_span(b,w,w1,side);
            float offset=roundf(g_panel_dx*g_panel.lateral);
            float extra=fabsf(g_panel_dx-offset);
            if (extra>0) {
                // Keep the curved inside of the mask at the same scale as
                // the scene. Only the exterior may sample beyond its edge.
                g_panel_dx=offset;
                float k=(float)w/w1;
                g_wd_push[0]=2*extra/w1;
                g_wd_push[1]=.994009f*k*k;
                g_panel_extend_side=side;
                g_args_dirty[1]=1;
                wd_uvext_set(1+2*extra/((b.right-b.left)*w));
            }
            return;
        }
        unsigned opening=(unsigned)lroundf(g_bezel.left.top*h);
        if (g_bezel.target==t->serial && nvn_panel_enclosure(g_bezel.left,g_bezel.right,h,opening) &&
            b.left*b.right>0 && b.right-b.left<1 && (fabsf(b.left+1)<.001f || fabsf(b.right-1)<.001f)) {
            panel_wide_span(b,w,w1,x>0?1:-1);
            g_panel_dx=roundf(g_panel_dx*g_panel.lateral);
            return;
        }
    }
    if (count==1 && !x && !y && g_bezel.mask.corners!=15 && tx[0].h>0 &&
        wd_geom_data(xy)>0 && nvn_panel_quad(xy,6,&b)) {
        nvn_panel_mask m={0};
        if(g_bezel.target==t->serial && g_bezel.mask_source==tx[0].id)m=g_bezel.mask;
        if(nvn_panel_mask_add(&m,b,h)) {
            g_bezel.target=t->serial; g_bezel.mask=m;g_bezel.mask_source=tx[0].id;
            g_bezel.w=w; g_bezel.h=h; g_bezel.full_width=w1;
            if (m.corners==15 && g_columns.frame+1==g_wd_frame && g_columns.target==t->serial &&
                g_columns.actual==w1 && g_columns.alpha) {
                id<MTLTexture> bg=tex_mtl(t);
                if (bg && bg.width==w1 && bg.height==h && bg.textureType==MTLTextureType2D &&
                    bg.sampleCount==1 && (bg.usage & MTLTextureUsageShaderRead))
                    g_panel_underlay=bg;
            }
            return;
        }
    }
    int rim=g_bezel.target==t->serial && g_bezel.mask.corners==15;
    if (!g_wd_uvext && tx[0].w>0 && tx[0].h>=180 &&
        llabs((int64_t)tx[0].w*9-(int64_t)tx[0].h*16)<=16 &&
        wd_geom_data(xy)>0 && nvn_panel_quad(xy,6,&b) &&
        nvn_panel_subview(b,w,h,tx[0].w,tx[0].h)) {
        int same=1;
        for (int j=1;j<count;++j)
            if (tx[j].w!=tx[0].w || tx[j].h!=tx[0].h || !tex[j].serial ||
                tex[j].serial==t->serial) { same=0; break; }
        if (same) {
            id<MTLTexture> src=tex_mtl(tex);
            if (src && rs_ch(src)==(NSUInteger)tx[0].h && rs_cw(src)>(NSUInteger)tx[0].w &&
                fabs((double)rs_cw(src)*w-(double)w1*tx[0].w)<=w) {
                wd_uvx_set(S2A_WIDEN_KEEP);
                memset(g_wd_push,0,sizeof g_wd_push);
                return;
            }
        }
    }
    if (rim && !x && !y && tx[0].w>(int)w && tx[0].h==(int)h &&
        nvn_panel_source_size(tx[0].w,h) && wd_geom_data(xy)>0 &&
        nvn_panel_quad(xy,6,&b) && nvn_panel_matches_view(b,tx[0].w,w)) {
        int matched=g_panel.sw==(uint32_t)tx[0].w && g_panel.h==h && g_panel.tiles>=2 &&
                    (g_panel.source==tex[0].serial || (g_panel.pool && g_panel.pool==(uintptr_t)tex[0].pool && g_panel.off==tex[0].off));
        if (matched && w1>g_panel.sw && !((w1-g_panel.sw)&1) &&
            ((g_panel.verified && g_panel.tiled==3 && g_panel.min_y<=-1 && g_panel.max_y>=1) ||
             (g_panel.expanded && g_columns.target==t->serial))) {
            g_columns=(wd_columns){w,h,g_panel.sw,w1,g_wd_gen,g_wd_frame,t->serial,
                (S.color.blend_en&1) && S.blend[0].src_rgb==NVN_BLEND_FUNC_SRC_ALPHA &&
                S.blend[0].dst_rgb==NVN_BLEND_FUNC_ONE_MINUS_SRC_ALPHA};
            id<MTLTexture> image=tex_mtl(tex);
            if (g_panel.expanded && image && rs_cw(image)==w1 && rs_ch(image)==h) {
                g_panel_dw=w1*((float)w1/g_panel.sw-1);
                g_panel_dx=-.5f*g_panel_dw;
                memset(g_wd_push,0,sizeof g_wd_push);
                wd_uvext_set(0);
            }
        }
        g_panel.target=t->serial;g_panel.tw=w;g_panel.h=h;
        g_panel.composed=g_panel.expanded=1;
        return;
    }
    if (!y && g_panel.filter.name && t->serial==g_panel.target &&
        panel_filtered(tex,tx) && panel_wide_color(tex,w,h,w1) &&
        wd_geom_data(xy)>0 && nvn_panel_quad(xy,6,&b) && nvn_panel_layer(b,x)) {
        panel_wide_span(b,w,w1,0);
        return;
    }
    if (!y && !rim && count>=2 && count<=3 && tx[0].h>=180 &&
        nvn_panel_ramp(tx[1].w,tx[1].h) && panel_wide_color(tex,w,h,w1) &&
        wd_geom_data(xy)>0 && nvn_panel_quad(xy,6,&b) && nvn_panel_layer(b,x)) {
        int axes=nvn_panel_ramp(tx[1].w,tx[1].h);
        if(count==3) {
            int other=nvn_panel_ramp(tx[2].w,tx[2].h);
            if(!other || axes==other)return;
            axes|=other;
        }
        memset(g_wd_push,0,sizeof g_wd_push);
        wd_uvext_set(0);
        if(axes&1) wd_uvx_set(S2A_WIDEN_KEEP);
        else panel_wide_span(b,w,w1,0);
        return;
    }
    if (!rim && panel_border_piece(t,count,tx,x,y)) return;
    if (!rim) return;
    if (g_bezel.wide_copy.name && !x && !y) {
        for (int j=0;j<count;++j) {
            if (nvn_panel_input(g_bezel.wide_copy,tex[j].serial,(uintptr_t)tex[j].pool,tex[j].off,tx[j].w,tx[j].h) &&
                wd_geom_data(xy)>0 && nvn_panel_quad(xy,6,&b) &&
                fabsf(b.left+1)<.001f && fabsf(b.right-1)<.001f &&
                fabsf(b.top*h-tx[j].h)<.25f && fabsf(b.bottom*h+tx[j].h)<.25f) {
                g_bezel.sampled=1;
                panel_wide_span(b,w,w1,0);return;
            }
        }
    }
    // Solid bars and inner icon grids can precede the inset round-trip.
    // They do not authorize treating interior sprites as frame elements.
    if (!g_bezel.sampled) return;
    if (fabsf(y)>.999f && fabsf(x)<.001f) {
        unsigned rows=0;
        if (wd_geom_data(xy)>0 && nvn_panel_quad(xy,6,&b)) {
            int side=nvn_panel_margin(b,h,&rows);
            if(side && rows==g_bezel.mask.margin) {
                g_bezel.band|=side>0?1:2;
                panel_wide_span(b,w,w1,0);
                return;
            }
        }
    }
    if(g_bezel.band!=3 || !(nvn_panel_edge_item(x,y,1) || fabsf(x)>.999f)) return;
    if(wd_geom_data(xy)<1 || !nvn_panel_quad(xy,6,&b)) return;
    int where=nvn_panel_edge_span(b);
    if(where)panel_wide_span(b,w,w1,where==2?0:where);
}
