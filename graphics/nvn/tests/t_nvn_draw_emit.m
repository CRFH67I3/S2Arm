// 直连绘制的落地调用（nvn_mtl.m draw_emit）：直接包含生产 nvn_mtl.m，真 Metal 4 设备 + 真暂存区（arena），只把渲染编码器换成记录调用的假对象。
// 期望按 NVN / GL 的图元规则手算，不由被测实现推出：
//   ① 非间接四边形 / 扇形超过共享索引缓冲（SHARED_IB_N = 65536 个四边形 / 扇形三角形，审计 #846 F-nvn-shared-ib）：
//      交给 Metal 的索引数 × 4 不超过所给索引缓冲长度，且索引内容 = 四边形 (4q, 4q+1, 4q+2, 4q, 4q+2, 4q+3) / 扇形 (0, t+1, t+2)，基顶点 = first
//      四边形 count = 4 × 65536 + 8 → 65538 个四边形 393228 个索引；扇形 count = 65540 → 65538 个三角形 196614 个索引
//   反证：改前直接按 count 算索引数、索引缓冲仍是 65536 个图元那块，索引数 × 4 超过长度
//   ② 非间接索引绘制按 NVN 图元重启（SetPrimitiveRestart，重启值按索引宽度截，同 tf_draw；审计 #846 F-nvn-restart-raw）：
//      Metal 条带只在该宽度全 1 处断、别处不断；扇形 / 四边形是 CPU 展开，重启处开新的一段（不足一个图元的尾巴丢掉）
//      A 16 位扇形 开重启 0xFFFF {0,1,2,3,FFFF,10,11,12} → (0,1,2)(0,2,3)(10,11,12)
//      B 16 位四边形 开重启 0xFFFF {0,1,2,3,4,5,FFFF,8,9,10,11} → (0,1,2)(0,2,3)(8,9,10)(8,10,11)（{4,5} 不足一个四边形）
//      C 16 位三角带 关重启 {0,1,2,FFFF,3} → 32 位 {0,1,2,0xFFFF,3}（0xFFFF 是顶点 65535，不能让 Metal 断）
//      D 16 位三角带 开重启 0x1234 {0,1,2,1234,3,4,5} → 32 位 {0,1,2,FFFFFFFF,3,4,5}
//      E / F 16 位三角带 开重启 0xFFFF / −1（截成 0xFFFF）：Metal 原生，原样 16 位、直接用客人索引缓冲
//      G 8 位线带 开重启 0xFF {0,1,FF,2,3} → 16 位 {0,1,FFFF,2,3}
//      H 32 位线带 开重启 0x1234 {0,1,1234,2} → {0,1,FFFFFFFF,2}
//   反证：改前扇形 / 四边形把重启值当顶点展开、条带原样交给 Metal
#include "nvn_mtl_view.h"   // nvn_mtl.m 的声明视图（tools/nvn_mtl_view.py）：nvn_mtl.m 编一次、各单测共用，链 $(NVN_MTL_VIEW_LIB)

static unsigned failures, checks;
#define REQUIRE(c) do { if (!(c)) { fprintf(stderr, "FAIL setup %s:%d: %s\n", __FILE__, __LINE__, #c); exit(1); } } while (0)
#define VERIFY(c, ...) do { checks++; int ok_ = !!(c); if (!ok_) failures++; printf("%s ", ok_ ? "PASS" : "FAIL"); printf(__VA_ARGS__); putchar('\n'); fflush(stdout); } while (0)

// 假渲染编码器：只记最后一次索引绘制的参数
@interface FakeEnc : NSObject { @public int calls; MTLPrimitiveType p; NSUInteger n, len, inst, bi; MTLIndexType t; uint64_t gpu; NSInteger bv; } @end
@implementation FakeEnc
- (void)drawIndexedPrimitives:(MTLPrimitiveType)p_ indexCount:(NSUInteger)n_ indexType:(MTLIndexType)t_ indexBuffer:(uint64_t)g_ indexBufferLength:(NSUInteger)l_
                instanceCount:(NSUInteger)i_ baseVertex:(NSInteger)bv_ baseInstance:(NSUInteger)bi_ { calls++; p = p_; n = n_; t = t_; gpu = g_; len = l_; inst = i_; bv = bv_; bi = bi_; }
- (void)drawPrimitives:(MTLPrimitiveType)p_ vertexStart:(NSUInteger)v vertexCount:(NSUInteger)c { calls++; p = p_; n = c; gpu = 0; }
@end

// 索引缓冲 GPU 地址 → CPU 指针（共享索引缓冲、本次提交的暂存区或客人内存池；都是共享存储）
static const uint8_t *cpu_of(uint64_t gpu, uint64_t len) {
    if (g_quad_ib && gpu >= g_quad_gpu && gpu + len <= g_quad_gpu + g_quad_ib.length) return (const uint8_t *)g_quad_ib.contents + (gpu - g_quad_gpu);
    if (g_fan_ib && gpu >= g_fan_gpu && gpu + len <= g_fan_gpu + g_fan_ib.length) return (const uint8_t *)g_fan_ib.contents + (gpu - g_fan_gpu);
    for (NvArena *a in g_sub_arenas) if (gpu >= a->gpu && gpu + len <= a->gpu + a->buf.length) return (const uint8_t *)a->buf.contents + (gpu - a->gpu);
    for (int i = 0; i < g_npool; i++) if (gpu >= g_pools[i].gpu && gpu + len <= g_pools[i].gpu + g_pools[i].buf.length) return (const uint8_t *)g_pools[i].buf.contents + (gpu - g_pools[i].gpu);   // 客人内存池（零拷贝）
    return NULL;
}
static int cpu_arena(uint64_t gpu) { for (NvArena *a in g_sub_arenas) if (gpu >= a->gpu && gpu < a->gpu + a->buf.length) return 1; return 0; }
static int fake_ok(FakeEnc *f) { return f->calls == 1 && f->t == MTLIndexTypeUInt32 && (uint64_t)f->n * 4 <= f->len; }

static void shared_ib(void) {
    enum { NQ = 65536 + 2, FIRST = 100 };
    FakeEnc *f = [FakeEnc new];
    p_draw q = {.prim = 7, .first = FIRST, .count = 4 * NQ, .instances = 1};
    draw_emit(f, nil, MTLPrimitiveTypeTriangle, 7, &q, NULL, 0, 0);
    VERIFY(fake_ok(f) && f->n == (NSUInteger)NQ * 6, "① 四边形 count %d：期望 1 次 32 位索引绘制、%u 个索引、索引数 × 4 ≤ 缓冲长度，实得 %d 次、%lu 个、长度 %lu 字节",
           4 * NQ, NQ * 6, f->calls, (unsigned long)f->n, (unsigned long)f->len);
    const uint32_t *ix = fake_ok(f) ? (const uint32_t *)cpu_of(f->gpu, (uint64_t)f->n * 4) : NULL; unsigned bad = 0;
    for (uint32_t k = 0; ix && k < NQ; k++) { uint32_t b = 4 * k, w[6] = {b, b + 1, b + 2, b, b + 2, b + 3}; bad += memcmp(ix + 6 * k, w, 24) != 0; }
    VERIFY(ix && !bad && f->bv == FIRST, "① 四边形索引 = (4q, 4q+1, 4q+2, 4q, 4q+2, 4q+3)、基顶点 %d：错 %u 个四边形、基顶点 %ld%s", FIRST, bad, (long)f->bv, ix ? "" : "（索引不在可读缓冲里）");
    enum { NF = 65536 + 4 };
    f = [FakeEnc new];
    p_draw fan = {.prim = 6, .first = FIRST, .count = NF, .instances = 2, .base_instance = 3};
    draw_emit(f, nil, MTLPrimitiveTypeTriangle, 6, &fan, NULL, 0, 0);
    VERIFY(fake_ok(f) && f->n == (NSUInteger)(NF - 2) * 3 && f->inst == 2 && f->bi == 3, "① 扇形 count %d：期望 %u 个索引、索引数 × 4 ≤ 缓冲长度、实例 2 / 基实例 3，实得 %d 次、%lu 个、长度 %lu、实例 %lu / %lu",
           NF, (NF - 2) * 3, f->calls, (unsigned long)f->n, (unsigned long)f->len, (unsigned long)f->inst, (unsigned long)f->bi);
    ix = fake_ok(f) ? (const uint32_t *)cpu_of(f->gpu, (uint64_t)f->n * 4) : NULL; bad = 0;
    for (uint32_t k = 0; ix && k < NF - 2; k++) bad += ix[3 * k] != 0 || ix[3 * k + 1] != k + 1 || ix[3 * k + 2] != k + 2;
    VERIFY(ix && !bad && f->bv == FIRST, "① 扇形索引 = (0, t+1, t+2)、基顶点 %d：错 %u 个三角形%s", FIRST, bad, ix ? "" : "（索引不在可读缓冲里）");
    f = [FakeEnc new];
    p_draw small = {.prim = 7, .first = 0, .count = 8, .instances = 1};
    draw_emit(f, nil, MTLPrimitiveTypeTriangle, 7, &small, NULL, 0, 0);
    VERIFY(f->calls == 1 && f->n == 12 && f->gpu == g_quad_gpu, "① 小四边形（2 个）仍走共享索引缓冲：12 个索引，实得 %lu 个、%s", (unsigned long)f->n, f->gpu == g_quad_gpu ? "共享" : "非共享");
}

static uint8_t *g_mem;   // 客人索引（登记成内存池）
static FakeEnc *idx_draw(int prim, int itype, const void *ix, int n, int on, uint32_t rv) {
    static size_t at; size_t isz = itype == 0 ? 1 : itype == 1 ? 2 : 4; at = (at + 255) & ~(size_t)255; memcpy(g_mem + at, ix, (size_t)n * isz);
    S.restart = (p_prim_restart){(uint32_t)on, rv};
    p_draw_idx d = {.prim = prim, .itype = itype, .count = n, .instances = 1, .ibuf = (uint64_t)(uintptr_t)(g_mem + at)};
    FakeEnc *f = [FakeEnc new]; draw_emit(f, nil, prim == 3 ? MTLPrimitiveTypeLineStrip : prim == 5 ? MTLPrimitiveTypeTriangleStrip : MTLPrimitiveTypeTriangle, prim, NULL, &d, 0, 0);
    at += (size_t)n * isz; return f;
}
// 实际交给 Metal 的索引与期望逐个比（期望按 32 位写；16 位绘制按 16 位读）
static int same(FakeEnc *f, MTLIndexType t, const uint32_t *want, int n) {
    if (f->calls != 1 || f->t != t || f->n != (NSUInteger)n) return 0;
    const uint8_t *p = cpu_of(f->gpu, (uint64_t)n * (t == MTLIndexTypeUInt16 ? 2 : 4)); if (!p) return 0;
    for (int i = 0; i < n; i++) if ((t == MTLIndexTypeUInt16 ? ((const uint16_t *)p)[i] : ((const uint32_t *)p)[i]) != want[i]) return 0;
    return 1;
}
static void restart(void) {
    REQUIRE(!posix_memalign((void **)&g_mem, 16384, 1 << 16)); memset(g_mem, 0, 1 << 16); nvn_be_pool_add(g_mem, 1 << 16);
    { uint16_t ix[] = {0, 1, 2, 3, 0xFFFF, 10, 11, 12}; uint32_t w[] = {0, 1, 2, 0, 2, 3, 10, 11, 12};
      FakeEnc *f = idx_draw(6, 1, ix, 8, 1, 0xFFFF); VERIFY(same(f, MTLIndexTypeUInt32, w, 9), "② A 16 位扇形开重启：期望 9 个索引 (0,1,2)(0,2,3)(10,11,12)，实得 %lu 个", (unsigned long)f->n); }
    { uint16_t ix[] = {0, 1, 2, 3, 4, 5, 0xFFFF, 8, 9, 10, 11}; uint32_t w[] = {0, 1, 2, 0, 2, 3, 8, 9, 10, 8, 10, 11};
      FakeEnc *f = idx_draw(7, 1, ix, 11, 1, 0xFFFF); VERIFY(same(f, MTLIndexTypeUInt32, w, 12), "② B 16 位四边形开重启：期望 12 个索引（{4,5} 丢掉），实得 %lu 个", (unsigned long)f->n); }
    { uint16_t ix[] = {0, 1, 2, 0xFFFF, 3}; uint32_t w[] = {0, 1, 2, 0xFFFF, 3};
      FakeEnc *f = idx_draw(5, 1, ix, 5, 0, 0xFFFF); VERIFY(same(f, MTLIndexTypeUInt32, w, 5), "② C 16 位三角带关重启、索引里有 0xFFFF：期望零扩成 32 位，实得类型 %lu、%lu 个", (unsigned long)f->t, (unsigned long)f->n); }
    { uint16_t ix[] = {0, 1, 2, 0x1234, 3, 4, 5}; uint32_t w[] = {0, 1, 2, 0xFFFFFFFF, 3, 4, 5};
      FakeEnc *f = idx_draw(5, 1, ix, 7, 1, 0x1234); VERIFY(same(f, MTLIndexTypeUInt32, w, 7), "② D 16 位三角带开重启 0x1234：期望 32 位、0x1234 → 0xFFFFFFFF，实得类型 %lu、%lu 个", (unsigned long)f->t, (unsigned long)f->n); }
    { uint16_t ix[] = {0, 1, 2, 0xFFFF, 3, 4, 5}; uint32_t w[] = {0, 1, 2, 0xFFFF, 3, 4, 5};
      FakeEnc *f = idx_draw(5, 1, ix, 7, 1, 0xFFFF); uint64_t g0 = f->gpu;
      VERIFY(same(f, MTLIndexTypeUInt16, w, 7) && !cpu_arena(g0), "② E 16 位三角带开重启 0xFFFF：期望原样 16 位、用客人缓冲（不进暂存区）");
      f = idx_draw(5, 1, ix, 7, 1, 0xFFFFFFFF); VERIFY(same(f, MTLIndexTypeUInt16, w, 7) && !cpu_arena(f->gpu), "② F 16 位三角带开重启 −1（截成 0xFFFF）：期望原样 16 位"); }
    { uint8_t ix[] = {0, 1, 0xFF, 2, 3}; uint32_t w[] = {0, 1, 0xFFFF, 2, 3};
      FakeEnc *f = idx_draw(3, 0, ix, 5, 1, 0xFF); VERIFY(same(f, MTLIndexTypeUInt16, w, 5), "② G 8 位线带开重启 0xFF：期望加宽后重启值成 0xFFFF"); }
    { uint32_t ix[] = {0, 1, 0x1234, 2}; uint32_t w[] = {0, 1, 0xFFFFFFFF, 2};
      FakeEnc *f = idx_draw(3, 2, ix, 4, 1, 0x1234); VERIFY(same(f, MTLIndexTypeUInt32, w, 4), "② H 32 位线带开重启 0x1234：期望 0x1234 → 0xFFFFFFFF"); }
    S.restart = (p_prim_restart){0, 0};
}

// 单个完整小块。保留生产分派和 Metal 缓冲，只记录最后发给编码器的命令。
@interface BandEnc : FakeEnc {
@public MTLScissorRect sc, band[6]; int nband, ns; unsigned long long ni;
}
@end
@implementation BandEnc
- (void)setScissorRect:(MTLScissorRect)r { sc=r; ns++; }
- (void)drawIndexedPrimitives:(MTLPrimitiveType)kind indexCount:(NSUInteger)count indexType:(MTLIndexType)it
                  indexBuffer:(uint64_t)addr indexBufferLength:(NSUInteger)length instanceCount:(NSUInteger)ic
                   baseVertex:(NSInteger)bv_ baseInstance:(NSUInteger)bi_ {
    if (kind==MTLPrimitiveTypeTriangleStrip) {
        REQUIRE(nband<6 && it==MTLIndexTypeUInt16 && count>=3 && count*2==length && ic==1 && !bv_ && !bi_);
        const uint16_t *ids=(const uint16_t*)cpu_of(addr, length);
        REQUIRE(ids);
        for (NSUInteger i=0;i<count;i++) REQUIRE(ids[i]<81);
        band[nband++]=sc; ni+=count;
    }
    [super drawIndexedPrimitives:kind indexCount:count indexType:it indexBuffer:addr indexBufferLength:length instanceCount:ic baseVertex:bv_ baseInstance:bi_];
}
@end

enum edge_case {
    EDGE_REGULAR, EDGE_BLEND, EDGE_IMAGE, EDGE_CLIPPED, EDGE_DIFFERENT_VIEW, EDGE_NO_DEPTH_WRITE,
    EDGE_OLD_ARGS, EDGE_OFF, EDGE_FLIPPED, EDGE_UNBOUND_LEVEL, EDGE_SHORT_VERTEX, EDGE_PULL,
    EDGE_CHANGE_VIEW, EDGE_RESTORE_VIEW, EDGE_NEXT_LEVEL, EDGE_LOST_SHARED, EDGE_LAST
};

static uint64_t grid_test_gpu(const void *v, unsigned bytes) {
    void *buf;
    uint64_t offset;
    REQUIRE(nvn_be_addr((uintptr_t)v,bytes,&buf,&offset));
    return ((__bridge id<MTLBuffer>)buf).gpuAddress+offset;
}

// 8 × 8 的两层网格。首层和父层各覆盖两条边。重复绘制不补，
// 后继层只补父层的环带。关闭、绑定不明或有写副作用时只保留原绘制。
static void grid_emit_case(int axis,enum edge_case guard) {
    static prog_t program;
    static tex_t depth;
    state_reset();
    memset(&R.rt,0,sizeof R.rt);
    program.serial=1;
    S.prog=&program; R.rt.depth=&depth; R.has_rt=1;
    const unsigned w=320,h=180,pad=16;
    depth.d.width=w; depth.d.height=h;
    S.has_vp=1; S.vp[0][2]=w; S.vp[0][3]=h;
    S.ds.dt=S.ds.dw=1; S.ds.st=0; S.color.blend_en=0;
    S.nattr=1; S.attr[0]=(va_st){.fmt=0x16}; S.stream[0]=(vs_st){.stride=8};
    uint16_t idx[6]={0,1,2,2,1,3}; float verts[8]={0,0,.5,0,0,.5,.5,.5};
    memcpy(g_mem+8192,idx,sizeof idx); memcpy(g_mem+8448,verts,sizeof verts);
    S.vbuf[0].address=(uintptr_t)(g_mem+8448); S.vbuf[0].size=sizeof verts;
    p_draw_idx di={.prim=4,.itype=1,.count=6,.instances=1,.ibuf=(uintptr_t)(g_mem+8192)};
    g_wd_taller=axis==1; g_wd_wider=axis==2; g_wd_mode=S2A_WIDEN_HOR;
    g_pass.serial++; g_pass.tw=w+2*pad*g_wd_wider; g_pass.th=h+2*pad*g_wd_taller;
    g_ed.ok=ED_SC|ED_VP; g_ed.sc=(MTLScissorRect){0,0,g_pass.tw,g_pass.th};
    g_ed.vp=(MTLViewport){0,0,g_pass.tw,g_pass.th,0,1};
    NvProg *pr=[NvProg new];NvShader *vs=[NvShader new],*fs=[NvShader new];
    pr->sh[0]=vs; pr->sh[1]=fs;
    vs->arg_len=64; vs->rf.abi=3; vs->ab_pass=g_pass.serial;
    vs->ab_buf=[g_dev newBufferWithLength:512 options:MTLResourceStorageModeShared];
    vs->ab_gpu=vs->ab_buf.gpuAddress; vs->ab_off=0;
    REQUIRE(vs->ab_gpu);
    vs->rf.nb=5; fs->rf.nb=2;
    vs->rf.b=calloc(6,sizeof *vs->rf.b); fs->rf.b=calloc(3,sizeof *fs->rf.b);
    REQUIRE(vs->rf.b && fs->rf.b);
    vs->rf.b[4]=fs->rf.b[1]=(nvn_rbind){.kind=NVN_RB_TEX,.aid=4};
    static const float view[28]={1,0,0,0,0,1,0,0,0,0,1,0,1,0,0,0,0,2,0,0,0,0,0,0,0,0,-1,0};
    static const float tile[4]={.25,.25,0,0},child[16]={8,0,-4,-4},parent[16]={16,0,-8,-8};
    const float *cb[4]={view,tile,child,parent};const int lens[4]={sizeof view,sizeof tile,sizeof child,sizeof parent};
    uint64_t *live=vs->ab_buf.contents;
    for (int i=0;i<4;i++) {
        uint8_t *src=g_mem+12288+256*i;
        memcpy(src,cb[i],lens[i]); live[i]=grid_test_gpu(src,lens[i]);
        vs->rf.b[i]=(nvn_rbind){.kind=NVN_RB_CBUF,.reg=i,.aid=i}; vs->cb_ext[i]=lens[i];
        S.ubo[0][i].addr=(uintptr_t)src; S.ubo[0][i].size=lens[i];
        g_wd_b[0][i].ptr=(uintptr_t)src; g_wd_b[0][i].len=lens[i];
    }
    fs->rf.b[0]=vs->rf.b[0]; g_wd_b[1][0]=g_wd_b[0][0]; g_wd_bound[0]=15; g_wd_bound[1]=1;
    memcpy((uint8_t*)live+64,view,sizeof view);
    live[0]=vs->ab_gpu+64; g_wd_had[0]=g_wd_had[1]=1; g_wd_gpu[0][0]=g_wd_gpu[1][0]=live[0];
    const int vb=VB_SLOT(0); uint64_t saved=grid_test_gpu(g_mem+8448,sizeof verts);
    enc_r_vbuf(nil,vb,saved); enc_r_args(nil,MTLRenderStageVertex,vs->ab_gpu,vs->rf.abi);
    if (guard==EDGE_BLEND) S.color.blend_en=1;
    if (guard==EDGE_IMAGE) fs->rf.b[fs->rf.nb++]=(nvn_rbind){.kind=NVN_RB_IMG};
    if (guard==EDGE_CLIPPED) g_ed.sc.height--;
    if (guard==EDGE_DIFFERENT_VIEW || guard==EDGE_RESTORE_VIEW) g_wd_b[1][0].ptr+=256;
    if (guard==EDGE_NO_DEPTH_WRITE) S.ds.dw=0;
    if (guard==EDGE_OLD_ARGS) vs->ab_pass--;
    if (guard==EDGE_OFF) g_wd_mode=0;
    if (guard==EDGE_FLIPPED) g_ed.vp.height=-g_ed.vp.height;
    if (guard==EDGE_UNBOUND_LEVEL) g_wd_bound[0]&=~4u;
    if (guard==EDGE_SHORT_VERTEX) S.vbuf[0].size=8;
    uint64_t before[4];memcpy(before,live,sizeof before);
    BandEnc *e=[BandEnc new]; e->sc=g_ed.sc;
    int pulling=guard==EDGE_PULL;
    draw_emit(e,pr,MTLPrimitiveTypeTriangle,4,NULL,&di,0,pulling);
    int want=axis && (guard==EDGE_REGULAR || guard==EDGE_FLIPPED || guard==EDGE_CHANGE_VIEW ||
                      guard==EDGE_NEXT_LEVEL || guard==EDGE_LOST_SHARED);
    int ok=e->nband==4*want && e->calls==1+4*want && e->ns==5*want &&
           !memcmp(&e->sc,&g_ed.sc,sizeof e->sc) && !memcmp(live,before,sizeof before) &&
           g_vt_addr[vb]==saved && g_vt_addr[vs->rf.abi]==vs->ab_gpu;
    for (int j=0;j<e->nband;j++) {
        MTLScissorRect band=e->band[j];
        if (axis==1) ok &= !band.x && band.width==w && band.height==pad && band.y==((j&1)?h+pad:0);
        if (axis==2) ok &= !band.y && band.height==h && band.width==pad && band.x==((j&1)?w+pad:0);
    }
    int first=e->calls;
    draw_emit(e,pr,MTLPrimitiveTypeTriangle,4,NULL,&di,0,pulling);
    int duplicate=e->calls-first-1;
    ok &= duplicate==0;
    if (guard>=EDGE_CHANGE_VIEW) {
        int after=e->nband;
        if (guard==EDGE_RESTORE_VIEW) {
            g_wd_b[1][0]=g_wd_b[0][0];
        } else {
            // 下一层改用新的绑定，顶点投影相同，但片元的共享关系可能已经失效。
            float coarser[16]={32,0,-16,-16};
            memcpy(g_mem+12288+1024,coarser,sizeof coarser);
            for (int k=2;k<=3;k++) {
                g_wd_b[0][k].ptr=S.ubo[0][k].addr=(uintptr_t)(g_mem+12288+256*(k+1));
                live[k]=grid_test_gpu(g_mem+12288+256*(k+1),sizeof coarser);
            }
            if (guard==EDGE_CHANGE_VIEW) g_wd_b[1][0].ptr+=256;
            if (guard==EDGE_LOST_SHARED) g_wd_had[1]=2;
        }
        draw_emit(e,pr,MTLPrimitiveTypeTriangle,4,NULL,&di,0,pulling);
        int need=guard==EDGE_NEXT_LEVEL?2:guard==EDGE_RESTORE_VIEW?4:0;
        VERIFY(ok && e->nband-after==need,
               "边带 轴=%d 条件=%d，首笔补绘期望 %d、实得 %d，重复项额外 %d，再绑定期望 %d、实得 %d",
               axis,guard,4*want,after,duplicate,need,e->nband-after);
        return;
    }
    VERIFY(ok,"边带 轴=%d 条件=%d，首笔补绘期望 %d、实得 %d，索引 %llu，重复项额外 %d",
           axis,guard,4*want,e->nband,e->ni,duplicate);
}

static void grid_emission(void) {
    grid_emit_case(0,EDGE_REGULAR);
    for (int axis=1;axis<=2;axis++) for (int i=0;i<EDGE_LAST;i++) grid_emit_case(axis,i);
}

int main(void) {
    @autoreleasepool {
        alarm(120);
        setenv("DM_PRESENT_LINK", "0", 1); unsetenv("NXGAL_BE");
        mtl_init();
        REQUIRE(!g_m3);
        nvn_be_sub_begin();
        shared_ib();
        restart();
        grid_emission();
        nvn_be_drain();
    }
    if (failures) { printf("✗ t_nvn_draw_emit：%u / %u 项不过\n", failures, checks); return 1; }
    printf("✓ t_nvn_draw_emit：%u 项全过（共享索引缓冲覆盖、图元重启、扩展边带）\n", checks);
    return 0;
}
