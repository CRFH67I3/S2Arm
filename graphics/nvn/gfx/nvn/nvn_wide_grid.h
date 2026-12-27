// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// Geometric proof for a camera-centred grid with nested levels of detail.
// No shader names, target resolutions or frame history participate in the proof.
#ifndef S2A_NVN_WIDE_GRID_H
#define S2A_NVN_WIDE_GRID_H
#include <math.h>
#include <stdint.h>
#include <string.h>

typedef struct { float size, unused, x, z; } nvn_grid_level;
typedef struct { float sx, sy, x, y; } nvn_grid_tile;

static inline int nvn_grid_near(float x, float n) {
    return isfinite(x) && fabsf(x-n) < .001f;
}

// Three orthonormal view rows followed by their perspective transform.
// The homogeneous row must describe the same forward axis.
static inline int nvn_grid_eye(const float *m, uint32_t bytes, float *x, float *z) {
    if (!m || bytes < 28*sizeof(float)) return 0;
    for (int i=0; i<3; ++i) {
        const float *a=m+4*i;
        for (int j=0; j<=i; ++j) {
            const float *b=m+4*j;
            if (!nvn_grid_near(a[0]*b[0]+a[1]*b[1]+a[2]*b[2], i==j)) return 0;
        }
    }
    for (int i=0; i<4; ++i)
        if (!nvn_grid_near(m[24+i],-m[8+i])) return 0;
    for (int i=0; i<2; ++i) {
        const float *v=m+i*4, *p=v+12;
        float f=v[0]*p[0]+v[1]*p[1]+v[2]*p[2];
        if (!(fabsf(f)>.001f && isfinite(f))) return 0;
        for (int k=0;k<3;k++) if (!nvn_grid_near(p[k],v[k]*f)) return 0;
    }
    *x=-(m[0]*m[3]+m[4]*m[7]+m[8]*m[11]);
    *z=-(m[2]*m[3]+m[6]*m[7]+m[10]*m[11]);
    return isfinite(*x) && isfinite(*z);
}

static inline int nvn_grid_nested(nvn_grid_level a, nvn_grid_level b, float x, float z) {
    if (!(a.size>0 && isfinite(a.size) && isfinite(b.size)) || a.unused!=0 || b.unused!=0 ||
        fabsf(b.size-2*a.size)>.0001f*a.size) return 0;
    float midX=a.x+a.size*.5f, midZ=a.z+a.size*.5f;
    // The two levels can snap to a different cell. Both stay centred on the eye.
    return fabsf(midX-x)<.125f*a.size && fabsf(midZ-z)<.125f*a.size &&
           fabsf(b.x+b.size*.5f-midX)<.125f*a.size && fabsf(b.z+b.size*.5f-midZ)<.125f*a.size;
}

static inline int nvn_grid_patch(nvn_grid_tile t) {
    return t.sx>0 && t.sx<.5f && t.sy>0 && t.sy<.5f && t.x>=0 && t.y>=0 &&
           t.x+t.sx<=1.00001f && t.y+t.sy<=1.00001f;
}

static inline int nvn_grid_tile_valid(nvn_grid_tile t) {
    return t.sx==t.sy && nvn_grid_patch(t);
}

enum { NVN_GRID_MIN=8, NVN_GRID_MAX=96 };

// Check the first edge in local UV coordinates. The observed texel pitch
// must divide both the patch and its level into a whole number of cells.
static inline unsigned nvn_grid_cells(nvn_grid_tile t, const float uv[4]) {
    if (!nvn_grid_tile_valid(t)) return 0;
    for (int i=0;i<4;i++) if (!(uv[i]>=0 && uv[i]<=1)) return 0;
    float x=fabsf(uv[2]-uv[0]), y=fabsf(uv[3]-uv[1]);
    if ((x==0)==(y==0)) return 0;
    float pitch=x+y, local=1.f/pitch, level=local/t.sx;
    if (!(level>=NVN_GRID_MIN-.001f && level<=NVN_GRID_MAX+.001f && local>=2 &&
          nvn_grid_near(local,roundf(local)) && nvn_grid_near(level,roundf(level)))) return 0;
    unsigned n=(unsigned)roundf(level);
    return nvn_grid_near(t.x*n,roundf(t.x*n)) && nvn_grid_near(t.y*n,roundf(t.y*n)) ? n : 0;
}

// Project the four corner rays of one exposed band onto the XZ plane.
// A half-plane is safe only if it contains all four rays. When the view
// looks straight down into a band, there may be no such constraint.
typedef struct { float x,z; } nvn_grid_ray;
typedef struct { nvn_grid_ray planes[4]; unsigned count; } nvn_grid_cone;

static inline nvn_grid_cone nvn_grid_band(const float *m, int tall, int end, float extent) {
    nvn_grid_cone c={0};
    nvn_grid_ray d[4];
    float fx=m[0]*m[12]+m[1]*m[13]+m[2]*m[14];
    float fy=m[4]*m[16]+m[5]*m[17]+m[6]*m[18];
    if (!(fx>0 && fy>0 && extent>1)) return c;
    for (unsigned i=0;i<4;i++) {
        float edge=(i&1)?extent:1.f, across=(i&2)?1.f:-1.f;
        float a=(tall?across:(end?edge:-edge))/fx;
        float b=(tall?(end?-edge:edge):across)/fy;
        float x=a*m[0]+b*m[4]-m[8], z=a*m[2]+b*m[6]-m[10];
        float mag=fmaxf(fabsf(x),fabsf(z));
        if (!(mag>.0001f && isfinite(mag))) return (nvn_grid_cone){0};
        d[i]=(nvn_grid_ray){x/mag,z/mag};
    }
    for (int i=0;i<4;i++) {
        float x=-d[i].z, z=d[i].x, lo=0, hi=0;
        for (int j=0;j<4;j++) {
            float dot=x*d[j].x+z*d[j].z;
            if (dot<lo) lo=dot;
            if (dot>hi) hi=dot;
        }
        if (lo>=-.00001f && hi>.00001f) c.planes[c.count++]=(nvn_grid_ray){x,z};
        else if (hi<=.00001f && lo<-.00001f) c.planes[c.count++]=(nvn_grid_ray){-x,-z};
    }
    return c;
}

// Two runs per row at most. Each interval uses two vertices per column,
// two at the last edge and two degenerate indices to connect the strips.
static inline unsigned nvn_grid_capacity(unsigned n) {
    return n<NVN_GRID_MIN || n>NVN_GRID_MAX ? 0 : n*(2*n+8);
}
static inline unsigned nvn_grid_run(uint16_t *out,unsigned count,int x0,int x1,int y,int n) {
    if (x0>=x1) return count;
    unsigned k=y*(n+1)+x0;
    if (count) {
        out[count]=out[count-1]; ++count;
        out[count++]=(uint16_t)k;
    }
    for (int x=x0;x<=x1;x++,k++) {
        out[count++]=(uint16_t)k;
        out[count++]=(uint16_t)(k+n+1);
    }
    return count;
}

// Keep both sides of the cell containing a tangent. Two extra cells
// cover grid snapping and floating point rounding. The scissor limits
// writes to this band even where the two cones overlap.
static inline unsigned nvn_grid_strip(uint16_t *out,const nvn_grid_cone *c,
                                      int n,int ring,float ex,float ez) {
    if (!nvn_grid_capacity(n) || !isfinite(ex) || !isfinite(ez) ||
        ex<0 || ex>n || ez<0 || ez>n || c->count>4) return 0;
    unsigned count=0;
    int hole=(n+3)/4;
    for (int row=0;row<n;row++) {
        int left=0,right=n;
        for (unsigned i=0;i<c->count;i++) {
            float x=c->planes[i].x,z=c->planes[i].z;
            float a=z*(row-ez)+(z>0?z:0)+2.f*(fabsf(x)+fabsf(z));
            float lo=a-x*ex,hi=a+x*(n-ex);
            if (lo<0 && hi<0) { right=0; break; }
            if (lo<0 && x>0) {
                int start=(int)fminf(n,ex-a/x);
                if (start>left) left=start;
            } else if (hi<0 && x<0) {
                int end=(int)fmaxf(0,ex-a/x)+1;
                if (end<right) right=end;
            }
        }
        if (left>=right) continue;
        if (ring && row>=hole && row<n-hole) {
            count=nvn_grid_run(out,count,left,right<hole?right:hole,row,n);
            count=nvn_grid_run(out,count,left>n-hole?left:n-hole,right,row,n);
        } else count=nvn_grid_run(out,count,left,right,row,n);
    }
    return count;
}
#endif
