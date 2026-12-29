// 颜色目标超像素存储上限：拆成两遍（D-R6AZ 第二步，12-28；included by nvn_mtl.m before rp_begin_ex_）
// apple6 及更老（不支持 Apple7 族）的 GPU 给一组颜色附件的片上存储只有 64 字节一个像素，超了 Metal 在建管线时直接中止进程
//   （iPhone12,1：「requires 112 bytes of pixel storage. This device supports 64 bytes.」）。这些 GPU 不在 Metal 4 族，一律走 Metal 3 后端（nvn_be.h），
//   本文件只在 Metal 3 上生效（px_split_on）。
// 拆法：这一遍的颜色槽按槽号顺序分两组，每组按每个目标最多 16 字节估、不超 64 字节（A 组前 4 个、B 组其余，≤ 8 个槽两组必够）。
//   - 管线：建管线时（px_rps / par_render）只建 A 组的那条：B 组的槽格式置 Invalid，片元函数不变（写到没挂的槽被丢弃，12-28 本机校验层实测）；
//     同时登记 B 组描述符，后台立刻建 B 组那条（px_pso_b 用时等它）。
//   - 遍：rp_begin_ex 定下要拆时，开遍前把深度 / 模板拷一份（载入时；清除则两遍都清）。enc_r_begin_pass 返回代录对象 PxSplitEnc：
//     每条调用转给 A 组编码器，同时原样记下；收到 endEncoding 时 A 结束，开 B 组编码器（B 组颜色槽 + 深度拷贝、存储丢弃），把记录原序重放一遍，
//     其中 setRenderPipelineState 换成登记的 B 组管线、可见性查询关掉（计数只来自 A），颜色存储动作只发给本组挂着的槽。
//   - 先后：Metal 3 全走一个 g_fence3。A 结束时更新它，B 重放的 waitForFence 在 A 之后编码，等的就是 A；之后的遍等 B，即等到两遍都完。
//   - 不两遍执行就不对的：着色器写内存（NvShader any_write）。片元入口声明了屏蔽写开关 S2A_NOWR（gal_spvx.c 文件头 ④）的，B 组管线的片元函数在 A 组同一组常量上
//     再把它特化成真（px_nowr_fn）：写与原子只在 A 遍发生、B 遍原子返回当前值；没有开关的旧库照两遍执行，记【红】一次点名（swrite_note）；多重采样 / 分层遍 / 深度与模板不同贴图——不拆、记【红】点名。
// 期望与判据见 graphics/nvn/tests/t_nvn_px_split.m（6 个颜色目标、深度跨遍载入、discard、混合、部分写掩码、裁剪，逐 texel 比；每编码器 ≤ 4 个目标由单测自己量）
#include <objc/runtime.h>
enum { PX_STORE_TARGET_MAX = 16, PX_STORE_LIMIT_MIN = 64 };   // 每个颜色目标按最大 16 字节估；上限按见到过的最小值 64 字节（格式表没核到之前，估大不估小）
// 受限档：不支持 Apple7 族（apple6 及更老，A13 及更早）。64 字节是那台 apple6 自己报的；格式表没核到之前每个目标按最大 16 字节估（只会估大）。
//   apple7 及以上和改前完全一样（全设备一律拆时全库 2199 款里 378 款受影响，apple7+ 至今 0 单超限报修）
static int g_px_store_fam_test = -1;   // 单测：1 = 当作支持 Apple7 族、0 = 当作 apple6 及更老；生产恒 -1（问 g_dev）
static int px_store_limited(void) {
    if (g_px_store_fam_test >= 0) return !g_px_store_fam_test;
    static int v = -1;
    if (v < 0) { if (!g_dev) return 1; v = ![g_dev supportsFamily:MTLGPUFamilyApple7]; }   // 设备还没建好（不会走到）按受限算，不缓存
    return v;
}
static int px_split_on(void) { return g_m3 && px_store_limited(); }
static int g_px_open;   // 开着的遍是拆开的（swrite_note 据此点名写内存的着色器）
static _Atomic uint64_t g_px_split_passes, g_px_split_psos, g_px_split_nob;   // 拆开的遍 / 建出 B 组的管线 / 重放时管线没登记 B 组（跳过）的次数
// 按槽号顺序分组：前面的放 A 组直到再放就超上限，其余放 B 组。回 1 = 要拆
static int px_split_masks(const MTLPixelFormat f[8], uint8_t *ma, uint8_t *mb) {
    unsigned used = 0; uint8_t a = 0, b = 0;
    for (int i = 0; i < 8; i++) {
        if (f[i] == MTLPixelFormatInvalid) continue;
        if (!b && used + PX_STORE_TARGET_MAX <= PX_STORE_LIMIT_MIN) { a |= (uint8_t)(1u << i); used += PX_STORE_TARGET_MAX; }
        else b |= (uint8_t)(1u << i);
    }
    *ma = a; *mb = b; return b != 0;
}

// ---------- 管线：A 组建出来，B 组登记、后台建 ----------
@interface PxB : NSObject { @public MTLRenderPipelineDescriptor *d; id<MTLRenderPipelineState> ps; dispatch_group_t g; int nowr; } @end
@implementation PxB @end
static char k_px_b;
enum { PX_NOWR_FC = 107 };   // 屏蔽写开关 S2A_NOWR 的函数常量号（gal_spvx.c NOWR_SPEC_ID；nvn_mtl.m nowr_fc 同号）
static int fc_has_index(NSDictionary<NSString *, MTLFunctionConstant *> *fc, NSUInteger idx);   // nvn_mtl.m（在本文件之后）
static _Atomic uint64_t g_px_nowr_fns;   // B 组管线用上屏蔽写开关的片元函数个数
// A 组的片元函数 f 在同一组常量上加 S2A_NOWR = 真重新特化（fn_spec 记下的库 / 入口名 / 常量值）。f 不是经 fn_spec 特化的、或入口没声明这个开关（旧库）→ nil
static id<MTLFunction> px_nowr_fn(id<MTLFunction> f) {
    NvFnSpec *r = f ? objc_getAssociatedObject(f, &k_fn_spec) : nil; if (!r) return nil;
    if (!fc_has_index([r->lib newFunctionWithName:r->name].functionConstantsDictionary, PX_NOWR_FC)) return nil;
    MTLFunctionConstantValues *cv = [r->cv copy]; bool on = true; [cv setConstantValue:&on type:MTLDataTypeBool atIndex:PX_NOWR_FC];
    NSError *e = nil; id<MTLFunction> g = [r->lib newFunctionWithName:r->name constantValues:cv error:&e];
    if (!g) MLOG("【红】 colour-target split: fragment %s with the write switch S2A_NOWR on does not specialize (%s): the second pass runs its writes again", r->name.UTF8String, e.localizedDescription.UTF8String);
    return g;
}
// d 超上限要拆：回 A 组描述符（副本），*b = B 组登记；不拆：回 d、*b = nil
static MTLRenderPipelineDescriptor *px_pso_a(MTLRenderPipelineDescriptor *d, PxB **b) {
    *b = nil;
    if (!d || !px_split_on()) return d;
    MTLPixelFormat f[8]; for (int i = 0; i < 8; i++) f[i] = d.colorAttachments[i].pixelFormat;
    uint8_t ma, mb; if (!px_split_masks(f, &ma, &mb)) return d;
    MTLRenderPipelineDescriptor *da = [d copy], *db = [d copy];
    for (int i = 0; i < 8; i++) {
        if (mb >> i & 1) { da.colorAttachments[i].pixelFormat = MTLPixelFormatInvalid; da.colorAttachments[i].blendingEnabled = NO; }
        if (ma >> i & 1) { db.colorAttachments[i].pixelFormat = MTLPixelFormatInvalid; db.colorAttachments[i].blendingEnabled = NO; }
    }
    PxB *o = [PxB new]; o->d = db; o->g = dispatch_group_create(); *b = o;
    return da;
}
static void px_pso_tag(id<MTLRenderPipelineState> ps, PxB *b) {
    if (!ps || !b) return;
    objc_setAssociatedObject(ps, &k_px_b, b, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    dispatch_group_async(b->g, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        id<MTLFunction> nf = px_nowr_fn(b->d.fragmentFunction);   // 写内存只在 A 遍（文件头）
        if (nf) { b->d.fragmentFunction = nf; b->nowr = 1; atomic_fetch_add(&g_px_nowr_fns, 1); }
        NSError *e = nil; id<MTLRenderPipelineState> p = [g_dev newRenderPipelineStateWithDescriptor:b->d error:&e];
        if (!p) MLOG("【红】 colour-target split: cannot build the second group's pipeline (vertex %s fragment %s): %s; its draws are left out of the second pass",
                     b->d.vertexFunction.name.UTF8String ?: "-", b->d.fragmentFunction.name.UTF8String ?: "-", e.localizedDescription.UTF8String);
        else atomic_fetch_add(&g_px_split_psos, 1);
        b->ps = p;
    });
}
// 建一条渲染管线（直接问设备的那些建法）：超上限就只建 A 组、登记 B 组
static id<MTLRenderPipelineState> px_rps(MTLRenderPipelineDescriptor *d, NSError **e) {
    PxB *b; MTLRenderPipelineDescriptor *x = px_pso_a(d, &b);
    id<MTLRenderPipelineState> ps = [g_dev newRenderPipelineStateWithDescriptor:x error:e];
    px_pso_tag(ps, b); return ps;
}
static id<MTLRenderPipelineState> px_pso_b(id<MTLRenderPipelineState> ps) {
    PxB *b = ps ? objc_getAssociatedObject(ps, &k_px_b) : nil; if (!b) return nil;
    int hr = s2a_core_hl_begin(); dispatch_group_wait(b->g, DISPATCH_TIME_FOREVER); s2a_core_hl_end(hr);   // hl:raw 等后台建 B 组管线（同 par 现建：在宿主锁外等）
    return b->ps;
}

// ---------- 遍：代录对象 ----------
// 调用里带指针参数的：按选择子认长度拷下来（对象数组另外持有）。认不出的停宿主点名，不静默丢
typedef struct { const char *sel; int ptr[3]; int count_arg, range_arg; size_t elem[3]; int objs[3]; } px_ptr_rule;   // ptr：指针参数下标（2 起），0 = 无；个数来自 count_arg 或 range_arg（NSRange.length）；bytes 规则 elem 0 = 长度就是字节数
static const px_ptr_rule k_px_ptr[] = {
    {"setVertexBytes:length:atIndex:", {2}, 3, 0, {1}, {0}}, {"setFragmentBytes:length:atIndex:", {2}, 3, 0, {1}, {0}},
    {"setObjectBytes:length:atIndex:", {2}, 3, 0, {1}, {0}}, {"setMeshBytes:length:atIndex:", {2}, 3, 0, {1}, {0}},
    {"setVertexBuffers:offsets:withRange:", {2, 3}, 0, 4, {sizeof(id), sizeof(NSUInteger)}, {1, 0}},
    {"setFragmentBuffers:offsets:withRange:", {2, 3}, 0, 4, {sizeof(id), sizeof(NSUInteger)}, {1, 0}},
    {"setObjectBuffers:offsets:withRange:", {2, 3}, 0, 4, {sizeof(id), sizeof(NSUInteger)}, {1, 0}},
    {"setMeshBuffers:offsets:withRange:", {2, 3}, 0, 4, {sizeof(id), sizeof(NSUInteger)}, {1, 0}},
    {"setVertexBuffers:offsets:attributeStrides:withRange:", {2, 3, 4}, 0, 5, {sizeof(id), sizeof(NSUInteger), sizeof(NSUInteger)}, {1, 0, 0}},
    {"setVertexTextures:withRange:", {2}, 0, 3, {sizeof(id)}, {1}}, {"setFragmentTextures:withRange:", {2}, 0, 3, {sizeof(id)}, {1}},
    {"setObjectTextures:withRange:", {2}, 0, 3, {sizeof(id)}, {1}}, {"setMeshTextures:withRange:", {2}, 0, 3, {sizeof(id)}, {1}},
    {"setVertexSamplerStates:withRange:", {2}, 0, 3, {sizeof(id)}, {1}}, {"setFragmentSamplerStates:withRange:", {2}, 0, 3, {sizeof(id)}, {1}},
    {"useResources:count:usage:stages:", {2}, 3, 0, {sizeof(id)}, {1}}, {"useResources:count:usage:", {2}, 3, 0, {sizeof(id)}, {1}},
    {"useHeaps:count:stages:", {2}, 3, 0, {sizeof(id)}, {1}}, {"useHeaps:count:", {2}, 3, 0, {sizeof(id)}, {1}},
    {"setViewports:count:", {2}, 3, 0, {sizeof(MTLViewport)}, {0}}, {"setScissorRects:count:", {2}, 3, 0, {sizeof(MTLScissorRect)}, {0}},
    {"memoryBarrierWithResources:count:afterStages:beforeStages:", {2}, 3, 0, {sizeof(id)}, {1}},
};
static int px_is_ptr_type(const char *t) { while (*t && strchr("rnNoORV", *t)) t++; return *t == '^' || *t == '*'; }
@interface PxSplitEnc : NSProxy { @public id a; MTLRenderPassDescriptor *db; uint8_t ma, mb, dcopy; NSMutableArray<NSInvocation *> *recs; NSMutableArray *keep; } @end
@implementation PxSplitEnc
- (NSMethodSignature *)methodSignatureForSelector:(SEL)s { return [a methodSignatureForSelector:s]; }
- (BOOL)respondsToSelector:(SEL)s { return [a respondsToSelector:s]; }
- (BOOL)conformsToProtocol:(Protocol *)p { return [a conformsToProtocol:p]; }
- (BOOL)isKindOfClass:(Class)c { return [a isKindOfClass:c]; }
- (NSInvocation *)copyRec:(NSInvocation *)inv {
    NSMethodSignature *sig = inv.methodSignature; NSInvocation *r = [NSInvocation invocationWithMethodSignature:sig]; r.selector = inv.selector;
    const char *name = sel_getName(inv.selector); const px_ptr_rule *rule = NULL;
    for (size_t k = 0; k < sizeof k_px_ptr / sizeof k_px_ptr[0]; k++) if (!strcmp(k_px_ptr[k].sel, name)) { rule = &k_px_ptr[k]; break; }
    for (NSUInteger i = 2; i < sig.numberOfArguments; i++) {
        NSUInteger sz = 0; NSGetSizeAndAlignment([sig getArgumentTypeAtIndex:i], &sz, NULL);
        uint8_t buf[64]; if (sz > sizeof buf) MDIE("colour-target split: -%s argument %lu is %lu bytes", name, (unsigned long)i, (unsigned long)sz);
        [inv getArgument:buf atIndex:i];
        if (px_is_ptr_type([sig getArgumentTypeAtIndex:i])) {
            int slot = -1; for (int k = 0; rule && k < 3; k++) if (rule->ptr[k] == (int)i) slot = k;
            if (slot < 0) MDIE("colour-target split: the stand-in encoder does not know how long the pointer argument %lu of -%s is (add it to k_px_ptr)", (unsigned long)i, name);
            NSUInteger n = 0;
            if (rule->count_arg) [inv getArgument:&n atIndex:(NSInteger)rule->count_arg];
            else { NSRange rg; [inv getArgument:&rg atIndex:(NSInteger)rule->range_arg]; n = rg.length; }
            const void *src; memcpy(&src, buf, sizeof src);
            NSMutableData *copy = [NSMutableData dataWithBytes:src length:src ? n * rule->elem[slot] : 0]; [keep addObject:copy];
            if (rule->objs[slot] && src) for (NSUInteger j = 0; j < n; j++) { __unsafe_unretained id o = ((__unsafe_unretained id *)src)[j]; if (o) [keep addObject:o]; }
            void *dst = src ? copy.mutableBytes : NULL; memcpy(buf, &dst, sizeof dst);
        }
        [r setArgument:buf atIndex:i];
    }
    [r retainArguments];
    return r;
}
- (void)forwardInvocation:(NSInvocation *)inv {
    SEL s = inv.selector;
    if (s == @selector(endEncoding)) { [self finish]; return; }
    if (strcmp(inv.methodSignature.methodReturnType, "v")) { [inv invokeWithTarget:a]; return; }   // 读取（label、device…）：只问 A，不记
    [recs addObject:[self copyRec:inv]];
    if (s == @selector(setColorStoreAction:atIndex:) || s == @selector(setColorStoreActionOptions:atIndex:)) {
        NSUInteger i = 0; [inv getArgument:&i atIndex:3]; if (i >= 8 || !(ma >> i & 1)) return;   // 不在 A 组的槽：A 没挂它
    }
    [inv invokeWithTarget:a];
}
- (void)finish {
    [a endEncoding]; a = nil;
    id<MTLRenderCommandEncoder> b = [g_cb renderCommandEncoderWithDescriptor:db];
    int skip = 0, dset = 0, sset = 0;   // 深度 / 模板拷贝的存储动作留到这里定（编码器开时定下的不许再改）
    for (NSInvocation *r in recs) {
        SEL s = r.selector;
        if (s == @selector(setRenderPipelineState:)) {
            __unsafe_unretained id<MTLRenderPipelineState> p = nil; [r getArgument:&p atIndex:2];
            id<MTLRenderPipelineState> pb = px_pso_b(p);
            if (!pb) { skip = 1; uint64_t n = atomic_fetch_add(&g_px_split_nob, 1) + 1;
                if (n <= 4 || !(n & (n - 1))) MLOG("【红】 colour-target split: a pipeline used in a split pass has no second-group pipeline (it was built outside px_rps / par_render): its draws are left out of the second pass (%llu so far)", (unsigned long long)n);
                continue; }
            skip = 0; [b setRenderPipelineState:pb]; continue;
        }
        const char *name = sel_getName(s);
        if (skip && !strncmp(name, "draw", 4)) continue;
        if (s == @selector(setVisibilityResultMode:offset:)) { [b setVisibilityResultMode:MTLVisibilityResultModeDisabled offset:0]; continue; }   // 计数只来自 A
        if (s == @selector(setColorStoreAction:atIndex:) || s == @selector(setColorStoreActionOptions:atIndex:)) {
            NSUInteger i = 0; [r getArgument:&i atIndex:3]; if (i >= 8 || !(mb >> i & 1)) continue;
        }
        if (dcopy && s == @selector(setDepthStoreAction:)) { if (db.depthAttachment.texture) [b setDepthStoreAction:MTLStoreActionDontCare]; dset = 1; continue; }   // B 的深度是拷贝：不写回
        if (dcopy && s == @selector(setStencilStoreAction:)) { if (db.stencilAttachment.texture) [b setStencilStoreAction:MTLStoreActionDontCare]; sset = 1; continue; }
        [r invokeWithTarget:b];
    }
    if (dcopy && db.depthAttachment.texture && !dset) [b setDepthStoreAction:MTLStoreActionDontCare];
    if (dcopy && db.stencilAttachment.texture && !sset) [b setStencilStoreAction:MTLStoreActionDontCare];
    [b endEncoding]; g_px_open = 0;
    recs = nil; keep = nil; db = nil;
}
@end

// rp_begin_ex 定下的这一遍怎么拆（enc_r_begin_pass 取走）
static struct { int on; uint8_t ma, mb; id<MTLTexture> dcopy; MTLLoadAction dload, sload; } g_px_pend;
static id<MTLTexture> g_px_dtex;   // 深度拷贝（按格式 / 尺寸留一张复用）
// rp_begin_ex：描述符定好、拷贝编码器还开着时调。要拆就定组、把要载入的深度 / 模板拷一份；回 1 = 这一遍要拆
static int px_split_prepare(MTLRenderPassDescriptor *pd) {
    g_px_pend.on = 0;
    if (!px_split_on()) return 0;
    MTLPixelFormat f[8]; for (int i = 0; i < 8; i++) f[i] = pd.colorAttachments[i].texture ? pd.colorAttachments[i].texture.pixelFormat : MTLPixelFormatInvalid;
    uint8_t ma, mb; if (!px_split_masks(f, &ma, &mb)) return 0;
    id<MTLTexture> dt = pd.depthAttachment.texture, st = pd.stencilAttachment.texture, ds = dt ? dt : st;
    const char *no = NULL;
    for (int i = 0; i < 8 && !no; i++) if (pd.colorAttachments[i].texture && pd.colorAttachments[i].texture.sampleCount > 1) no = "multisampled";
    if (!no && pd.renderTargetArrayLength > 1) no = "layered";
    if (!no && dt && st && dt != st) no = "depth and stencil in different textures";
    if (!no && ds && ds.sampleCount > 1) no = "multisampled depth";
    if (no) { static int n; if (n++ < 4) MLOG("【红】 colour-target split: this pass (%s) is not split; its %d colour targets may exceed the GPU's pixel storage", no, __builtin_popcount(ma | mb)); return 0; }
    g_px_pend.ma = ma; g_px_pend.mb = mb; g_px_pend.dcopy = nil;
    MTLLoadAction dl = dt ? pd.depthAttachment.loadAction : MTLLoadActionDontCare, sl = st ? pd.stencilAttachment.loadAction : MTLLoadActionDontCare;
    g_px_pend.dload = dl; g_px_pend.sload = sl;
    if (ds) {
        NSUInteger lv = dt ? pd.depthAttachment.level : pd.stencilAttachment.level, sc = dt ? pd.depthAttachment.slice : pd.stencilAttachment.slice;
        NSUInteger w = mip_extent(ds.width, lv), h = mip_extent(ds.height, lv);
        if (!g_px_dtex || g_px_dtex.pixelFormat != ds.pixelFormat || g_px_dtex.width != w || g_px_dtex.height != h) {
            MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:ds.pixelFormat width:w height:h mipmapped:NO];
            td.usage = MTLTextureUsageRenderTarget; td.storageMode = MTLStorageModePrivate;
            id<MTLTexture> t = [g_dev newTextureWithDescriptor:td];
            if (!t) { MLOG("【红】 colour-target split: cannot make the %lux%lu depth copy: pass not split", (unsigned long)w, (unsigned long)h); return 0; }
            if (g_px_dtex) defer_obj_release(g_px_dtex);
            res_add(t); g_px_dtex = t;
        }
        g_px_pend.dcopy = g_px_dtex;
        // 载入（或不管）的平面：B 遍要看到和 A 遍开头一样的深度 / 模板，拷一份（整个 2D 平面，组合格式两个平面一起拷）。都是清除就不拷
        if (dl != MTLLoadActionClear || sl != MTLLoadActionClear)
            enc_b_copy_texture(blit(), ds, sc, lv, MTLOriginMake(0, 0, 0), MTLSizeMake(w, h, 1), g_px_dtex, 0, 0, MTLOriginMake(0, 0, 0));
    }
    g_px_pend.on = 1;
    return 1;
}
// enc_r_begin_pass（Metal 3）：要拆就开 A 组编码器、回代录对象
static id px_split_begin(MTLRenderPassDescriptor *d) {
    g_px_pend.on = 0;
    MTLRenderPassDescriptor *da = [d copy], *db = [d copy];
    for (int i = 0; i < 8; i++) {
        if (g_px_pend.mb >> i & 1) da.colorAttachments[i].texture = nil;
        if (g_px_pend.ma >> i & 1) db.colorAttachments[i].texture = nil;
    }
    if (g_px_pend.dcopy) {
        if (db.depthAttachment.texture) { db.depthAttachment.texture = g_px_pend.dcopy; db.depthAttachment.level = 0; db.depthAttachment.slice = 0;
            db.depthAttachment.loadAction = g_px_pend.dload == MTLLoadActionClear ? MTLLoadActionClear : MTLLoadActionLoad; db.depthAttachment.storeAction = MTLStoreActionUnknown; }
        if (db.stencilAttachment.texture) { db.stencilAttachment.texture = g_px_pend.dcopy; db.stencilAttachment.level = 0; db.stencilAttachment.slice = 0;
            db.stencilAttachment.loadAction = g_px_pend.sload == MTLLoadActionClear ? MTLLoadActionClear : MTLLoadActionLoad; db.stencilAttachment.storeAction = MTLStoreActionUnknown; }
    }
    for (NSUInteger i = 0; i < 4; i++) db.sampleBufferAttachments[i].sampleBuffer = nil;   // 剖析的采样点只记在 A 上
    PxSplitEnc *p = [PxSplitEnc alloc];
    p->a = [g_cb renderCommandEncoderWithDescriptor:da]; p->db = db; p->ma = g_px_pend.ma; p->mb = g_px_pend.mb; p->dcopy = g_px_pend.dcopy != nil;
    p->recs = [NSMutableArray array]; p->keep = [NSMutableArray array]; g_px_open = 1;
    uint64_t n = atomic_fetch_add(&g_px_split_passes, 1) + 1;
    if (n <= 4 || !(n & (n - 1)))
        MLOG("colour-target split: a pass with %d colour targets drawn as two passes (%d + %d) to stay within the 64-byte pixel storage of GPUs older than Apple7 (%llu so far)",
             __builtin_popcount(g_px_pend.ma | g_px_pend.mb), __builtin_popcount(g_px_pend.ma), __builtin_popcount(g_px_pend.mb), (unsigned long long)n);
    return p;
}
