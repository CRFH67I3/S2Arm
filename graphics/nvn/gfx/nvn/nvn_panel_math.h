// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// Geometric evidence for expanding a tiled canvas and its inset frame.
// Inputs are original clip coordinates and logical pixel dimensions, never shader or title IDs.
#ifndef S2A_NVN_PANEL_MATH_H
#define S2A_NVN_PANEL_MATH_H
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

typedef struct { float left, bottom, right, top; } nvn_panel_box;

static inline int nvn_panel_source_size(uint32_t w, uint32_t h) {
    // Allow horizontal overscan, but reject the normal screen, unrelated atlases and tiny targets.
    return h >= 360 && w <= 16384 && h <= 8192 &&
           (uint64_t)w * 9 > (uint64_t)h * 16 + 8 && (uint64_t)w * 9 <= (uint64_t)h * 24;
}

static inline int nvn_panel_ortho(const float *p, uint32_t bytes, uint32_t w, uint32_t h) {
    if (!p || bytes < 64 || !w || !h || !(p[0] > 0 && p[5] > 0 && p[10] != 0 &&
        isfinite(p[10]) && isfinite(p[11]) && p[15] == 1.0f)) return 0;
    for (int i = 0; i < 15; ++i)
        if (i != 0 && i != 5 && i != 10 && i != 11 && p[i] != 0.0f) return 0;
    return fabsf((p[5] * h) / (p[0] * w) - 1.0f) < 1.e-4f;
}

// Two triangles with four distinct axis-aligned corners and an actual diagonal.
// Degenerate triangles, non-finite coordinates and duplicate coverage are not rectangles.
static inline int nvn_panel_quad(const float *xy, int n, nvn_panel_box *out) {
    if (n != 6 || !xy || !out) return 0;
    nvn_panel_box b = {INFINITY, INFINITY, -INFINITY, -INFINITY};
    for (int i = 0; i < 6; ++i) {
        float x = xy[2*i], y = xy[2*i+1];
        if (!isfinite(x) || !isfinite(y)) return 0;
        b.left = fminf(b.left, x); b.right = fmaxf(b.right, x);
        b.bottom = fminf(b.bottom, y); b.top = fmaxf(b.top, y);
    }
    if (b.right - b.left < 1e-4f || b.top - b.bottom < 1e-4f) return 0;
    unsigned mask[2] = {0, 0};
    for (int i = 0; i < 6; ++i) {
        float x = xy[2*i], y = xy[2*i+1];
        if ((x != b.left && x != b.right) || (y != b.top && y != b.bottom)) return 0;
        unsigned corner = (x == b.right) | ((y == b.top) << 1);
        mask[i / 3] |= 1u << corner;
    }
    unsigned diag = mask[0] & mask[1];
    if ((mask[0] | mask[1]) != 15 || (diag != 6 && diag != 9)) return 0;
    *out = b;
    return 1;
}

// At high zoom a single row may span the entire height. Only merge touching
// or overlapping members of the same row. A gap cannot be inferred as covered.
static inline int nvn_panel_extend_row(nvn_panel_box *row, nvn_panel_box q) {
    if (!row || !(q.left < q.right && q.bottom < q.top) ||
        !(fabsf(q.top - row->top) <= .0001f && fabsf(q.bottom - row->bottom) <= .0001f &&
          q.left <= row->right + .0001f && q.right >= row->left - .0001f)) return 0;
    row->left = fminf(row->left, q.left);
    row->right = fmaxf(row->right, q.right);
    return 1;
}
static inline int nvn_panel_row_covers(nvn_panel_box row, float x, float y) {
    return x > 0 && y >= 1 && row.left <= -x && row.right >= x && row.bottom <= -y && row.top >= y;
}

static inline int nvn_panel_same_sheet(nvn_panel_box a, nvn_panel_box b) {
    return fabsf(a.left - b.left) < .0001f && fabsf(a.bottom - b.bottom) < .0001f &&
           fabsf(a.right - b.right) < .0001f && fabsf(a.top - b.top) < .0001f;
}

// Identical oversized layers count as just one image. Their joint extent must
// cover the visible inset at the new size, before moving either edge band.
static inline int nvn_panel_sheet_covers(nvn_panel_box b, unsigned sw, unsigned w,
                                          unsigned h, unsigned h1, unsigned margin) {
    if (!w || w >= sw || !h || h1 <= h || !margin || margin > h / 4 ||
        !isfinite(b.left) || !isfinite(b.bottom) || !isfinite(b.right) || !isfinite(b.top) ||
        b.right - b.left <= 2 || b.top - b.bottom <= 2) return 0;
    return nvn_panel_row_covers(b, (float)w / sw, fmaxf(1, (float)(h1 - 2*margin) / h));
}

// Source and destination must both have acquired rows at the same ratio.
// Each texture rounds independently to the nearest even pixel.
static inline int nvn_panel_full_source(int w, int h, int actual_w, int actual_h, unsigned dst, unsigned dst_h) {
    return w > 0 && h >= 180 && actual_w == w && actual_h > h && dst && dst_h > dst &&
           (int64_t)w*9 == (int64_t)h*16 &&
           fabs((double)actual_h*dst - (double)dst_h*h) <= dst;
}

// A viewport size and its reciprocal are not a projection matrix. Accept
// only a single change in this leading vector and an identical remainder.
// The source and the replacement must describe the same canvas expansion.
static inline int nvn_panel_extent_only(const void *src, const void *dst, size_t bytes,
                                        unsigned extent, unsigned grown, int wider) {
    if (!src || !dst || bytes < 16 || !extent || grown <= extent) return 0;
    float a[4], b[4];
    memcpy(a,src,sizeof a); memcpy(b,dst,sizeof b);
    unsigned i = a[0] >= 1 ? 0 : 2, j = i^2u;
    unsigned axis = wider ? i : i+1;
    float w = a[i], h = a[i+1], after = b[axis];
    if (!(w >= 16 && w <= 16384 && h >= 180 && h <= 16384 &&
          after > a[axis] && after <= 16384) ||
        a[axis^1u] != b[axis^1u] || w != floorf(w) || h != floorf(h) || after != floorf(after) ||
        (int)w*9 != (int)h*16 ||
        fabs((double)after*extent - (double)grown*a[axis]) > extent) return 0;
    if (!(fabsf(w*a[j]-1) < .0001f && fabsf(b[i]*b[j]-1) < .0001f &&
          fabsf(h*a[j+1]-1) < .0001f && fabsf(b[i+1]*b[j+1]-1) < .0001f)) return 0;
    return bytes == 16 || !memcmp((const uint8_t *)src+16,(const uint8_t *)dst+16,bytes-16);
}

static inline int nvn_panel_rail(nvn_panel_box a, float inner) {
    float middle = fabsf(.5f*(a.top + a.bottom)), thick = a.top - a.bottom;
    return inner > .5f && inner < 1 && a.left >= -1 && a.right <= 1 &&
           a.right-a.left > 1 && thick > 0 && thick < .065f &&
           middle >= .7f*inner && middle + .5f*thick < inner;
}

static inline int nvn_panel_rail_item(nvn_panel_box a, float x, float y) {
    float range = 2*(a.top-a.bottom);
    return x >= a.left - range && x <= a.right + range &&
           y >= a.bottom - range && y <= a.top + range;
}

// Paired side pieces inside a closed border. Require a finite central opening
// and a symmetric inset. A single side decoration is insufficient.
static inline int nvn_panel_side(nvn_panel_box a) {
    if (!(fabsf(a.top+a.bottom)<.001f && a.top > .5f && a.top < .999f)) return 0;
    if (fabsf(a.left+1)<.001f && a.right > -.9f && a.right < -.1f) return -1;
    if (fabsf(a.right-1)<.001f && a.left > .1f && a.left < .9f) return 1;
    return 0;
}
static inline int nvn_panel_enclosure(nvn_panel_box l, nvn_panel_box r, unsigned h, unsigned inner) {
    return h && inner<h && inner>h/2 && nvn_panel_side(l)<0 && nvn_panel_side(r)>0 &&
           fabsf(l.right+r.left)<.001f && fabsf(l.top*h-inner)<.25f && fabsf(r.top*h-inner)<.25f;
}


// A pair of opposite, full-height masks can describe the sides of a
// centered aperture. Each mask must have been drawn at its own aspect.
// Derive the new arcs from the side geometry, without rescaling the scene,
// the existing opening or the coordinates of the controls inside it.
typedef struct {
    uint32_t margin, inner;
    float horizontal, vertical, uv;
} nvn_panel_aperture;

static inline int nvn_panel_aperture_fit(nvn_panel_box left, nvn_panel_box right,
        uint32_t w, uint32_t h, uint32_t h1, uint32_t tw, uint32_t th, nvn_panel_aperture *out) {
    if (!out || !tw || !th || w>16384 || h1>16384 || !w || !h || h1<=h ||
        (h1-h)%2 || tw>w || th>h || nvn_panel_side(right)!=1) return 0;
    uint32_t inner=(uint32_t)lrintf(right.top*h);
    if (!nvn_panel_enclosure(left,right,h,inner) || (h-inner)%2) return 0;
    float x=right.left, y=right.top;
    float opening=w*x, side=.5f*(w-opening);
    // Require a near-square opening with enough mask depth for both caps.
    // Reject fractional seams, cropped atlases and views thinner than the
    // extension: clamping along the radial axis would expose a straight edge.
    if (fabsf(opening-inner)>inner*.125f || fabsf(side-roundf(side))>.05f ||
        fabsf(side*th-inner*(float)tw)>th*.5f || x*(inner+h1-h)>inner) return 0;
    *out=(nvn_panel_aperture){(h-inner)/2,inner,(float)w/(h*y),h*y/(x*w),1.f/x};
    return 1;
}

// Change just the view basis in a temporary vertex constant block. The
// rotated quadrilateral begins exactly at the previous inner edge. The
// long axis is extended with a clamped sampler, not with stretched UVs.
static inline int nvn_panel_aperture_basis(const float *p, uint32_t n, unsigned w, unsigned h1) {
    if (!p || n<28*sizeof(float) || !w || !h1 || p[14]!=-1 || p[15] || p[1] || p[2] ||
        p[3] || p[4] || p[6] || p[7] || p[12] || p[13] || p[17] || p[18] || p[20] ||
        p[22] || p[23] || p[24] || p[25] || !(p[0]>0 && p[5]>0 && p[16]>0 && p[21]>0 &&
        p[26]>0 && p[27]<0 && fabsf(p[5]*h1/(p[0]*w)-1)<.001f)) return 0;
    for (unsigned i=0; i<28; ++i) if (!isfinite(p[i])) return 0;
    return fabsf(fabsf(p[0]*p[19]/p[27])-1.f)<.001f;
}
static inline int nvn_panel_aperture_turn(const float *in, float *out, int direction, nvn_panel_aperture cap) {
    float a[4], b[4];
    if (!in || !out || in==out || (direction!=-1 && direction!=1)) return 0;
    for (int i=0; i<4; ++i) {
        a[i]=in[20+i]*cap.horizontal*direction;
        b[i]=-in[16+i]*cap.vertical*direction;
        if (!isfinite(a[i]) || !isfinite(b[i])) return 0;
    }
    for (int i=0; i<4; ++i) { out[16+i]=a[i]; out[20+i]=b[i]; }
    return 1;
}


// A centered full backing plus a matching inset can identify a framed
// non-scrolling page. Reject asymmetric, partial and non-integral coverage.
static inline int nvn_panel_background(nvn_panel_box b) {
    if (!(fabsf(b.left+b.right)<.001f && fabsf(b.bottom+1)<.001f && fabsf(b.top-1)<.001f)) return 0;
    if (fabsf(b.right-1)<.001f) return 1;
    return b.right>1.001f && b.right<1.5f ? 2 : 0;
}
static inline unsigned nvn_panel_inner_strip(nvn_panel_box b, float anchor, unsigned h) {
    float outer=anchor>0 ? b.top : -b.bottom;
    float inside=anchor>0 ? b.bottom : -b.top;
    if (!h || h>8192 || !(fabsf(b.left+1)<.001f && fabsf(b.right-1)<.001f &&
        fabsf(outer-fabsf(anchor))<.001f && outer>.66f && outer<1 &&
        inside>.5f && inside<outer && outer-inside<.25f)) return 0;
    float m=(1-outer)*(.5f*h);
    return m>=1 && fabsf(m-roundf(m))<.05f ? (unsigned)roundf(m) : 0;
}

static inline int nvn_panel_matches_view(nvn_panel_box b, uint32_t source_w, uint32_t screen_w) {
    if (!screen_w || source_w <= screen_w) return 0;
    float x = (float)source_w / screen_w;
    return fabsf(b.left + x) < .001f && fabsf(b.right - x) < .001f &&
           fabsf(b.top - 1) < .001f && fabsf(b.bottom + 1) < .001f;
}

// Uniformly scaled 2D picture contained in the original canvas. Allow
// a half-texel rounding of the logical dimensions at each axis.
static inline int nvn_panel_subview(nvn_panel_box b, unsigned w, unsigned h, int sw, int sh) {
    if (!w || !h || sw<=0 || sh<=0 || !(b.left>=-1 && b.right<=1 && b.bottom>=-1 && b.top<=1)) return 0;
    double x=.5*(b.right-b.left)*w, y=.5*(b.top-b.bottom)*h;
    if (!(x>1 && y>1 && x<w-1 && y<h-1)) return 0;
    return fabs(x*sh-y*sw)<=.5*(x+y);
}

// A full-screen reconstruction pass samples texel centers of the actual
// depth plane. Its logical scale can differ from the allocated height by
// a fraction of a pixel. Preserve sub-rectangles and intentionally inset views.
static inline int nvn_wide_depth_extent(float x, float y, float w, float h,
                                         unsigned dw, unsigned dh, unsigned cw, unsigned ch,
                                         const float rect[4]) {
    return x==0 && y==0 && dw && dh && w==dw && h==dh && cw==dw && ch>dh &&
           rect[0]==0 && rect[2]==cw && fabsf(rect[1])<=.501f &&
           fabsf(rect[3]-ch)<=1.001f && fabsf(2*rect[1]+rect[3]-ch)<.001f;
}

// A full guest image and a separate linear ramp can share a draw. A
// horizontal ramp is invariant along the expanded axis. A vertical ramp
// must remain in guest coordinates, independently of the image storage.
static inline int nvn_panel_ramp(int w, int h) {
    if (w <= 0 || h <= 0) return 0;
    if (w >= 32 && w >= 16*(int64_t)h) return 1;
    if (h >= 32 && h >= 16*(int64_t)w) return 2;
    return 0;
}
static inline int nvn_panel_layer(nvn_panel_box b, float x) {
    return fabsf(b.top-1) < .001f && fabsf(b.bottom+1) < .001f &&
           fabsf(b.left-x+1) < .001f && fabsf(b.right-x-1) < .001f;
}

// A translated full-frame layer may clip away the part outside its target.
// The scissor must follow the two page edges to within a raster pixel.
static inline int nvn_panel_slide(nvn_panel_box b, unsigned w, int x, int width) {
    if (!w || x < 0 || width < 1 || (unsigned)width >= w ||
        (uint64_t)x + width > w) return 0;
    float dx = (b.left + b.right) * .5f;
    if (!nvn_panel_layer(b,dx) || dx == 0 || !(fabsf(dx) < 2.f)) return 0;
    float shift = dx * (.5f * w);
    return fabsf(x - fmaxf(0,shift)) <= 1.01f &&
           fabs((x + (double)width) - (w + fminf(0,shift))) <= 1.01f;
}

typedef struct {
    uint64_t target, draw;
    int x, y, w, h;
} nvn_panel_inset;

static inline int nvn_panel_inset_matches(nvn_panel_inset a, nvn_panel_inset b) {
    return a.target && a.target == b.target && a.draw != UINT64_MAX && a.draw + 1 == b.draw &&
           a.x == b.x && a.y == b.y && a.w == b.w && a.h == b.h;
}

// Require a small clipped 2D plane sampled one-to-one in the guest's
// coordinates. A crop through a scene or a full-screen copy cannot qualify.
static inline int nvn_panel_inset_plane(nvn_panel_inset s, nvn_panel_box b,
        unsigned w, unsigned h, int tw, int th) {
    if (!s.target || !w || !h || s.x < 0 || s.y < 0 || s.w < 1 || s.h < 1 ||
        (uint64_t)s.x+s.w > w || (uint64_t)s.y+s.h > h ||
        2ull*s.w > w || 2ull*s.h > h || tw < 1 || th < 1 ||
        2LL*tw < s.w || 2LL*th < s.h || tw > s.w || th > s.h) return 0;
    float x0=(1+b.left)*(.5f*w), x1=(1+b.right)*(.5f*w);
    float y0=(1-b.top)*(.5f*h), y1=(1-b.bottom)*(.5f*h);
    return x0 >= s.x-1 && x1 <= (int64_t)s.x+s.w+1 &&
           y0 >= s.y-1 && y1 <= (int64_t)s.y+s.h+1 &&
           fabsf((x1-x0)-tw) <= 1 && fabsf((y1-y0)-th) <= 1;
}

// A depth-free instance batch can retain a verified UI projection while it
// changes size. Match by live resource identity and geometry, never by content.
typedef struct {
    uint64_t target, texture, program;
    uint32_t generation, instances, slot, w, h;
} nvn_quad_key;
typedef struct {
    nvn_quad_key key;
    uint64_t frame;
    float sx,sy,x,y,z,depth,distance,base_x,base_y;
} nvn_quad_entry;
typedef struct { nvn_quad_entry entries[16][4]; } nvn_quad_cache;

// Learn only a matrix the core actually centered. A change elsewhere
// in a uniform is not proof of a protected screen plane.
static inline int nvn_quad_centered(const float *p,const float *q,unsigned h,unsigned h1) {
    if (!p || !q || !h || h1<=h || p[5]==0 || !p[15]) return 0;
    float k=(float)h/h1;
    for (unsigned j=0;j<16;j++) {
        if (!isfinite(q[j]) || !isfinite(p[j])) return 0;
        if (j<4 || j>=8) { if (p[j]!=q[j]) return 0; }
        else if (!(fabsf(q[j]-k*p[j])<=fmaxf(1,fabsf(p[j]))/h1)) return 0;
    }
    return p[5]!=q[5];
}

static inline int nvn_quad_carry(nvn_quad_cache *cache, uint64_t frame,
                                nvn_quad_key k, const float *p, int verified) {
    if (!cache || !p || !k.target || !k.texture || !k.program || !k.instances || !k.w || !k.h ||
        p[1] || p[2] || p[4] || p[6] || p[8] || p[9] || p[12] || p[13] || p[14]!=-1 ||
        !(p[0]>0 && p[5]!=0 && p[15]>0 && isfinite(p[0]) && isfinite(p[5]) &&
          isfinite(p[10]) && isfinite(p[11]) && isfinite(p[15]))) return 0;
    float x=p[3]/p[15], y=p[7]/p[15];
    if (!(fabsf(x)<=1 && fabsf(y)<=1)) return 0;
    nvn_quad_entry *set=cache->entries[(k.texture^k.target^k.program^k.instances)&15],*old=set;
    for (int i=0;i<4;i++) {
        nvn_quad_entry *r=set+i;
        if (!r->key.target || (old->key.target && r->frame<old->frame)) old=r;
        if (frame<r->frame || frame-r->frame>1 || k.target!=r->key.target ||
            k.texture!=r->key.texture || k.program!=r->key.program || k.instances!=r->key.instances ||
            k.slot!=r->key.slot || k.generation!=r->key.generation || k.w!=r->key.w || k.h!=r->key.h ||
            r->distance!=p[15] || r->z!=p[10] || r->depth!=p[11]) continue;
        // Require a continuous axis-aligned change about a pivot on the
        // original canvas. Include one pixel of rounding at the anchor.
        float dx=fabsf(p[0]/r->sx-1),dy=fabsf(p[5]/r->sy-1);
        if (!(dx<.0625f && dy<.0625f && fabsf(x-r->x)<=dx+2.f/k.w &&
              fabsf(y-r->y)<=dy+2.f/k.h)) continue;
        // Bound drift from the last core-verified scale as well as the
        // preceding draw. An unverified sequence cannot train a new basis.
        if (!verified && (fabsf(p[0]/r->base_x-1)>.125f || fabsf(p[5]/r->base_y-1)>.125f)) continue;
        if (verified) { r->base_x=p[0]; r->base_y=p[5]; }
        r->frame=frame;r->x=x;r->y=y;r->sx=p[0];r->sy=p[5];
        return !verified;
    }
    if (verified)
        *old=(nvn_quad_entry){k,frame,p[0],p[5],x,y,p[10],p[11],p[15],p[0],p[5]};
    return 0;
}

// Only a control in the actual border or attached to a lateral edge
// belongs to a stationary frame. An interior cursor can be composed well
// after the frame, separately from its original button or thumbnail.
static inline int nvn_panel_rim(float x, float y, unsigned w, unsigned h, unsigned margin) {
    if (!w || !h || !margin || margin>=h/2 || !(fabsf(x)<=1.001f && fabsf(y)<=1.001f)) return 0;
    return (1-fabsf(y))*h<=2*margin+1 || (1-fabsf(x))*w<=2*margin+1;
}

// A rigid full-frame image on a stretchable backing followed by an
// independent full-frame matte. Each input must cover the original canvas
// exactly. Any padding of the rigid image would expose unrelated layers.
typedef struct {
    uint32_t fill, detail, side;
    float left, right;
    int ready;
} nvn_panel_matte;
static inline int nvn_panel_matte_add(nvn_panel_matte *m, uint32_t src, int stretch, int same_aspect) {
    if (!m || !src) return 0;
    if (!m->fill) { if (stretch) m->fill=src; }
    else if (!m->detail) { if (!stretch && src!=m->fill) m->detail=src; }
    else if (stretch && same_aspect && src!=m->fill && src!=m->detail) m->ready=1;
    return m->ready;
}

// During transitions an independent matte may consist of adjacent
// full-height strips from the same texture. Do not join across a gap.
static inline int nvn_panel_matte_edge(nvn_panel_matte *m, uint32_t source, nvn_panel_box b) {
    if (!m || !source || !m->fill || !m->detail || source==m->fill || source==m->detail ||
        !(b.left>=-1.0001f && b.right<=1.0001f && b.right>b.left &&
          b.right-b.left<1.9999f && fabsf(b.bottom+1)<.0001f && fabsf(b.top-1)<.0001f)) return 0;
    if (m->side==source && (fabsf(b.right-m->left)<.0001f || fabsf(b.left-m->right)<.0001f)) {
        float l=fminf(b.left,m->left), r=fmaxf(b.right,m->right);
        if (l<0 && r>0 && (l<=-.9999f || r>=.9999f)) m->ready=1;
    }
    m->side=source; m->left=b.left; m->right=b.right;
    return m->ready;
}

// A viewfinder may be surrounded by four interlocking pieces. Each piece
// touches one horizontal and one vertical edge and crosses exactly one axis.
// All pieces must agree on both inner edges and the direction of overlap.
typedef struct {
    float x, y;
    unsigned corners, margin;
    int clockwise;
} nvn_panel_mask;
static inline unsigned nvn_panel_mask_add(nvn_panel_mask *m, nvn_panel_box b, unsigned h) {
    if (!m || !h || h>8192) return 0;
    int left=fabsf(b.left+1)<.0001f, right=fabsf(b.right-1)<.0001f;
    if (left==right) return 0;
    int up=fabsf(b.top)>fabsf(b.bottom);
    float outer=up?b.top:-b.bottom, x=left?b.right:b.left, y=up?b.bottom:b.top;
    if (!(outer>.66f && outer<1 && fabsf(x)>0 && fabsf(x)<1 && fabsf(y)>0 && fabsf(y)<outer &&
          ((x>0)==left)!=((y>0)!=up))) return 0;
    float rows=(1-outer)*(.5f*h);
    if (!(rows>=1 && fabsf(rows-roundf(rows))<.05f)) return 0;
    int clockwise=(x>0)==up;
    unsigned margin=(unsigned)roundf(rows);
    if (m->corners && !(margin==m->margin && clockwise==m->clockwise &&
        fabsf(fabsf(x)-m->x)<.0001f && fabsf(fabsf(y)-m->y)<.0001f)) return 0;
    m->x=fabsf(x); m->y=fabsf(y); m->clockwise=clockwise; m->margin=margin;
    m->corners |= 1u << (left+2*up);
    return margin;
}
static inline int nvn_panel_mask_closed(nvn_panel_mask m, unsigned h, unsigned inner) {
    return m.corners==15 && m.margin && h>inner && inner && h-inner==2*m.margin;
}

// The clip must fill a proven, centered opening. Partial clips are
// deliberately excluded, even if their margins happen to be symmetric.
static inline int nvn_panel_opening(unsigned w, unsigned h, unsigned h1, unsigned margin,
                                    int x, int y, int width, int height) {
    return w && h && h1>h && h1<=16384 && !((h1-h)&1) &&
           margin && margin<h/4 && !x && y>0 && (unsigned)y==margin &&
           width>0 && (unsigned)width==w && height>0 && (unsigned)height==h-2*margin;
}
// Oversized geometry crossing an edge can hide the new part of the
// opening. Never enlarge the clip of a label, border or small child.
static inline int nvn_panel_oversized(const float *xy) {
    float l=INFINITY,r=-INFINITY,b=INFINITY,t=-INFINITY;
    for (int i=0;i<6;++i) {
        float x=xy[2*i],y=xy[2*i+1];
        if (!isfinite(x) || !isfinite(y)) return 0;
        l=fminf(l,x); r=fmaxf(r,x); b=fminf(b,y); t=fmaxf(t,y);
    }
    return r-l>1 && t-b>2;
}

static inline int nvn_panel_margin(nvn_panel_box b, uint32_t height, unsigned *margin) {
    if (!margin || !height || fabsf(b.left + 1) > .001f || fabsf(b.right - 1) > .001f) return 0;
    int top = fabsf(b.top - 1) < .001f, bottom = fabsf(b.bottom + 1) < .001f;
    if (top == bottom) return 0;
    float rows = (b.top - b.bottom) * (.5f * height);
    if (!(rows >= 1 && rows <= .17f * height && fabsf(rows - roundf(rows)) < .05f)) return 0;
    *margin = (unsigned)roundf(rows);
    return top ? 1 : -1;
}

// Recover the anchor of a planar UI quad from a row-major projection and a front-facing
// affine transform, or from their product. Do not move depth-bearing world geometry.
static inline int nvn_panel_anchor(const float *p, uint32_t bytes, float *x, float *y) {
    if (!p || bytes < 64 || p[14] != -1 || p[12] || p[13] || p[1] || p[4] ||
        p[8] || p[9] || p[2] || p[6] || !(p[0] > 0 && isfinite(p[0]) && isfinite(p[5])) ||
        !(fabsf(fabsf(p[5] / p[0]) * (9.0f / 16.0f) - 1.0f) < .001f)) return 0;
    float a, b;
    if (p[15] == 0) {
        if (bytes < 112 || p[3] || p[7] || p[18] || p[22] || p[24] || p[25] ||
            !(p[26] > 0 && p[27] < 0 && isfinite(p[27]))) return 0;
        a = p[0] * p[19] / -p[27]; b = p[5] * p[23] / -p[27];
    } else {
        if (!(p[15] > 0 && isfinite(p[15]))) return 0;
        a = p[3] / p[15]; b = p[7] / p[15];
    }
    if (!isfinite(a) || !isfinite(b)) return 0;
    *x = a; *y = b;
    return 1;
}

// A segmented frame directly follows its full-screen backing. Inspect
// at most four adjacent pieces, all with the same material and anchor.
// A later list of icons, even with square textures, must not pay for a
// vertex evaluation or inherit the frame's placement.
typedef struct {
    uint64_t target, draw, material;
    float x,y;
    unsigned count;
} nvn_panel_border;
// The backing's shape is independent of how the core classified its
// viewport. A square texel sheet can itself be a border piece, never a base.
static inline int nvn_panel_backing_size(unsigned w, unsigned h, int sw, int sh) {
    return w && h && sw > 0 && sh > 0 && sw != sh && (uint64_t)sw*2 <= w &&
           (uint64_t)sw*h == (uint64_t)sh*w;
}

static inline int nvn_panel_border_next(nvn_panel_border *s, uint64_t target,
                                         uint64_t draw, uint64_t material, float x, float y) {
    if (!s || !target || !material || s->target!=target || s->draw+1!=draw ||
        s->count>=4 || !isfinite(x) || !(fabsf(y)<1)) return 0;
    if (s->count && (s->x!=x || s->y!=y || s->material!=material)) return 0;
    s->draw=draw; s->material=material; s->x=x; s->y=y;
    ++s->count;
    return 1;
}

// Signed extent left uncovered beyond the outer edge of a rigid frame.
// A translated repeat is clipped to that extent, never into the UI.
// Reject fractional seams and strips too narrow to cover the gap.
static inline int nvn_panel_fringe(float lo, float hi, unsigned base, unsigned grown) {
    if (!base || grown<=base || grown>16384 || ((grown-base)&1) || !(lo<hi) ||
        !isfinite(lo) || !isfinite(hi)) return 0;
    float a=.5f*(grown+lo*base), b=.5f*(grown-hi*base);
    float gap=lo<=-.999f && a>0 ? -a : hi>=.999f && b>0 ? b : 0;
    if (!isfinite(gap) || fabsf(gap)>.5f*(grown-base)+.01f ||
        fabsf(gap)>.5f*base*(hi-lo) || fabsf(gap-roundf(gap))>.01f) return 0;
    return (int)roundf(gap);
}

// A frame made from four interlocking strips has a square overlap at
// each corner. Each strip ends one thickness short of the opposite edge.
// Compare the missing length to its thickness in guest pixels, so a frame
// anchored on a neighbouring page also stays rigid while scrolling.
static inline int nvn_panel_frame_piece(nvn_panel_box b, float x, float y, unsigned w, unsigned h) {
    if (!w || !h || w>16384 || h>16384 || !(b.left<b.right && b.bottom<b.top &&
        b.left<1 && b.right>-1 && b.bottom<1 && b.top>-1 && fabsf(y)<1)) return 0;
    if ((b.top>=.999f)==(b.bottom<=-.999f)) return 0;
    float width=(b.right-b.left)*w, height=(b.top-b.bottom)*h;
    // Coordinates span [-1,1]. Both sides of the equality are in half pixels.
    if (b.left<x && b.right>x && (b.bottom>y || b.top<y))
        return b.right-b.left>2 && width>2*height &&
               fabsf(fabsf(b.right+b.left-2*x)*w-height)<.5f;
    if (b.bottom<y && b.top>y && (b.left>x || b.right<x))
        return fabsf(x)>1 && height>2*width &&
               fabsf(fabsf(b.top+b.bottom-2*y)*h-width)<.5f;
    return 0;
}

// A full logical read of a wider presentation image takes its center.
// Keep partial width reads on the original subregion conversion path.
static inline unsigned nvn_panel_read_inset(unsigned w, unsigned h, unsigned aw, unsigned ah,
                                             int x, int y, int width, int height) {
    if (!w || !h || aw<w || ah<h || aw>16384 || ah>8192 || (aw==w)==(ah==h) ||
        llabs((int64_t)w*9-(int64_t)h*16)>16 || x<0 || y<0 || width<=0 || height<=0 ||
        (uint64_t)x+width>w || (uint64_t)y+height>h) return 0;
    if (aw!=w && (x || y || width!=(int)w || height!=(int)h)) return 0;
    unsigned extra=aw!=w ? aw-w : ah-h;
    return extra&1 ? 0 : extra/2;
}

// After confirming an axis-aligned, contiguous grid, its phase and
// pitch determine the complete cells covering the original view. Keep
// speculative tiles outside those cells out of the visible bounds.
static inline int nvn_panel_cell_envelope(nvn_panel_box cell, unsigned view, unsigned source,
                                            float *left, float *right) {
    if (!view || source<=view || source>16384 || !left || !right ||
        !isfinite(cell.left) || !isfinite(cell.right) || !(cell.left<1 && cell.right>-1))
        return 0;
    float step=cell.right-cell.left;
    if (!(step>=1.f/256 && step<=16)) return 0;
    float half=(float)view/source;
    *left=cell.left+step*floorf((-half-cell.left)/step);
    *right=cell.left+step*ceilf((half-cell.left)/step);
    return *left<=-half+.0001f && *right>=half-.0001f;
}

// The edge of the last submitted tile is expressed in source clip space.
// Limit both the unpainted part and its transition to the added margin.
static inline unsigned nvn_panel_backing_span(unsigned base, unsigned source, unsigned canvas,
                                               float edge, unsigned *cut) {
    if (!cut || !base || source<=base || canvas<=source || canvas>16384 ||
        ((canvas-base)&1u) || !isfinite(edge) || edge<=0 || edge*source<base-1.f) return 0;
    float gap=.5f*((float)canvas-edge*source);
    if (gap<=.01f) return 0;
    unsigned margin=(canvas-base)/2, missing=(unsigned)ceilf(gap-.01f);
    unsigned span=missing+source/36;
    if (span>margin) span=margin;
    if (!span) return 0;
    *cut=missing<span?missing:span-1;
    return span;
}

// The core receives the base texture size. Centering a full mip uses
// padding in that mip's pixels, including rounding of odd extents.
// Require evidence of the base-level offset and an actual level-sized pass.
static inline int nvn_wide_mip_center(unsigned level, unsigned base, unsigned storage,
                                     float origin, float width, float at, float span,
                                     float *mapped, int *clip, int src, int length) {
    if (!level || level>30 || !base || base>16384 || !storage || storage>16384 ||
        origin!=0 || width!=span || !(at>0 && at<=8192) || !mapped) return 0;
    unsigned view=base>>level;
    if (!view) view=1;
    if (view!=width || storage<view) return 0;
    unsigned twice=(unsigned)(at*2);
    if (twice!=at*2 || ((base+twice)>>level)!=storage) return 0;
    if (clip && (src<0 || length<=0 || (unsigned)src+(unsigned)length>view ||
                 (int64_t)*clip-src!=(int)(twice/2))) return 0;
    *mapped=.5f*(storage-view);
    if (clip) *clip=src+(int)((storage-view)/2);
    return 1;
}

// Horizontal span of a quad in a confirmed rim. A band that crosses
// the center connects both ends. The outside pieces move as a whole.
static inline int nvn_panel_edge_span(nvn_panel_box b) {
    if (!(b.left>=-1.001f && b.left<b.right && b.right<=1.001f &&
        b.bottom>=-1.001f && b.bottom<b.top && b.top<=1.001f)) return 0;
    int lateral=b.left<-.999f || b.right>.999f;
    int rim=b.bottom<-.999f || b.top>.999f;
    if (!(rim || lateral) || b.top*b.bottom<=0) return 0;
    if (b.left<0 && b.right>0) return rim && b.right-b.left>=1 && b.top-b.bottom<.4f ? 2 : 0;
    if (b.left>=.25f) return 1;
    if (b.right<=-.25f) return -1;
    return 0;
}

// An overlay can have its origin exactly on an edge (an anchored box) or
// inside a corner (a centered effect over that box). The latter is closer
// to both outer edges than to either axis. Treat both layers as one rigid
// element, provided they are within the original screen.
static inline int nvn_panel_edge_item(float x, float y, int sampled) {
    x = fabsf(x); y = fabsf(y);
    if (!(x <= 1.001f && y <= 1.001f)) return 0;
    return y >= .8f || (sampled && x > .5f && y > .5f);
}

// A full-width panel at one edge can contain several rows of controls.
// Anchor the complete interval, including buttons and separators on the
// inside of the default boundary. A central dialog must not span two anchors.
static inline int nvn_panel_sheet(nvn_panel_box b, float interior, float *near_edge) {
    if (!near_edge || !(interior > .5f && interior < 1) ||
        fabsf(b.left + 1) > .001f || fabsf(b.right - 1) > .001f) return 0;
    int side = b.bottom > 0 ? 1 : b.top < 0 ? -1 : 0;
    if (!side) return 0;
    float far = side > 0 ? b.top : -b.bottom, near = side > 0 ? b.bottom : -b.top;
    if (!(far >= interior && far <= 1.f + .01f && near > 0 &&
          near < .5f * interior && far - near > 1 - interior)) return 0;
    *near_edge = near;
    return side;
}

// Only a single, already translated sheet can own a small backplate.
// Never infer a side for a centered dialog or a copy of the whole surface.
static inline int nvn_panel_capture(unsigned w, unsigned h, unsigned cw, unsigned ch,
                                    float upper, float lower) {
    if (!w || !h || w >= cw || h >= ch || !(upper >= 0 && lower >= 0) ||
        (upper > 0) == (lower > 0)) return 0;
    float edge = upper + lower;
    if (!(edge < .5f && h * 2.0 <= ch * (1.0 - edge))) return 0;
    return upper > 0 ? -1 : 1;
}

// A fresh producer already covers the visible inset when the two bands
// absorb the padding. Allow at most two rows per side at the outer seam.
static inline int nvn_panel_first_view(unsigned h, unsigned h1, unsigned margin) {
    return h>=360 && h<=8192 && h1>h && margin && margin*6ull<=h &&
        h1-h<=2*margin+4 && ((h1-h)&1)==0;
}

// One current-frame path through a full-screen filter. A view may have
// another name but must reference the same storage and logical extent.
typedef struct {
    uint64_t name;
    uintptr_t pool;
    int64_t offset;
    uint32_t w,h;
} nvn_panel_image;
static inline int nvn_panel_input(nvn_panel_image p, uint64_t name, uintptr_t pool,
                                  int64_t offset, unsigned w, unsigned h) {
    return p.name && name && w && h && p.w==w && p.h==h &&
        (name==p.name || (pool && p.pool==pool && p.offset==offset));
}

// A scene may leave a pair of full-height guards on either side.
// Record repeated adjacent mirrored pairs only. They limit the useful
// width for a later circular opening, not the viewport of the 3D scene.
typedef struct {
    nvn_panel_image source;
    uint64_t draw;
    unsigned inset,pairs;
    int first;
} nvn_panel_sides;
static inline void nvn_panel_guard(nvn_panel_sides *s, nvn_panel_image plane, uint64_t draw,
                                   int x, int width) {
    if (!plane.name || !plane.w || plane.w>16384 || !plane.h ||
        width<=0 || (unsigned)width*3ULL>=plane.w || x<0 ||
        (x && x+ (int64_t)width!=plane.w)) return;
    int side=x?1:-1;
    if (s->source.name!=plane.name || s->source.w!=plane.w ||
        s->source.h!=plane.h || s->inset!=(unsigned)width) {
        *s=(nvn_panel_sides){plane,draw,(unsigned)width,0,side};
        return;
    }
    if (s->first==-side && s->draw+1==draw) {
        if (s->pairs<2) ++s->pairs;
        s->first=0;
    } else s->first=side;
    s->draw=draw;
}
static inline float nvn_panel_visible_fraction(nvn_panel_sides s,unsigned w,unsigned h) {
    if (s.pairs<2 || !s.source.w || !s.inset || 3ULL*s.inset>=s.source.w ||
        w!=s.source.w || h!=s.source.h) return 1.f;
    return (float)(w-2*s.inset)/w;
}

// Keep a single chain from a composed panel through same-aspect reductions
// and enlargements. The final pass can sample a view of the same storage.
static inline int nvn_panel_filter_link(nvn_panel_image root, nvn_panel_image last,
                                        nvn_panel_image source, nvn_panel_image dst) {
    if (!root.name || !source.name || !dst.name || dst.name==source.name ||
        dst.name==root.name || !dst.w || !dst.h || dst.w>root.w || dst.h>root.h ||
        (uint64_t)dst.w*root.h!=(uint64_t)dst.h*root.w) return 0;
    if (source.name==root.name) return source.w==root.w && source.h==root.h;
    return nvn_panel_input(last,source.name,source.pool,source.offset,source.w,source.h);
}

// Corner masks of an overscanned image use the image's horizontal bounds.
static inline unsigned nvn_panel_first_mask(nvn_panel_box b, unsigned sw, unsigned w,
                                             unsigned h, unsigned h1) {
    if (!w || sw<=w || sw>16384) return 0;
    nvn_panel_mask mask={0};
    b.left *= (float)w / sw;
    b.right *= (float)w / sw;
    return nvn_panel_mask_add(&mask,b,h) && nvn_panel_first_view(h,h1,mask.margin)
        ? mask.margin : 0;
}

// Extra visible rows outside the original picture, excluding the frame.
// Return two disjoint scissor bands, never intersecting a saved pixel.
static inline int nvn_panel_outside(unsigned h, unsigned h1, unsigned edge, int32_t dst[4]) {
    if (!dst || !h || h1<=h || h1>8192 || !edge || edge>=h/2 || ((h1-h)&1)) return 0;
    unsigned pad=(h1-h)/2;
    if (pad<=edge) return 0;
    dst[0]=edge;dst[1]=pad;dst[2]=h1-pad;dst[3]=h1-edge;
    return 1;
}

static inline float nvn_panel_copy_scale(uint32_t original, uint32_t inset, uint32_t extra) {
    return original && inset && inset < original && extra
        ? (1.0f + (float)extra / inset) / (1.0f + (float)extra / original) : 1.0f;
}
#endif
