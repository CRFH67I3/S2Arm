// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
#include "nvn_wide_grid.h"
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
static int n, bad;
static void check(int probed, int line) {
    n++;
    if(!probed) {fprintf(stderr,"FAIL grid case line %d\n",line);bad++;}
}
#define T(x) check(!!(x),__LINE__)

static void grid_coverage(void) {
    float m[28]={1,0,0,-60, 0,1,0,-8, 0,0,1,32,
                 1,0,0,-60, 0,2,0,-16, 0,0,-1,0, 0,0,-1,-32};
    float x=0,z=0;
    T(nvn_grid_eye(m,sizeof m,&x,&z) && x==60 && z==-32);
    T(!nvn_grid_eye(m,sizeof m-4,&x,&z));
    m[0]=NAN; T(!nvn_grid_eye(m,sizeof m,&x,&z)); m[0]=1;
    m[5]=.75f; T(!nvn_grid_eye(m,sizeof m,&x,&z)); m[5]=1;
    m[17]=0; T(!nvn_grid_eye(m,sizeof m,&x,&z)); m[17]=2;
    m[27]=0; T(!nvn_grid_eye(m,sizeof m,&x,&z)); m[27]=-32;
    m[13]=1; T(!nvn_grid_eye(m,sizeof m,&x,&z)); m[13]=0;
    nvn_grid_level a={80,0,20,-72},b={160,0,-18,-114};
    T(nvn_grid_nested(a,b,60,-32));
    T(!nvn_grid_nested(a,b,0,-32));
    T(!nvn_grid_nested(b,a,60,-32));
    a.unused=1; T(!nvn_grid_nested(a,b,60,-32)); a.unused=0;
    a.size=0; T(!nvn_grid_nested(a,b,60,-32)); a.size=80;
    b.size=159; T(!nvn_grid_nested(a,b,60,-32)); b.size=160;
    b.x+=10; T(!nvn_grid_nested(a,b,60,-32)); b.x-=10;
    b.z=NAN; T(!nvn_grid_nested(a,b,60,-32));
    nvn_grid_tile tile={.25f,.25f,.25f,.5f};
    float uv[4]={0,.5f,0,.625f};
    T(nvn_grid_cells(tile,uv)==32);
    uv[2]=.125f; T(!nvn_grid_cells(tile,uv)); uv[2]=0;
    uv[3]=uv[1]; T(!nvn_grid_cells(tile,uv)); uv[3]=.625f;
    uv[3]=.61f; T(!nvn_grid_cells(tile,uv)); uv[3]=.625f;
    uv[0]=INFINITY; T(!nvn_grid_cells(tile,uv)); uv[0]=0;
    tile.x=.401f; T(!nvn_grid_cells(tile,uv)); tile.x=.25f;
    tile.sx=.2f; T(!nvn_grid_cells(tile,uv));tile.sx=.25f;
    tile.y=.8f; T(!nvn_grid_cells(tile,uv)); tile.y=.5f;
    tile.sx=-1; T(!nvn_grid_cells(tile,uv)); tile.sx=.25f;
    tile.sy=0; T(!nvn_grid_cells(tile,uv)); tile.sy=.25f;
}

// Decode the strip independently. Ignore degenerates but reject reversed,
// duplicate, non-adjacent or out-of-grid triangles.
static int check_grid_strip(int n,int ring,nvn_grid_cone cone,float ex,float ez,
                            uint8_t *cells,unsigned *submitted) {
    unsigned max=nvn_grid_capacity(n);
    uint16_t *idx=calloc(max+1,sizeof *idx);
    if (!idx) abort();
    idx[max]=UINT16_MAX;
    unsigned len=nvn_grid_strip(idx,&cone,n,ring,ex,ez);
    int ok=len<=max && !(len&1) && idx[max]==UINT16_MAX;
    memset(cells,0,n*n);
    for (unsigned i=2;i<len && ok;i++) {
        int a=idx[i-2],b=idx[i-1],c=idx[i];
        if (a==b || b==c || a==c) continue;
        int x=a%(n+1),y=a/(n+1),dx=b%(n+1)-x,dy=b/(n+1)-y;
        int fx=c%(n+1)-x,fy=c/(n+1)-y;
        if (dx*fy-fx*dy!=((i&1)?1:-1) || abs(dx)+abs(dy)>2 || abs(fx)+abs(fy)>2) { ok=0; break; }
        int u=x+(dx<0 || fx<0?-1:0),v=y+(dy<0 || fy<0?-1:0);
        if (u<0 || u>=n || v<0 || v>=n) { ok=0; break; }
        ++cells[v*n+u];
    }
    for (int i=0;i<n*n;i++) {
        int x=i%n,y=i/n,t=(n+3)/4;
        int hole=ring && x>=t && x<n-t && y>=t && y<n-t;
        if (cells[i] && (cells[i]!=2 || hole)) ok=0;
        if (!cone.count && !hole && cells[i]!=2) ok=0;
    }
    *submitted=len;
    free(idx);return ok;
}

static void grid_rays(void) {
    uint8_t cells[NVN_GRID_MAX*NVN_GRID_MAX];
    unsigned len=0;
    T(!nvn_grid_capacity(0) && !nvn_grid_capacity(NVN_GRID_MAX+1));
    nvn_grid_cone all={0};
    for (int n=NVN_GRID_MIN;n<=NVN_GRID_MAX;n++) {
        T(check_grid_strip(n,0,all,n*.5f,n*.5f,cells,&len));
        T(check_grid_strip(n,1,all,n*.5f,n*.5f,cells,&len));
    }
    // With no pitch, the top band faces -Z and the left band faces -X.
    float p[28]={1,0,0,0,0,1,0,0,0,0,1,0,1,0,0,0,0,2,0,0,0,0,0,0,0,0,-1,0};
    nvn_grid_cone band=nvn_grid_band(p,1,0,1.2f);
    T(band.count>=2 && check_grid_strip(48,0,band,24,24,cells,&len));
    T(cells[3*48+24]==2 && !cells[44*48+24] && len<nvn_grid_capacity(48)/2);
    band=nvn_grid_band(p,0,0,1.2f);
    T(check_grid_strip(48,0,band,24,24,cells,&len) && cells[6*48+4] && !cells[6*48+44]);
    uint16_t out[512];
    T(!nvn_grid_strip(out,&band,8,0,NAN,2));
    T(!nvn_grid_strip(out,&band,8,0,2,-1));
    T(!nvn_grid_strip(out,&band,8,0,2,9));
    T(!nvn_grid_band(p,0,0,1).count);
    p[12]=0; T(!nvn_grid_band(p,1,1,1.5f).count);
    for (int j=0;j<37;j++) {
        float yaw=j*.73f,pitch=(j%11-5)*.31f;
        float a=cosf(yaw),b=sinf(yaw),c=cosf(pitch),d=sinf(pitch);
        float v[28]={a,0,b,0,b*d,c,-a*d,0,-b*c,d,a*c,0};
        float fx=.6f+.33f*(j%7),fy=1.f+.21f*(j%9);
        for (int i=0;i<3;i++) {v[12+i]=fx*v[i]; v[16+i]=fy*v[i+4];}
        for (int tall=0;tall<2;tall++) for (int end=0;end<2;end++) {
            int n=32+j%5*9;
            float ex=n*(.44f+.02f*(j%6)),ez=n*(.45f+.022f*(j%5));
            band=nvn_grid_band(v,tall,end,1.3f);
            T(check_grid_strip(n,0,band,ex,ez,cells,&len));
            int missing=0,inside=0;
            for (int u=-8;u<=8;u++) for (int h=0;h<=5;h++) for (int t=1;t<=21;t++) {
                float e=1.f+.06f*h, x=tall?u/8.f:(end?e:-e), y=tall?(end?-e:e):u/8.f;
                int k=(int)floorf(ex+t*(a*x/fx+b*d*y/fy+b*c));
                int l=(int)floorf(ez+t*(b*x/fx-a*d*y/fy-a*c));
                if (k<0 || l<0 || k>=n || l>=n) continue;
                ++inside;
                if (!cells[l*n+k]) ++missing;
            }
            T(inside && !missing);
        }
    }
}

int main(void) {
    grid_coverage();
    grid_rays();
    printf("grid: %d checks, %d failures\n",n,bad);
    return bad != 0;
}
