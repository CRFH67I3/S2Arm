// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
#include "nvn_panel_math.h"
#include "nvn_refl.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
static int n, bad;
static void check(int probed, int line) {
    n++;
    if(!probed) {fprintf(stderr,"FAIL panel case line %d\n",line);bad++;}
}
#define T(x) check(!!(x),__LINE__)
static int close_to(float a,float b) { return fabsf(a-b) < .00002f; }
static int quad(float x0,float y0,float x1,float y1,nvn_panel_box *rect) {
    float a[12]={x0,y1,x0,y0,x1,y0, x0,y1,x1,y0,x1,y1};
    return nvn_panel_quad(a,6,rect);
}
// The first sample reads an enlarged image, while two later bindings
// are narrow alpha masks. Reusing a table must not move those masks.
static void mixed_layers(void) {
    float u[24][4] = {{0}}, d[24][4];
    u[1][2] = -.125f; u[1][3] = .0625f;
    for (int i=0;i<24;++i) for (int j=0;j<4;++j) d[i][j] = .25f;
    nvn_uvx_store(d,u,2,9);
    T(!memcmp(d,u,2*sizeof u[0]));
    T(d[3][2]==0 && d[3][3]==0 && d[5][2]==0 && d[5][3]==0);
    T(!memcmp(d,u,9*sizeof u[0]));
    T(d[9][0]==.25f);
    u[2][0] = .25f; u[16][1] = .5f;
    nvn_uvx_store(d,u,17,20);
    T(!memcmp(d,u,20*sizeof u[0]));
    T(d[20][2]==.25f);
    nvn_uvx_store(d,u,17,17);
    T(d[16][1]==.5f);
    nvn_uvx_store(d,u,2,20);
    T(d[2][0]==0 && d[16][1]==0 && d[1][3]==.0625f);
}

// Vary logical resolution independently from the physical aspect. No page
// dimensions or projection constants from a title are needed by these cases.
static void shapes(void) {
    mixed_layers();
    const unsigned scale[][2]={{640,360},{960,540},{1280,720},{1600,900},
        {1920,1080},{2560,1440},{3840,2160}};
    const unsigned screens[][2]={{4,3},{3,2},{16,10},{193,126},{16,9},{21,9}};
    for (unsigned i=0;i<sizeof scale/sizeof scale[0];++i) {
        unsigned w=scale[i][0], h=scale[i][1], sw=5*w/4, m=h/12;
        float edge=1-2.f*m/h;
        for (unsigned j=0;j<sizeof screens/sizeof screens[0];++j) {
            unsigned ow=screens[j][0], oh=screens[j][1];
            unsigned h1=ow*9>=oh*16 ? h : 2*((w*oh+ow)/(2*ow));
            int tall=ow*9<oh*16;
            nvn_panel_box cover={-1.1f,-1.5f,1.1f,1.5f};
            T(nvn_panel_sheet_covers(cover,sw,w,h,h1,m)==tall);
            cover.bottom=-.95f;
            T(!nvn_panel_sheet_covers(cover,sw,w,h,h1,m));
            cover=(nvn_panel_box){-.79f,-1.5f,1.4f,1.5f};
            T(!nvn_panel_sheet_covers(cover,sw,w,h,h1,m));
            T(nvn_panel_full_source(w,h,w,h1,h,h1)==tall);
            T(!nvn_panel_full_source(w,h,w,h1+2,h,h1));
            T(!nvn_panel_full_source(w,h,w-1,h1,h,h1));
            T(nvn_panel_inner_strip((nvn_panel_box){-1,edge-.1f,1,edge},edge,h)==m);
            T(!nvn_panel_inner_strip((nvn_panel_box){-1,edge-.1f,1,edge},edge,h+1));
            // Mask matching must not depend on the starting corner.
            nvn_panel_mask mask={0};
            const nvn_panel_box ring[]={{-1,.3f,.4f,edge},{.4f,-.3f,1,edge},
                {-.4f,-edge,1,-.3f},{-1,-edge,-.4f,.3f}};
            for (int k=0;k<4;k++)
                T(nvn_panel_mask_add(&mask,ring[(i+k)%4],h)==m);
            T(nvn_panel_mask_closed(mask,h,h-2*m));
            T(!nvn_panel_mask_closed(mask,h,h-2*m+1));
            T(!nvn_panel_mask_closed(mask,h,h));
            T(!nvn_panel_mask_closed(mask,h,0));
            float ratio=nvn_panel_copy_scale(h,h-2*m,h1-h);
            T(close_to(ratio*(h-2*m)*h1,h*(h1-2*m)) ||
                fabs((double)ratio*(h-2*m)*h1/(h*(double)(h1-2*m))-1)<2.e-6);
        }
    }
}
static void check_aperture(void) {
    nvn_panel_aperture cap;
    const float y=912.f/1080;
    nvn_panel_box l={-1,-y,-.5f,y},r={.5f,-y,1,y};
    T(nvn_panel_aperture_fit(l,r,1920,1080,1252,320,608,&cap));
    T(cap.inner==912 && cap.margin==84 && cap.uv==2);
    // The center ray stays fixed. Both signs meet the old inner edge
    // exactly, including when the visible side is stored at another scale.
    T(close_to(y*cap.horizontal*1080/1920,1));
    T(close_to(.5f*cap.vertical*1920/1080,y));
    T(nvn_panel_aperture_fit(l,r,1920,1080,1440,480,912,&cap));
    T(!nvn_panel_aperture_fit((nvn_panel_box){0},r,1920,1080,1252,320,608,&cap));
    T(!nvn_panel_aperture_fit(l,(nvn_panel_box){0},1920,1080,1252,320,608,&cap));
    T(!nvn_panel_aperture_fit(l,l,1920,1080,1252,320,608,&cap));
    T(!nvn_panel_aperture_fit(l,r,1920,1080,1080,320,608,&cap));
    T(!nvn_panel_aperture_fit(l,r,1920,1080,936,320,608,&cap));
    T(!nvn_panel_aperture_fit(l,r,1920,1080,1251,320,608,&cap));
    T(!nvn_panel_aperture_fit(l,r,1920,1080,2180,320,608,&cap));
    T(!nvn_panel_aperture_fit(l,r,1920,1080,1252,321,608,&cap));
    T(!nvn_panel_aperture_fit(l,r,1920,1080,1252,320,606,&cap));
    T(!nvn_panel_aperture_fit(l,r,1920,1080,1252,0,608,&cap));
    T(!nvn_panel_aperture_fit(l,r,1920,1080,1252,320,0,&cap));
    T(!nvn_panel_aperture_fit(l,r,1920,1080,1252,320,608,NULL));
    T(!nvn_panel_aperture_fit(l,r,UINT32_MAX,1080,1252,320,608,&cap));
    T(!nvn_panel_aperture_fit(l,r,1920,1080,UINT32_MAX,320,608,&cap));
    nvn_panel_box offset=r;
    offset.left=.49f;T(!nvn_panel_aperture_fit(l,offset,1920,1080,1252,320,608,&cap));
    offset=r;offset.top=NAN;T(!nvn_panel_aperture_fit(l,offset,1920,1080,1252,320,608,&cap));
    offset=r;offset.bottom+=.005f;T(!nvn_panel_aperture_fit(l,offset,1920,1080,1252,320,608,&cap));
    nvn_panel_box a={-1,-.8f,-.45f,.8f},b={.45f,-.8f,1,.8f};
    T(nvn_panel_aperture_fit(a,b,1280,720,960,352,576,&cap));
    T(cap.inner==576 && cap.margin==72 && close_to(cap.uv,1.f/.45f));
    T(close_to(.8f*cap.horizontal*720/1280,1.f));
    T(close_to(.45f*cap.vertical*1280/720,.8f));
    a.right=-.25f;b.left=.25f;
    T(!nvn_panel_aperture_fit(a,b,1280,720,960,480,576,&cap));
    float m[28]={1.125f,0,0,0, 0,1.5f,0,0, 0,0,-1,-.5f, 0,0,-1,0,
                 1,0,0,8, 0,1,0,0, 0,0,1,-9};
    float q[28];
    T(nvn_panel_aperture_basis(m,sizeof m,1280,960));
    T(!nvn_panel_aperture_basis(m,sizeof m-1,1280,960));
    T(!nvn_panel_aperture_basis(m,sizeof m,1280,720));
    T(!nvn_panel_aperture_basis(NULL,sizeof m,1280,960));
    for(int turn=-1;turn<=1;turn+=2) {
        memcpy(q,m,sizeof q);
        T(nvn_panel_aperture_turn(m,q,turn,cap));
        T(close_to(q[17],turn*cap.horizontal) && close_to(q[20],-turn*cap.vertical));
        T(q[16]==0 && q[21]==0 && q[19]==0 && close_to(q[23],-turn*cap.vertical*8));
        T(!memcmp(m,q,16*sizeof(float)) && !memcmp(m+24,q+24,4*sizeof(float)));
        T(q[16]*q[21]-q[17]*q[20]>0 && m[19]==8 && m[21]==1);
    }
    T(!nvn_panel_aperture_turn(m,m,1,cap));
    T(!nvn_panel_aperture_turn(m,q,0,cap));
    m[17]=.2f; T(!nvn_panel_aperture_basis(m,sizeof m,1280,960));
    m[17]=0;m[23]=1; T(!nvn_panel_aperture_basis(m,sizeof m,1280,960));
    m[23]=0;m[19]=7; T(!nvn_panel_aperture_basis(m,sizeof m,1280,960));
    m[19]=8;m[22]=INFINITY; T(!nvn_panel_aperture_basis(m,sizeof m,1280,960));
    T(!nvn_panel_aperture_turn(m,q,1,cap));
}


static void test_panel_composites(void) {
    // A small blur can make several ping-pong passes before returning to
    // the original plane. The last texture view has a different name.
    nvn_panel_image screen={1,4,0,1600,900}, half={2,8,0,800,450};
    nvn_panel_image a={3,9,0,320,180}, b={4,9,90000,320,180};
    nvn_panel_image tiny={5,10,0,160,90}, empty={0};
    T(nvn_panel_filter_link(screen,empty,screen,half));
    T(nvn_panel_filter_link(screen,half,half,a));
    T(nvn_panel_filter_link(screen,a,a,b));
    T(nvn_panel_filter_link(screen,b,b,a));
    T(nvn_panel_filter_link(screen,a,a,tiny));
    T(nvn_panel_filter_link(screen,tiny,tiny,half));
    nvn_panel_image view=a;
    view.name=6;
    T(nvn_panel_filter_link(screen,a,view,half));
    T(!nvn_panel_filter_link(screen,b,view,half));
    T(!nvn_panel_filter_link(screen,empty,view,half));
    T(!nvn_panel_filter_link(screen,empty,empty,half));
    T(!nvn_panel_filter_link(screen,half,half,half));
    T(!nvn_panel_filter_link(screen,half,half,screen));
    view.h++;
    T(!nvn_panel_filter_link(screen,a,view,half));
    T(!nvn_panel_filter_link(screen,a,a,view));
    view.w=3200; view.h=1800;
    T(!nvn_panel_filter_link(screen,a,a,view));

    // Four strips frame a scrolling area. Top and bottom travel across
    // the entire width. Only one end and its neighbouring side are visible.
    for (int sign=-1;sign<=1;sign+=2) {
        float x=sign*1.5f, y=0, dx=.125f, dy=.2f;
        nvn_panel_box up={x-2,.8f,x+2-dx,1};
        nvn_panel_box low={x-2+dx,-1,x+2,-.8f};
        nvn_panel_box side=sign<0 ? (nvn_panel_box){x+2-dx,-1+dy,x+2,1}
                                  : (nvn_panel_box){x-2,-1,x-2+dx,1-dy};
        T(nvn_panel_frame_piece(up,x,y,1600,1000));
        T(nvn_panel_frame_piece(low,x,y,1600,1000));
        T(nvn_panel_frame_piece(side,x,y,1600,1000));
        T(!nvn_panel_frame_piece(side,x,y,1600,900));
        T(!nvn_panel_frame_piece(side,x,.05f,1600,1000));
        T(!nvn_panel_frame_piece(low,x+.005f,y,1600,1000));
        T(!nvn_panel_frame_piece(up,x,NAN,1600,1000));
        side.right+=.001f;
        T(!nvn_panel_frame_piece(side,x,y,1600,1000));
    }
    T(nvn_panel_frame_piece((nvn_panel_box){-2,.8f,1.875f,1},0,0,800,500));
    T(!nvn_panel_frame_piece((nvn_panel_box){-1,-1,1,1},0,0,1600,1000));
    T(!nvn_panel_frame_piece((nvn_panel_box){-1,.8f,1,1},0,0,1600,1000));
    T(!nvn_panel_frame_piece((nvn_panel_box){-2,.8f,1.875f,1},0,0,0,500));
    T(!nvn_panel_frame_piece((nvn_panel_box){-2,.7f,1.875f,.9f},0,0,800,500));
}

static void test_wide_subresources(void) {
    T(nvn_panel_fringe(-1,-.6f,720,832)==-56);
    T(nvn_panel_fringe(.55f,1.10f,720,832)==20);
    T(nvn_panel_fringe(-1.10f,-.55f,720,832)==-20);
    T(!nvn_panel_fringe(-1,-.95f,720,832));
    T(!nvn_panel_fringe(-1,-.6f,720,720));
    T(!nvn_panel_fringe(-1,-.6f,720,831));
    T(!nvn_panel_fringe(-.9f,.9f,720,832));
    T(!nvn_panel_fringe(-1.04f,-.6f,720,832));
    T(!nvn_panel_fringe(-2,-.6f,720,832));
    T(!nvn_panel_fringe(NAN,-.6f,720,832));
    float left=0,right=0;
    T(nvn_panel_cell_envelope((nvn_panel_box){-.25f,-.5f,.25f,.5f},1280,1600,&left,&right));
    T(close_to(left,-1.25f) && close_to(right,1.25f));
    T(nvn_panel_cell_envelope((nvn_panel_box){-.35f,-.5f,.15f,.5f},1280,1600,&left,&right));
    T(close_to(left,-.85f) && close_to(right,1.15f));
    T(!nvn_panel_cell_envelope((nvn_panel_box){0,-.5f,.25f,.5f},1280,1280,&left,&right));
    T(!nvn_panel_cell_envelope((nvn_panel_box){0,-.5f,NAN,.5f},1280,1600,&left,&right));
    T(!nvn_panel_cell_envelope((nvn_panel_box){0,-.5f,.0001f,.5f},1280,1600,&left,&right));
    T(!nvn_panel_cell_envelope((nvn_panel_box){0,-.5f,-.25f,.5f},1280,1600,&left,&right));
    unsigned ramp=0;
    T(nvn_panel_backing_span(1280,1440,1600,1,&ramp)==120 && ramp==80);
    T(nvn_panel_backing_span(1280,1440,1600,1280.f/1440,&ramp)==160 && ramp==159);
    T(nvn_panel_backing_span(1280,1440,1600,1.25f,&ramp)==0);
    T(nvn_panel_backing_span(1280,1440,1600,.6f,&ramp)==0);
    T(nvn_panel_backing_span(1280,1440,1440,1,&ramp)==0);
    T(nvn_panel_backing_span(1280,1440,1600,NAN,&ramp)==0);
    T(nvn_panel_backing_span(1280,1440,1600,INFINITY,&ramp)==0);
    T(nvn_panel_backing_span(1280,1440,1600,1,NULL)==0);
    T(nvn_panel_backing_size(1920,1080,320,180));
    T(nvn_panel_backing_size(1600,900,800,450));
    T(nvn_panel_backing_size(1280,720,320,180));
    T(!nvn_panel_backing_size(1600,900,801,450));
    T(!nvn_panel_backing_size(1600,900,1600,900));
    T(!nvn_panel_backing_size(1600,900,320,320));
    T(!nvn_panel_backing_size(1600,900,320,181));
    T(!nvn_panel_backing_size(1600,900,-16,-9));
    T(!nvn_panel_backing_size(0,0,0,0));
    nvn_panel_border edge={.target=99,.draw=88};
    T(!nvn_panel_border_next(&edge,98,89,37,0,.04f));
    T(!nvn_panel_border_next(&edge,99,90,37,0,.04f));
    T(nvn_panel_border_next(&edge,99,89,37,0,.04f));
    T(!nvn_panel_border_next(&edge,99,90,38,0,.04f));
    T(!nvn_panel_border_next(&edge,99,90,37,1,.04f));
    T(!nvn_panel_border_next(&edge,99,90,37,0,NAN));
    T(nvn_panel_border_next(&edge,99,90,37,0,.04f));
    T(nvn_panel_border_next(&edge,99,91,37,0,.04f));
    T(nvn_panel_border_next(&edge,99,92,37,0,.04f));
    T(!nvn_panel_border_next(&edge,99,93,37,0,.04f));
    nvn_panel_sides sides={0};
    nvn_panel_image scene={11,2,3,1280,720};
    nvn_panel_guard(&sides,scene,11,0,160);
    nvn_panel_guard(&sides,scene,12,1120,160);
    T(nvn_panel_visible_fraction(sides,1280,720)==1); // one pair is insufficient
    nvn_panel_guard(&sides,scene,35,1120,160);
    nvn_panel_guard(&sides,scene,36,0,160);
    T(nvn_panel_visible_fraction(sides,1280,720)==.75f);
    T(nvn_panel_visible_fraction(sides,1920,1080)==1);
    scene.name=12;
    nvn_panel_guard(&sides,scene,41,0,160);
    nvn_panel_guard(&sides,scene,44,1120,160);
    T(nvn_panel_visible_fraction(sides,1280,720)==1);
    nvn_panel_guard(&sides,scene,47,1120,160);
    nvn_panel_guard(&sides,scene,48,1120,160);
    nvn_panel_guard(&sides,scene,49,1130,150);
    T(nvn_panel_visible_fraction(sides,1280,720)==1);
    nvn_panel_guard(&sides,scene,50,0,640); // split views cannot be guards
    T(!sides.pairs);
    float x=-1;
    int clip=34;
    T(nvn_wide_mip_center(4,304,23,0,19,34,19,&x,&clip,0,19));
    T(x==2 && clip==2);
    clip=36;
    T(nvn_wide_mip_center(4,304,23,0,19,34,19,&x,&clip,2,8));
    T(x==2 && clip==4);
    T(nvn_wide_mip_center(4,272,20,0,17,30,17,&x,NULL,0,0));
    T(x==1.5f);
    T(nvn_wide_mip_center(1,720,417,0,360,57,360,&x,NULL,0,0));
    T(x==28.5f);
    T(!nvn_wide_mip_center(0,304,23,0,19,34,19,&x,NULL,0,0));
    T(!nvn_wide_mip_center(4,304,23,1,19,34,19,&x,NULL,0,0));
    T(!nvn_wide_mip_center(4,304,23,0,19,34,18,&x,NULL,0,0));
    T(!nvn_wide_mip_center(4,304,23,0,19,0,19,&x,NULL,0,0));
    T(!nvn_wide_mip_center(4,304,23,0,19,NAN,19,&x,NULL,0,0));
    T(!nvn_wide_mip_center(4,304,22,0,19,34,19,&x,NULL,0,0));
    T(!nvn_wide_mip_center(4,304,23,0,19,34,19,&x,&clip,0,19));
    T(x==28.5f && clip==4);
    T(nvn_panel_read_inset(854,480,1044,480,0,0,854,480)==95);
    T(nvn_panel_read_inset(1280,720,1600,720,0,0,1280,720)==160);
    T(nvn_panel_read_inset(1280,720,1280,852,0,0,1280,720)==66);
    T(nvn_panel_read_inset(1280,720,1280,852,5,4,80,50)==66);
    T(!nvn_panel_read_inset(1280,720,1600,720,1,0,1279,720));
    T(!nvn_panel_read_inset(1280,720,1600,720,0,0,1280,710));
    T(!nvn_panel_read_inset(1280,720,1280,720,0,0,1280,720));
    T(!nvn_panel_read_inset(1280,720,1281,720,0,0,1280,720));
    T(!nvn_panel_read_inset(1280,720,1600,768,0,0,1280,720));
    T(!nvn_panel_read_inset(720,720,1280,720,0,0,720,720));
    T(!nvn_panel_read_inset(1280,720,1280,852,1275,3,44,64));
    T(!nvn_panel_read_inset(0,0,1280,852,0,0,0,0));
    T(nvn_panel_edge_span((nvn_panel_box){-1,.6f,-.72f,1})==-1);
    T(nvn_panel_edge_span((nvn_panel_box){.71f,-1,1,-.86f})==1);
    T(nvn_panel_edge_span((nvn_panel_box){-.72f,.88f,.66f,1})==2);
    T(!nvn_panel_edge_span((nvn_panel_box){-1,-1,1,1}));
    T(!nvn_panel_edge_span((nvn_panel_box){-.5f,-.98f,.5f,-.82f}));
    T(!nvn_panel_edge_span((nvn_panel_box){.45f,.1f,.67f,.4f}));
    T(!nvn_panel_edge_span((nvn_panel_box){NAN,.7f,.67f,1}));
}

static void extent_vectors(void) {
    float a[20] = {1280,720,1.f/1280,1.f/720}, b[20] = {1280,834,1.f/1280,1.f/834};
    T(nvn_panel_extent_only(a,b,sizeof a,1080,1252,0));
    T(!nvn_panel_extent_only(a,b,15,1080,1252,0));
    T(!nvn_panel_extent_only(NULL,b,sizeof a,1080,1252,0));
    T(!nvn_panel_extent_only(a,NULL,sizeof a,1080,1252,0));
    T(!nvn_panel_extent_only(a,b,sizeof a,1080,1080,0));
    T(!nvn_panel_extent_only(a,b,sizeof a,1080,1440,0));
    T(!nvn_panel_extent_only(b,a,sizeof a,1080,1252,0));
    b[19] = 2;
    T(!nvn_panel_extent_only(a,b,sizeof a,1080,1252,0));
    b[19] = 0; b[3] = a[3];
    T(!nvn_panel_extent_only(a,b,sizeof a,1080,1252,0));
    b[3] = NAN;
    T(!nvn_panel_extent_only(a,b,sizeof a,1080,1252,0));
    float c[4] = {1.f/960,1.f/540,960,540}, d[4] = {1.f/960,1.f/630,960,630};
    T(nvn_panel_extent_only(c,d,16,720,840,0));
    c[0] = INFINITY;
    T(!nvn_panel_extent_only(c,d,16,720,840,0));
    // The same check must use the enlarged axis, even at a different
    // resolution. Here the target is 1920 -> 2346, the binding is 320 -> 391.
    float x[8]={320,180,1.f/320,1.f/180}, y[8]={391,180,1.f/391,1.f/180};
    T(nvn_panel_extent_only(x,y,sizeof x,1920,2346,1));
    T(!nvn_panel_extent_only(x,y,sizeof x,1920,2346,0));
    T(!nvn_panel_extent_only(x,y,sizeof x,1920,2200,1));
    T(!nvn_panel_extent_only(x,y,15,1920,2346,1));
    y[7]=1;
    T(!nvn_panel_extent_only(x,y,sizeof x,1920,2346,1));
    y[7]=0; y[2]=x[2];
    T(!nvn_panel_extent_only(x,y,sizeof x,1920,2346,1));
    y[2]=1.f/391; y[1]=200; y[3]=1.f/200;
    T(!nvn_panel_extent_only(x,y,sizeof x,1920,2346,1));
    float u[4]={1.f/1280,1.f/720,1280,720}, v[4]={1.f/1564,1.f/720,1564,720};
    T(nvn_panel_extent_only(u,v,sizeof u,1920,2346,1));
    v[2]=NAN;
    T(!nvn_panel_extent_only(u,v,sizeof u,1920,2346,1));
}

static void clipped_layers(void) {
    // A full layer can move in either direction. The clipped edge is
    // rounded independently on the two sides of a sub-pixel transition.
    for (int scale=1; scale<=4; scale++) {
        int w=640*scale, h=360*scale;
        for (int x=1; x<w; x+=19) {
            float a=2.f*(x+.5f)/w;
            nvn_panel_box right={a-1,-1,a+1,1}, left={-a-1,-1,1-a,1};
            T(nvn_panel_slide(right,w,x,w-x));
            T(nvn_panel_slide(left,w,0,w-x));
            T(!nvn_panel_slide(right,w,x+2,w-x-2));
            T(!nvn_panel_slide(left,w,0,w-x-2));
            right.top=.95f;
            T(!nvn_panel_slide(right,w,x,w-x));
        }
        nvn_panel_inset prev={73,122,480*scale,204*scale,144*scale,136*scale};
        nvn_panel_box b={.55f,-.8f,.9f,-.2f};
        // x=496..608 and y=216..324 inside the same small scissor.
        T(nvn_panel_inset_plane(prev,b,w,h,112*scale,108*scale));
        T(!nvn_panel_inset_plane(prev,b,w,h,112*scale,128*scale));
        T(!nvn_panel_inset_plane(prev,b,w,h,0,108*scale));
        T(!nvn_panel_inset_plane(prev,b,w,h,32*scale,108*scale));
        nvn_panel_inset next=prev;
        next.draw++;
        T(nvn_panel_inset_matches(prev,next));
        T(!nvn_panel_inset_matches(next,next));
        ++next.draw;
        T(!nvn_panel_inset_matches(prev,next));
        ++prev.draw;
        T(nvn_panel_inset_matches(prev,next));
        ++next.target; T(!nvn_panel_inset_matches(prev,next)); --next.target;
        ++next.x; T(!nvn_panel_inset_matches(prev,next)); --next.x;
        ++next.y; T(!nvn_panel_inset_matches(prev,next)); --next.y;
        ++next.w; T(!nvn_panel_inset_matches(prev,next)); --next.w;
        ++next.h; T(!nvn_panel_inset_matches(prev,next));
        next=prev; next.x=-1;
        T(!nvn_panel_inset_plane(next,b,w,h,112*scale,108*scale));
        next=prev; next.y=0;
        T(!nvn_panel_inset_plane(next,b,w,h,112*scale,108*scale));
        next=prev; next.h=h;
        T(!nvn_panel_inset_plane(next,b,w,h,112*scale,108*scale));
        next=prev; next.w=w;
        T(!nvn_panel_inset_plane(next,b,w,h,112*scale,108*scale));
        next=prev; next.target=0;
        T(!nvn_panel_inset_plane(next,b,w,h,112*scale,108*scale));
        b.right=NAN;
        T(!nvn_panel_inset_plane(prev,b,w,h,112*scale,108*scale));
    }
    nvn_panel_box full={-1,-1,1,1};
    T(!nvn_panel_slide(full,0,0,1));
    T(!nvn_panel_slide(full,640,-1,639));
    T(!nvn_panel_slide(full,640,0,640));
    T(!nvn_panel_slide(full,640,0,0));
    T(!nvn_panel_slide(full,640,1,638));
    T(!nvn_panel_slide(full,640,INT32_MAX,12));
    T(!nvn_panel_slide((nvn_panel_box){NAN,-1,1,1},640,1,639));
    T(!nvn_panel_inset_matches((nvn_panel_inset){.target=2,.draw=UINT64_MAX},
                               (nvn_panel_inset){.target=2,.draw=0}));
}

int main(void) {
    clipped_layers();
    extent_vectors();
    test_wide_subresources();
    test_panel_composites();
    check_aperture();
    shapes();
    nvn_panel_box b;
    unsigned m=0;
    for (int s=1;s<=4;++s) {
        uint32_t h=s*360, w=s*640, sw=768*s, edge=24*s, expand=48*s;
        float k=(float)sw/w, inset=1-2.f*edge/h;
        T(!nvn_panel_source_size(w,h));T(nvn_panel_source_size(sw,h));
        T(!nvn_panel_source_size(2*sw,h));T(!nvn_panel_source_size(h,h));
        T(quad(-k,-1,k,1,&b));T(nvn_panel_matches_view(b,sw,w));
        T(!nvn_panel_matches_view(b,sw+20,w));
        T(!nvn_panel_margin(b,h,&m));
        T(quad(-1,inset,1,1,&b));T(nvn_panel_margin(b,h,&m)==1 && m==edge);
        T(quad(-1,-1,1,-inset,&b));T(nvn_panel_margin(b,h,&m)==-1 && m==edge);
        T(quad(-1,-1,1,1,&b));T(!nvn_panel_margin(b,h,&m));
        T(quad(-1,inset,.96f,1,&b));T(!nvn_panel_margin(b,h,&m));
        T(quad(-1,.12f,1,1,&b));T(!nvn_panel_margin(b,h,&m));
        T(!quad(-1,1,1,1,&b));T(!quad(-1,1,NAN,1,&b));
        float ortho[]={2.f/sw,0,0,0,0,2.f/h,0,0,0,0,-.2f,-1,0,0,0,1};
        T(nvn_panel_ortho(ortho,sizeof ortho,sw,h));
        T(!nvn_panel_ortho(ortho,sizeof ortho-1,sw,h));
        T(!nvn_panel_ortho(ortho,sizeof ortho,sw+1,h));
        ortho[1]=.1f;T(!nvn_panel_ortho(ortho,sizeof ortho,sw,h));
        ortho[1]=0;ortho[15]=-1;T(!nvn_panel_ortho(ortho,sizeof ortho,sw,h));
        ortho[15]=1;ortho[5]=INFINITY;T(!nvn_panel_ortho(ortho,sizeof ortho,sw,h));
        float crop=nvn_panel_copy_scale(h,h-2*edge,expand);
        T(close_to(inset*crop,1-2.f*edge/(h+expand)));
        T(nvn_panel_copy_scale(h,h,expand)==1);T(nvn_panel_copy_scale(h,0,expand)==1);
        T(nvn_panel_copy_scale(h,h-edge,0)==1);T(nvn_panel_copy_scale(h,h+1,expand)==1);
    }
    nvn_panel_box row={-.4f,-2,.4f,1.5f};
    T(!nvn_panel_row_covers(row,.8f,1.25f));
    T(!nvn_panel_extend_row(&row,(nvn_panel_box){.5f,-2,1.3f,1.5f})); // gap
    T(!nvn_panel_extend_row(&row,(nvn_panel_box){.4f,-1,1.2f,1.5f})); // other height
    T(nvn_panel_extend_row(&row,(nvn_panel_box){.4f,-2,1.2f,1.5f}));
    T(!nvn_panel_row_covers(row,.8f,1.25f)); // missing left edge
    T(nvn_panel_extend_row(&row,(nvn_panel_box){-1.2f,-2,-.4f,1.5f}));
    T(nvn_panel_row_covers(row,.8f,1.25f));
    T(!nvn_panel_row_covers(row,.8f,1.51f)); // insufficient overscan
    T(!nvn_panel_row_covers(row,1.21f,1.25f));
    T(!nvn_panel_row_covers(row,.6f,NAN));
    T(!nvn_panel_extend_row(&row,(nvn_panel_box){1.2f,-2,NAN,1.5f}));
    for (int i = -1; i <= 1; i+=2) for (int j = -1; j <= 1; j+=2) {
        T(nvn_panel_edge_item(.76f*i,.7f*j,1));
        T(nvn_panel_edge_item(i,j,1));
        T(!nvn_panel_edge_item(.76f*i,.7f*j,0));
        T(!nvn_panel_edge_item(.49f*i,.7f*j,1));
        T(!nvn_panel_edge_item(.73f*i,.49f*j,1));
        T(!nvn_panel_edge_item(.7f*i,1.1f*j,1));
    }
    T(!nvn_panel_edge_item(NAN,1,1));T(!nvn_panel_edge_item(0,0,1));
    // A deep zoom may show a single oversized rectangle in multiple layers.
    // Doubling the same area never proves a wider or taller union.
    nvn_panel_box area = {-.95f,-2.7f,1.6f,1.045f};
    T(nvn_panel_same_sheet(area,area));
    T(!nvn_panel_same_sheet(area,(nvn_panel_box){-.94f,-2.7f,1.6f,1.045f}));
    T(!nvn_panel_same_sheet(area,(nvn_panel_box){-.95f,-2.7f,1.6f,NAN}));
    T(nvn_panel_sheet_covers(area,1600,1280,720,840,52));
    T(!nvn_panel_sheet_covers(area,1600,1280,720,900,52));
    T(!nvn_panel_sheet_covers(area,1600,1280,720,840,0));
    T(!nvn_panel_sheet_covers(area,1600,1280,720,840,375));
    T(!nvn_panel_sheet_covers(area,1280,1280,720,840,52));
    T(!nvn_panel_sheet_covers(area,1600,1280,720,720,52));
    T(!nvn_panel_sheet_covers((nvn_panel_box){-.79f,-3,2,1.3f},1600,1280,720,840,52));
    T(!nvn_panel_sheet_covers((nvn_panel_box){-1,-1,1,1},1600,1280,720,840,60));
    T(!nvn_panel_sheet_covers((nvn_panel_box){-2,-2,2,INFINITY},1600,1280,720,840,52));
    T(nvn_panel_full_source(1280,720,1280,834,1080,1252));
    T(nvn_panel_full_source(640,360,640,418,1080,1252));
    T(!nvn_panel_full_source(640,360,640,360,1080,1252));
    T(!nvn_panel_full_source(640,360,640,400,1080,1252));
    T(!nvn_panel_full_source(640,360,800,418,1080,1252));
    T(!nvn_panel_full_source(600,360,600,418,1080,1252));
    T(!nvn_panel_full_source(-640,360,640,418,1080,1252));
    T(!nvn_panel_full_source(640,360,640,418,0,0));
    nvn_panel_box rail={-.74f,-.78f,.68f,-.75f};
    T(nvn_panel_rail(rail,.88f));
    T(!nvn_panel_rail(rail,.67f));
    T(!nvn_panel_rail((nvn_panel_box){-.72f,-.18f,.77f,-.15f},.9f));
    T(!nvn_panel_rail((nvn_panel_box){-.6f,.62f,.75f,.89f},.9f));
    T(!nvn_panel_rail((nvn_panel_box){-.1f,.78f,.1f,.8f},.9f));
    T(nvn_panel_rail_item(rail,-.59f,-.73f));
    T(!nvn_panel_rail_item(rail,.2f,.73f));
    T(!nvn_panel_rail_item(rail,.9f,-.76f));
    T(!nvn_panel_rail_item(rail,NAN,-.75f));
    nvn_panel_box curtain0={-1,-.8f,-.46f,.8f},curtain1={.46f,-.8f,1,.8f};
    T(nvn_panel_side(curtain0)==-1 && nvn_panel_side(curtain1)==1);
    T(nvn_panel_side((nvn_panel_box){-1,-.7f,-.46f,.8f})==0);
    T(nvn_panel_side((nvn_panel_box){-1,-.8f,.46f,.8f})==0);
    T(nvn_panel_side((nvn_panel_box){-1,-1,-.46f,1})==0);
    T(nvn_panel_enclosure(curtain0,curtain1,800,640));
    T(!nvn_panel_enclosure(curtain0,curtain1,800,661));
    T(!nvn_panel_enclosure(curtain0,(nvn_panel_box){.43f,-.8f,1,.8f},800,640));
    T(!nvn_panel_enclosure(curtain0,curtain1,0,0));
    nvn_panel_box shade={-1,.6f,1,.82f};
    T(nvn_panel_inner_strip(shade,.82f,800)==72);
    T(nvn_panel_inner_strip((nvn_panel_box){-1,-.82f,1,-.6f},-.82f,800)==72);
    T(!nvn_panel_inner_strip(shade,-.82f,800));
    T(!nvn_panel_inner_strip(shade,.82f,0));
    T(!nvn_panel_inner_strip(shade,INFINITY,800));
    T(!nvn_panel_inner_strip((nvn_panel_box){-.85f,.6f,1,.82f},.82f,800));
    T(!nvn_panel_inner_strip((nvn_panel_box){-1,-.6f,1,.82f},.82f,800));
    T(!nvn_panel_inner_strip((nvn_panel_box){-1,.56f,1,.90f},.9f,800));
    T(!nvn_panel_inner_strip((nvn_panel_box){-1,.6f,1,.8209f},.8209f,800));
    T(!nvn_panel_inner_strip((nvn_panel_box){-1,.6f,1,.81f},.82f,800));
    T(nvn_panel_background((nvn_panel_box){-1.2f,-1,1.2f,1})==2);
    T(nvn_panel_background((nvn_panel_box){-1,-1,1,1})==1);
    T(!nvn_panel_background((nvn_panel_box){-1,-1,.95f,1}));
    T(!nvn_panel_background((nvn_panel_box){-1.4f,-1,1.4f,.8f}));
    T(!nvn_panel_background((nvn_panel_box){-1.32f,-1,1.52f,1}));
    T(!nvn_panel_background((nvn_panel_box){-1,-1,NAN,1}));
    // A moving mask must cover the original inset and the exposed rows.
    for (int h=360;h<=2160;h*=2) {
        int w=h*16/9, m=h/10, sh=h-2*m, h1=h+h/6;
        T(nvn_panel_opening(w,h,h1,m,0,m,w,sh));
        T(!nvn_panel_opening(w,h,h1,m,1,m,w,sh));
        T(!nvn_panel_opening(w,h,h1,m,0,m,w-1,sh));
        T(!nvn_panel_opening(w,h,h1,m,0,m,w,sh-1));
        T(!nvn_panel_opening(w,h,h1,m+1,0,m,w,sh));
        T(!nvn_panel_opening(w,h,h1,m,0,m+1,w,sh));
        T(!nvn_panel_opening(w,h,h1,m,0,m,w,-1));
        T(!nvn_panel_opening(w,h,h1,0,0,0,w,h));
        T(!nvn_panel_opening(w,h,h1+1,m,0,m,w,sh));
        T(!nvn_panel_opening(w,h,h,m,0,m,w,sh));
    }
    {
        float overlay[]={-.5f,1.7f, -2,1, .3f,-1, -2,1, -1.2f,-1.7f, .3f,-1};
        T(nvn_panel_oversized(overlay));
        for (int j=0;j<12;j+=2) overlay[j]=-overlay[j];
        T(nvn_panel_oversized(overlay));
        for (int j=0;j<12;j+=2) overlay[j]*=.25f;
        T(!nvn_panel_oversized(overlay));
        for (int j=0;j<12;j+=2) { overlay[j]*=4; overlay[j+1]*=.5f; }
        T(!nvn_panel_oversized(overlay));
        overlay[9]=NAN;
        T(!nvn_panel_oversized(overlay));
    }
    // Four interlocking corners enclosing the same central window.
    for (int mirror=0;mirror<2;++mirror) {
        const nvn_panel_box ring[]={{-1,.44f,.51f,.9f},{.51f,-.44f,1,.9f},
            {-.51f,-.9f,1,-.44f},{-1,-.9f,-.51f,.44f}};
        for(int omit=-1;omit<4;++omit) {
            nvn_panel_mask mask={0};
            for (int i=3;i>=0;--i) if (i!=omit) {
                nvn_panel_box k=ring[i];
                if (mirror) k=(nvn_panel_box){-k.right,k.bottom,-k.left,k.top};
                T(nvn_panel_mask_add(&mask,k,720)==36);
            }
            T(nvn_panel_mask_closed(mask,720,648)==(omit<0));
            T(!nvn_panel_mask_closed(mask,720,640));
        }
        nvn_panel_mask test={0};
        T(nvn_panel_mask_add(&test,ring[0],720)==36);
        T(nvn_panel_mask_add(&test,ring[0],720)==36);
        T(!nvn_panel_mask_add(&test,(nvn_panel_box){.49f,-.44f,1,.9f},720));
        T(!nvn_panel_mask_add(&test,(nvn_panel_box){.51f,.44f,1,.9f},720));
        T(!nvn_panel_mask_add(&test,(nvn_panel_box){.51f,-.44f,1,1},720));
        T(!nvn_panel_mask_add(&test,(nvn_panel_box){-1,.44f,.51f,NAN},720));
        T(!nvn_panel_mask_add(&test,(nvn_panel_box){-1,.44f,.51f,.88f},720));
        T(!nvn_panel_mask_add(&test,(nvn_panel_box){-1,.44f,1,.9f},720));
        T(!nvn_panel_mask_add(&test,ring[0],0));
        T(!nvn_panel_mask_add(&test,(nvn_panel_box){-1,.44f,.51f,.901f},720));
        T(!nvn_panel_mask_closed(test,720,648));
    }
    nvn_panel_matte mat={0};
    T(!nvn_panel_matte_add(&mat,1,1,0));
    T(!nvn_panel_matte_add(&mat,1,0,0));
    T(!nvn_panel_matte_add(&mat,3,1,1)); // no separate detail layer
    T(!nvn_panel_matte_add(&mat,2,0,0));
    T(!nvn_panel_matte_add(&mat,1,1,1));
    T(!nvn_panel_matte_add(&mat,2,1,1));
    T(!nvn_panel_matte_add(&mat,3,1,0)); // non-square-pixel cover
    T(nvn_panel_matte_add(&mat,3,1,1));
    mat=(nvn_panel_matte){0};
    T(!nvn_panel_matte_add(&mat,0,1,1));
    T(!nvn_panel_matte_add(&mat,4,0,0));
    T(!nvn_panel_matte_add(&mat,3,1,1));
    T(!nvn_panel_matte_add(&mat,3,1,1));
    T(!nvn_panel_matte_add(&mat,7,0,0));
    T(nvn_panel_matte_add(&mat,9,1,1));
    // During a crossfade the third layer can be a tiled gradient. Both
    // boundaries must touch, either outer edge must be reached, and the
    // merged region must include the original center.
    for (int flip=0;flip<=1;++flip) {
        nvn_panel_box a={-.6f,-1,.3f,1}, b={.3f,-1,1,1};
        if (flip) { a=(nvn_panel_box){-.3f,-1,.6f,1}; b=(nvn_panel_box){-1,-1,-.3f,1}; }
        mat=(nvn_panel_matte){0};
        T(!nvn_panel_matte_edge(&mat,5,a));
        T(!nvn_panel_matte_edge(&mat,5,b));
        mat=(nvn_panel_matte){.fill=3,.detail=4};
        T(!nvn_panel_matte_edge(&mat,5,a));
        T(!nvn_panel_matte_edge(&mat,6,b));  // distinct masks
        T(nvn_panel_matte_edge(&mat,6,a));   // reverse order
        mat=(nvn_panel_matte){.fill=3,.detail=4};
        T(!nvn_panel_matte_edge(&mat,3,a));
        T(!nvn_panel_matte_edge(&mat,4,b));
        T(!nvn_panel_matte_edge(&mat,7,a));
        T(nvn_panel_matte_edge(&mat,7,b));
    }
    mat=(nvn_panel_matte){.fill=3,.detail=4};
    T(!nvn_panel_matte_edge(&mat,5,(nvn_panel_box){-.6f,-1,.3f,1}));
    T(!nvn_panel_matte_edge(&mat,5,(nvn_panel_box){.301f,-1,1,1})); // gap
    T(!nvn_panel_matte_edge(&mat,5,(nvn_panel_box){-.6f,-.99f,.301f,1}));
    T(!nvn_panel_matte_edge(&mat,5,(nvn_panel_box){-.6f,-1,.300f,NAN}));
    T(!nvn_panel_matte_edge(&mat,5,(nvn_panel_box){.1f,-1,.301f,1}));
    T(!nvn_panel_matte_edge(&mat,5,(nvn_panel_box){-.8f,-1,.1f,1}));
    T(!nvn_panel_matte_edge(&mat,5,(nvn_panel_box){-.8f,-1,.1f,1}));
    T(!nvn_panel_matte_edge(&mat,5,(nvn_panel_box){-1,-1,1,1}));
    const nvn_panel_box photo={-.5f,-.5f,.5f,.5f};
    T(nvn_panel_subview(photo,1600,900,640,360));
    T(nvn_panel_subview(photo,1280,720,854,480));
    T(nvn_panel_subview((nvn_panel_box){-.77f,-.9f,.23f,.1f},1280,720,1280,720));
    T(!nvn_panel_subview(photo,1600,900,480,480));
    T(!nvn_panel_subview(photo,1600,900,1200,0));
    T(!nvn_panel_subview((nvn_panel_box){-1,-1,1,1},1600,900,640,360));
    T(!nvn_panel_subview((nvn_panel_box){-.5f,-.5f,.5f,.6f},1600,900,640,360));
    T(!nvn_panel_subview((nvn_panel_box){-1.01f,-.5f,-.01f,.5f},1600,900,640,360));
    T(!nvn_panel_subview((nvn_panel_box){-.5f,-.5f,NAN,.5f},1600,900,640,360));
    for(int i=-1;i<=1;i+=2)for(int j=-1;j<=1;j+=2) {
        T(!nvn_panel_rim(.75f*i,.65f*j,1600,900,90));
        T(!nvn_panel_rim(.2f*i,.55f*j,1600,900,90));
        T(nvn_panel_rim(.2f*i,.8f*j,1600,900,90));
        T(nvn_panel_rim(.49f*i,.91f*j,1600,900,90));
        T(nvn_panel_rim(.95f*i,.58f*j,1600,900,90));
        T(!nvn_panel_rim(.88f*i,.58f*j,1600,900,90));
        T(!nvn_panel_rim(0,1,0,900,90));
        T(!nvn_panel_rim(1.1f,1,1600,900,90));
        T(!nvn_panel_rim(.8f,NAN,1600,900,90));
    }
    int32_t dim[4]={-1,-1,-1,-1};
    T(!nvn_panel_outside(900,990,45,dim));
    T(!nvn_panel_outside(900,961,29,dim));
    T(!nvn_panel_outside(900,1220,0,dim));
    T(!nvn_panel_outside(900,1350,451,dim));
    T(dim[0]==-1 && dim[3]==-1);
    T(nvn_panel_outside(720,960,56,dim));
    T(dim[0]==56 && dim[1]==120 && dim[2]==840 && dim[3]==904);
    T(nvn_panel_outside(1080,1252,84,dim));
    T(dim[0]==84 && dim[1]==86 && dim[2]==1166 && dim[3]==1168);
    // Repeated UI sprites can change aspect during a non-uniform fade.
    // Do not change projection matching for unverified 3D geometry.
    nvn_quad_cache run={0};
    float card[]={1.5f,0,0,-360, 0,-8.f/3,0,-192, 0,0,-1.1f,490, 0,0,-1,512};
    nvn_quad_key key={17,29,81,4,11,3,1600,900};
    T(!nvn_quad_carry(&run,1,key,card,0));
    T(!nvn_quad_carry(&run,2,key,card,1));
    card[5]*=1.015f;
    T(nvn_quad_carry(&run,3,key,card,0));
    T(nvn_quad_carry(&run,3,key,card,0));
    card[0]*=1.01f;card[3]-=2;
    T(nvn_quad_carry(&run,4,key,card,0));
    T(!nvn_quad_carry(&run,6,key,card,0));
    for(int k=0;k<8;k++) {
        nvn_quad_key diff=key;
        switch(k) {
          case 0: ++diff.target;break;case 1: ++diff.texture;break;
          case 2: ++diff.program;break;case 3: ++diff.generation;break;
          case 4: ++diff.instances;break;case 5: ++diff.slot;break;
          case 6: ++diff.w;break;case 7: ++diff.h;break;
        }
        T(!nvn_quad_carry(&run,5,diff,card,0));
    }
    for(int k=0;k<16;k++){
        float v[16];memcpy(v,card,sizeof v);
        v[k]=NAN;
        T(!nvn_quad_carry(&run,5,key,v,0));
        v[k]=card[k]+((k==0||k==5||k==3||k==7)?128:.25f);
        T(!nvn_quad_carry(&run,5,key,v,0));
    }
    // A different transform with the same resource identity is independent.
    float other[16];memcpy(other,card,sizeof other);other[3]=240;other[7]=150;
    T(!nvn_quad_carry(&run,5,key,other,1));
    T(nvn_quad_carry(&run,5,key,card,0));
    T(nvn_quad_carry(&run,6,key,other,0));
    T(!nvn_quad_carry(&run,5,key,other,0));
    float revised[16];memcpy(revised,card,sizeof revised);
    revised[5]*=.8f;revised[7]*=.8f;
    T(nvn_quad_centered(card,revised,720,900));
    T(!nvn_quad_centered(card,revised,720,720));
    T(!nvn_quad_centered(card,card,720,900));
    T(!nvn_quad_centered(card,revised,540,720));
    revised[7]=card[7];T(!nvn_quad_centered(card,revised,720,900));
    revised[7]*=.8f;revised[12]=.1f;T(!nvn_quad_centered(card,revised,720,900));
    revised[12]=0;revised[15]=NAN;T(!nvn_quad_centered(card,revised,720,900));
    for (int k=1;k<=5;k++) {
        other[5]*=1.03f;
        T(nvn_quad_carry(&run,6+k,key,other,0)==(k<4));
    }
    float edge=0;
    T(quad(-1,-1.004f,1,-.22f,&b));T(nvn_panel_sheet(b,.875f,&edge)==-1 && close_to(edge,.22f));
    T(quad(-1,.125f,1,.91f,&b));T(nvn_panel_sheet(b,.84f,&edge)==1 && close_to(edge,.125f));
    T(quad(-1,-.65f,1,.65f,&b));T(!nvn_panel_sheet(b,.82f,&edge)); // dialog spanning the center
    T(quad(-1,-1,1,-.82f,&b));T(!nvn_panel_sheet(b,.82f,&edge)); // just the footer
    T(quad(-.66f,-.98f,.66f,-.21f,&b));T(!nvn_panel_sheet(b,.82f,&edge)); // a button
    T(quad(-1,.2f,1,.73f,&b));T(!nvn_panel_sheet(b,.82f,&edge)); // detached
    T(quad(-1,.2f,1,1.25f,&b));T(!nvn_panel_sheet(b,.82f,&edge)); // off-screen content
    T(!nvn_panel_sheet(b,0,&edge));T(!nvn_panel_sheet(b,.84f,NULL));
    float p[]={1.125f,0,0,0,0,2,0,0,0,0,-1,-.5f,0,0,-1,0,1,0,0,0,0,1,0,-4,0,0,1,-8};
    float x,y;
    T(nvn_panel_anchor(p,sizeof p,&x,&y)&&x==0&&y==-1);
    T(!nvn_panel_anchor(p,64,&x,&y));
    p[24]=.5f;T(!nvn_panel_anchor(p,sizeof p,&x,&y));
    p[24]=0;p[27]=0;T(!nvn_panel_anchor(p,sizeof p,&x,&y));
    p[27]=-8;p[23]=NAN;T(!nvn_panel_anchor(p,sizeof p,&x,&y));
    p[15]=8;p[7]=6;p[3]=-4;
    T(nvn_panel_anchor(p,64,&x,&y)&&x==-.5f&&y==.75f);
    p[0]=1;T(!nvn_panel_anchor(p,64,&x,&y));
    p[0]=1.125f;p[15]=INFINITY;T(!nvn_panel_anchor(p,64,&x,&y));
    float high[4]={0,.33333f,800,521.33334f};
    float low[4]={0,-.33333f,640,418.66666f};
    T(nvn_wide_depth_extent(0,0,800,450,800,450,800,522,high));
    T(nvn_wide_depth_extent(0,0,640,360,640,360,640,418,low));
    T(!nvn_wide_depth_extent(0,1,800,450,800,450,800,522,high));
    T(!nvn_wide_depth_extent(1,0,800,450,800,450,800,522,high));
    T(!nvn_wide_depth_extent(0,0,800,449,800,450,800,522,high));
    T(!nvn_wide_depth_extent(0,0,800,450,800,450,800,450,high));
    T(!nvn_wide_depth_extent(0,0,800,450,800,450,960,522,high));
    T(!nvn_wide_depth_extent(0,0,800,450,800,450,800,530,high));
    high[1]=0;
    T(!nvn_wide_depth_extent(0,0,800,450,800,450,800,522,high));
    high[1]=NAN;
    T(!nvn_wide_depth_extent(0,0,800,450,800,450,800,522,high));
    nvn_panel_image image={11,503,128,960,540};
    T(nvn_panel_input(image,11,0,0,960,540));
    T(nvn_panel_input(image,77,503,128,960,540));
    T(!nvn_panel_input(image,11,503,128,960,544));
    T(!nvn_panel_input(image,77,503,132,960,540));
    T(!nvn_panel_input(image,77,504,128,960,540));
    T(!nvn_panel_input(image,0,503,128,960,540));
    T(!nvn_panel_input((nvn_panel_image){0},11,0,0,960,540));
    T(nvn_panel_first_mask((nvn_panel_box){-1.25f,.4f,.7f,.85f},1600,1280,720,828)==54);
    T(nvn_panel_first_mask((nvn_panel_box){-.7f,-.85f,1.25f,-.4f},1600,1280,720,828)==54);
    T(!nvn_panel_first_mask((nvn_panel_box){-1.25f,.4f,.7f,.85f},1280,1280,720,828));
    T(!nvn_panel_first_mask((nvn_panel_box){-1.25f,.4f,.7f,.85f},1600,1280,720,900));
    T(!nvn_panel_first_mask((nvn_panel_box){-1,.4f,.7f,.85f},1600,1280,720,828));
    T(!nvn_panel_first_mask((nvn_panel_box){-1.25f,-1,1.25f,1},1600,1280,720,828));
    T(nvn_panel_first_view(720,832,56));
    T(nvn_panel_first_view(1080,1252,84));
    T(!nvn_panel_first_view(1080,1254,84));
    T(!nvn_panel_first_view(1080,1251,84));
    T(!nvn_panel_first_view(1080,1080,84));
    T(!nvn_panel_first_view(720,832,0));
    T(!nvn_panel_first_view(720,832,0xffffffff));
    T(nvn_panel_capture(320,60,1280,720,.25f,0)==-1);
    T(nvn_panel_capture(320,60,1280,720,0,.25f)==1);
    T(nvn_panel_capture(320,60,1280,720,.2f,.25f)==0);
    T(nvn_panel_capture(320,60,1280,720,0,0)==0);
    T(nvn_panel_capture(1280,60,1280,720,0,.25f)==0);
    T(nvn_panel_capture(320,280,1280,720,0,.25f)==0);
    T(nvn_panel_capture(320,60,1280,720,NAN,0)==0);
    T(nvn_panel_capture(320,60,1280,720,-.5f,.25f)==0);
    T(nvn_panel_ramp(256,8)==1);
    T(nvn_panel_ramp(1,512)==2);
    T(nvn_panel_ramp(120,8)==0);
    T(nvn_panel_ramp(0,128)==0);
    T(nvn_panel_ramp(4,4)==0);
    T(nvn_panel_ramp(32,-1)==0);
    T(nvn_panel_ramp(0x7fffffff,0x7fffffff)==0);
    T(nvn_panel_layer((nvn_panel_box){-1,-1,1,1},0));
    T(nvn_panel_layer((nvn_panel_box){-2.25f,-1,-.25f,1},-1.25f));
    T(!nvn_panel_layer((nvn_panel_box){-2.25f,-1,-.25f,1},0));
    T(!nvn_panel_layer((nvn_panel_box){-1,-1,1,.75f},0));
    T(!nvn_panel_layer((nvn_panel_box){-1,-1,1,1},NAN));
    float dup[]={-1,-1,-1,1,1,1, -1,-1,-1,1,1,1};
    T(!nvn_panel_quad(dup,6,&b));T(!nvn_panel_quad(dup,3,&b));
    float wrong[]={-1,-1,-1,1,1,1, -1,-1,-1,1,1,-1};
    T(!nvn_panel_quad(wrong,6,&b));
    float bent[]={-1,-1,-1,1,1,1, -1,-1,.97f,-1,1,1};
    T(!nvn_panel_quad(bent,6,&b));
    printf("%d checks, %d failures\n",n,bad);
    return bad!=0;
}
