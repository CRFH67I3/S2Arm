// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 分层通道层号回绕（NVN 硬件语义，nvk_layer_wrap.h）：真实 rp_state + rp_draw + rp_buf + Vulkan 后端，画进 32 层 3D 贴图再逐层读回。
//   顶点着色器 layer_wrap.vert：gl_Layer = gl_InstanceIndex + 1（32 个实例写 1..32，第 32 层越界）；
//   片元着色器 layer_wrap.frag（spirv-as）：把读到的 BuiltIn Layer 原值写进 R 通道。
//   期望值按真机语义手算：32 层附件（depth=32）上 NVN 硬件把越界层号 32 回绕进第 0 层、片元读到的仍是 32：
//     第 0 层 = 32；第 1..31 层 = 1..31（各层只被一个实例写，清屏值 -1 只留在没被任何实例写到的层——回绕对了就没有这种层）。
//   没有回绕时（main）：第 0 层停在清屏值 -1（Vulkan 丢弃越界层；llvmpipe 实测还会把越界层压到最后一层盖掉 31）→ 本用例红。
//   第二个参数 0：顶点着色器换成 layer_wrap0.vert（gl_Layer = 0..31，全在范围内，另带位置 0..2 的用户输出），
//     期望第 l 层 = l（第 0 层 = 0）：片元读到的必须是写进去的原值，「读到 0 就当 D」的补偿在这里会把第 0 层读成 32 → 红。
#include "rp_exec.h"
#include "vk_die.h"
#include "replay_pass_barrier_fixture.h"
#include "replay_single_layer_fixture.h"
#include "rp_state.h"
#include "rp_res.h"
#include "replay_view_track_fixture.h"
#include "rp_shader.h"
#include "nvn_unimpl.h"
#include "nvn_dirty.h"
#include "nvn_refl.h"
#include "vk_device.h"
#include "nvn_plat_vk.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdatomic.h>
#include <stdalign.h>
#include <time.h>
static nvn_gpu_err err;
#define REQUIRE(x) do { if(!(x)){fprintf(stderr,"assertion failed line %d: %s rc=%d why=%s\n",__LINE__,#x,err.rc.code,err.why);exit(2);} } while(0)
#define GPU(x) REQUIRE(nvn_gpu_ok(x))
const char *const *nvn_plat_vk_instance_exts(uint32_t *n){*n=0;return NULL;}
VkResult nvn_plat_vk_surface_create(VkInstance i,void *w,VkSurfaceKHR *s){(void)i;(void)w;*s=VK_NULL_HANDLE;return VK_ERROR_EXTENSION_NOT_PRESENT;}
int nvn_plat_window_size(void *w,uint32_t *x,uint32_t *y){(void)w;(void)x;(void)y;return 0;}
void nvn_plat_safepoint(void){}
int nvn_plat_flag(const char *n,int d){(void)n;return d;}
#include "../s2a_test_log.h"
void nvn_plat_log(int l,const char *c,const char *s){(void)l;s2a_test_logf("[%s] %s\n",c?c:"",s?s:"");}
const char *nvn_plat_dir(int which) { (void)which; return NULL; }
static void done(void *u,const nvn_gpu_done *d){(void)u;(void)d;}
void rp_buf_reset(void);
static nvn_gpu_buf buffer(uint64_t bytes,const void *data){nvn_gpu_buf b=NULL;GPU(nvn_gpu_buf_create(bytes,NVN_GPU_MEM_SHARED,data,&b,&err));return b;}
static nvn_gpu_shader shader(const char *dir,const char *name,nvn_gpu_stage stage,const nvn_gpu_layout *layout){
 char path[1024];REQUIRE(snprintf(path,sizeof path,"%s/%s.spv",dir,name)<(int)sizeof path);
 FILE *f=fopen(path,"rb");REQUIRE(f);REQUIRE(!fseek(f,0,SEEK_END));long n=ftell(f);REQUIRE(n>0);rewind(f);
 void *data=malloc((size_t)n);REQUIRE(data);REQUIRE(fread(data,1,(size_t)n,f)==(size_t)n);fclose(f);
 nvn_gpu_shader_src s={0};s.stage=stage;s.kind=NVN_GPU_BLOB_SPIRV;s.entry="main";s.blob=data;s.bytes=(size_t)n;s.layout=layout;
 nvn_gpu_shader h=NULL;GPU(nvn_gpu_shader_load(&s,&h,&err));free(data);return h;}
int g_s2a_logfd=2,s2a_nvn_rast_flip;
enum { W = 4, H = 4, L = 32 };   // 32 层 3D 颜色附件，每层 4x4 RGBA32F
static struct rp_prog prog, *cur; static p_set_rt target; static tex_t target_tex;
static nvn_gpu_view target_view; static nvn_gpu_cmd active;
static uint64_t serial=1; static int pass_open;
uint64_t nvn_ga2ca(uint64_t a){return a;}
int nvn_dpool_base(const void *p,int t){(void)p;(void)t;return 0;}
const prog_t *nvn_prog_snap_get(uint64_t s,uint8_t k[6][8],uint8_t *o,uint8_t t[6]){(void)s;(void)k;(void)o;(void)t;return NULL;}
int rp_shader_resolve(const struct rp_shader_req *q,const struct rp_prog **o){(void)q;*o=cur;return 0;}
int rp_shader_resolve_compute(const struct rp_prog **out) { *out = NULL; return -1; }
int rp_depth_zero(void){return 0;}int rp_origin_lower_left(void){return 1;}
uint64_t rp_frame(void){return 1;}
void rp_perf_add(int i,uint64_t n){(void)i;(void)n;}uint64_t rp_seg_serial(void){return serial;}
int rp_sub_defer(void (*fn)(void *arg, int ok), void *arg) { (void)fn; (void)arg; return 0; }
uint64_t rp_sub_serial(void){return serial;}uint64_t rp_sub_fence(void){return 1;}
int rp_fence_done(uint64_t f){(void)f;return 1;}
nvn_gpu_cmd rp_xfer_cmd(uint64_t *last){rp_pass_flush(active);*last=serial;return active;}
void rp_occl_draw(nvn_gpu_cmd c){(void)c;}
int rp_post_gpu_write(uint64_t a,uint64_t n){(void)a;(void)n;return 0;}
static alignas(4096) unsigned char dummy_pool[4096];
int rp_pool_find(uint64_t a,uint64_t n,const uint8_t **m,uint64_t *s){(void)a;(void)n;if(m)*m=dummy_pool;if(s)*s=sizeof dummy_pool;return 0;}
size_t nvn_dirty_page_size(void){return 4096;}uint64_t nvn_dirty_now(void){return 1;}
uint64_t nvn_dirty_mapping_generation(void){return 1;}int nvn_dirty_tracking_unreliable(void){return 1;}
const void *nvn_dirty_span(const void *a,size_t n){(void)a;(void)n;return NULL;}
long nvn_dirty_page_gens(const void *s,const void *a,size_t l,uint64_t *g,size_t n){(void)s;(void)a;(void)l;(void)g;(void)n;return -1;}
#include "replay_single_page_fixture.h"
int nvn_dirty_log_open(const void *s, uint64_t *i, uint64_t *c) { (void)s; (void)i; (void)c; return 0; }
int nvn_dirty_log_read(const void *s, uint64_t i, uint64_t *c, void (*f)(void *, uintptr_t, uintptr_t), void *u) { (void)s; (void)i; (void)c; (void)f; (void)u; return 0; }
int nvn_dirty_page_armed(const void *s, const void *a) { (void)s; (void)a; return 0; }
void nvn_dirty_protect(const void *a,size_t n){(void)a;(void)n;}
void rp_view_pin_begin(void){}void rp_view_pin_end(void){}
nvn_gpu_view rp_view_by_id(int i,nvn_gpu_cmd c,tex_t *t){(void)i;(void)c;if (t) memset(t, 0, sizeof *t);return NULL;}
nvn_gpu_view rp_view_for(const tex_t *t, const view_t *v, nvn_gpu_cmd c) { (void)t; (void)v; (void)c; return NULL; }
uint32_t rp_storage_srgb_alias(uint32_t f) { (void)f; return 0; }
nvn_gpu_view rp_view_by_id_decl(int i,uint8_t t,uint8_t k,int e,nvn_gpu_cmd c,tex_t *o){(void)i;(void)t;(void)k;(void)e;(void)c;if (o) memset(o, 0, sizeof *o);return NULL;}
nvn_gpu_view rp_view_by_ubo_handle_decl(int i,uint8_t t,uint8_t k,nvn_gpu_cmd c,tex_t *o){return rp_view_by_id_decl(i,t,k,0,c,o);}
void rp_decl_probe_begin(void){} int rp_decl_probe_end(void){return 0;}
nvn_gpu_pool_table rp_pool_table(nvn_gpu_cmd c,int samp,int base,uint32_t n,uint8_t dtt,uint8_t dcls,const char **why){(void)c;(void)samp;(void)base;(void)n;(void)dtt;(void)dcls;if(why)*why="pool_table_unresolved";return NULL;}
nvn_gpu_buf rp_pool_mark_buf(void){return NULL;} void rp_pool_unmarked_note(void){}
nvn_gpu_samp rp_samp_by_id(int i){(void)i;return NULL;}
nvn_gpu_samp rp_samp_for_tex(int sid,int tid){(void)tid;return rp_samp_by_id(sid);}
nvn_gpu_samp rp_samp_or_default(int sid, int tid) { return rp_samp_for_tex(sid, tid); }
nvn_gpu_samp rp_samp_for_const_handle(int sid,int tid,int pb,int pn){(void)pb;(void)pn;return rp_samp_for_tex(sid,tid);}
nvn_gpu_samp rp_sampler_for_query(void) { return NULL; }
uint32_t rp_fmt_caps(uint32_t f){return nvn_gpu_format_caps(f);}
int rp_tex_snap_by_id(int i,tex_t *t,view_t *v,int *h){(void)i;(void)t;(void)v;(void)h;return 0;}
uint64_t rp_tex_reg_gen(void){return 1;}uint64_t rp_tex_fact_sig(const uint64_t *h,int n,int b,int c){(void)h;(void)n;(void)b;(void)c;return 0;}
void rp_tex_mark_gpu_written(const tex_t *t){(void)t;}int rp_tex_debug_state(uint64_t s){(void)s;return 0;}
nvn_gpu_tex rp_tex_backend_by_serial(uint64_t s){(void)s;return NULL;}
const p_set_rt *rp_pass_target(void){return &target;}int rp_pass_slot_attached(int i){return i==0;}
void rp_pass_slot_size(int i,uint32_t *w,uint32_t *h){(void)i;*w=W;*h=H;}void rp_pass_noatt_size(uint32_t *w,uint32_t *h){(void)w;(void)h;}void rp_pass_note_draw(int d){(void)d;}
int rp_pass_parked(void){return 0;}void rp_pass_prepare_draw(nvn_gpu_cmd c,uint32_t color_write_mask){(void)c;(void)color_write_mask;} void rp_pass_want_layered(nvn_gpu_cmd c, int layered) { (void)c; (void)layered; }void rp_pass_land_reads(nvn_gpu_cmd c,const rp_pass_read *ts,int n){(void)c;(void)ts;(void)n;}
void rp_pass_force_feedback(void) {}
// 通道：1 个 3D 颜色附件，整张 32 层（layers=32），清屏 -1（没被任何实例写到的层留着它）
static void pass(nvn_gpu_cmd c,int clear){nvn_gpu_pass_desc p={0};p.ncolor=1;p.color[0].view=target_view;p.color[0].load=clear?NVN_GPU_LOAD_CLEAR:NVN_GPU_LOAD_LOAD;p.color[0].store=NVN_GPU_STORE_STORE;for(int i=0;i<4;i++)p.color[0].clear.f[i]=-1.0f;p.w=W;p.h=H;p.layers=L;nvn_gpu_pass_begin(c,&p);pass_open=1;}
int rp_pass_begin(nvn_gpu_cmd c){if(!pass_open)pass(c,0);return 1;}void rp_pass_flush(nvn_gpu_cmd c){if(pass_open){nvn_gpu_pass_end(c);pass_open=0;}}
void rp_pass_flush_for(nvn_gpu_cmd c,const tex_t*const*texs,int ntex,const uint64_t*spans,int nspan,const rp_pass_read*reads,int nread){(void)texs;(void)ntex;(void)spans;(void)nspan;(void)reads;(void)nread;rp_pass_flush(c);}
static void use(struct rp_prog *p){cur=p;rp_pso_dirty=1;for(int i=0;i<6;i++)rp_args_dirty[i]=1;}
static nvn_gpu_cmd seg(void){GPU(nvn_gpu_cmd_begin(NULL,&active,&err));serial++;pass_open=0;return active;}
int main(int argc,char **argv){
 if(argc!=3||(strcmp(argv[2],"0")&&strcmp(argv[2],"1")))return 2;
 const int base=argv[2][0]-'0';   // 1：写 instance+1（第 32 个越界回绕进第 0 层）；0：写 instance（全在范围内）
 struct s2a_vk_device d;char why[256];
 if(s2a_vk_device_create(&d,why,sizeof why)){fprintf(stderr,"%s\n",why);return 2;}
 printf("device: %s\n",d.properties.deviceName);
 nvn_gpu_open_desc od={0};od.host_device=&d;od.app_label="real-replay-layer-wrap";GPU(nvn_gpu_open(&od,&err));
 const char *dir=argv[1];
 memset(&prog,0,sizeof prog);
 prog.sh[0]=shader(dir,base?"layer_wrap.vert":"layer_wrap0.vert",NVN_GPU_SH_VS,NULL);
 prog.sh[1]=shader(dir,"layer_wrap.frag",NVN_GPU_SH_FS,NULL);
 prog.attr_mask=0;prog.color_out_mask=15;prog.layer_out=1;   // 顶点阶段写 BuiltIn Layer：回放按分层通道画，管线描述带 3D 附件层数
 nvn_gpu_tex_desc td={0};td.d.target=NVN_TEXTURE_TARGET_3D;td.d.format=NVN_FORMAT_RGBA32F;td.d.width=W;td.d.height=H;td.d.depth=L;td.d.levels=1;td.usage=NVN_GPU_TEX_RENDER;
 nvn_gpu_tex tex=NULL;GPU(nvn_gpu_tex_create(&td,&tex,&err));
 // 分层通道的附件视图：回放 rp_pass.c att_view_n 同款——起点 0、取满 32 层的 2D 阵列视图（3D 贴图要 2D_ARRAY_COMPATIBLE）
 view_t av;memset(&av,0,sizeof av);av.set_levels=1;av.nlevels=1;av.set_layers=1;av.nlayers=L;av.set_target=1;av.target=NVN_TEXTURE_TARGET_2D_ARRAY;
 GPU(nvn_gpu_view_create(tex,&av,&target_view,&err));
 memset(&target_tex,0,sizeof target_tex);target_tex.d=td.d;target_tex.serial=1;memset(&target,0,sizeof target);target.n=1;target.color[0]=&target_tex;
 rp_state_reset();rp_draw_reset();nvn_unimpl_reset();
 rp_S.nattr=0;rp_S.nstream=0;rp_S.color.logic_op=3;rp_S.chmask.mask=15;rp_S.poly.mode=NVN_POLYGON_MODE_FILL;
 // 一段：清屏 -1 → 画 3 个顶点的全屏三角形 × 32 个实例 → 等栅栏
 nvn_gpu_cmd c=seg();pass(c,1);use(&prog);
 {p_draw a={0};a.prim=4;a.first=0;a.count=3;a.instances=L;rp_draw(c,&a,NULL,&a);}
 rp_pass_flush(c);
 nvn_gpu_rc rc=nvn_gpu_cmd_commit(c,serial,done,NULL,&err);if(!nvn_gpu_ok(rc)){fprintf(stderr,"FAIL draw: rc=%d why=%s\n",err.rc.code,err.why);return 2;}
 GPU(nvn_gpu_fence_wait(serial,5000000000ull,&err));
 // 读回：每层 4x4 RGBA32F 拷进缓冲（行距 4×16=64 字节，整层 1024 字节）
 enum { LAYER_BYTES = W * H * 16 };
 nvn_gpu_buf pb=buffer((uint64_t)L * LAYER_BYTES,NULL);
 c=seg();for(uint32_t l=0;l<L;l++)nvn_gpu_copy_tex_buf(c,tex,0,l,NULL,pb,(uint64_t)l*LAYER_BYTES,(uint64_t)W*16,LAYER_BYTES);
 rc=nvn_gpu_cmd_commit(c,serial,done,NULL,&err);if(!nvn_gpu_ok(rc)){fprintf(stderr,"FAIL readback: rc=%d why=%s\n",err.rc.code,err.why);return 2;}
 GPU(nvn_gpu_fence_wait(serial,5000000000ull,&err));
 const float *q=(const float *)(const void *)nvn_gpu_buf_cpu(pb);
 unsigned bad=0;
 for(uint32_t l=0;l<L;l++){
  // 整层 4x4 都应是同一个值：写 instance+1 时第 0 层 = 32（回绕、片元读原值），其余第 l 层 = l；写 instance 时第 l 层 = l
  const float want=(float)(base&&l==0?L:l);
  for(uint32_t p=0;p<W*H;p++){const float got=q[(size_t)l*W*H*4+p*4];
   if(got!=want){if(bad<8)fprintf(stderr,"FAIL layer %u pixel %u = %g, want %g\n",l,p,got,want);bad++;break;}}
 }
 const float l0=q[0],l1=q[(size_t)LAYER_BYTES/4],l31=q[(size_t)31*LAYER_BYTES/4];
 // 退出前关后端：nvn_gpu_close 等后台线程（缺 BC 的设备上 BC 解码管线预热线程还在驱动里建计算管线）收完再拆设备。
 //   原先直接 return，进程退出时预热线程仍在 vkCreateComputePipelines 里、设备已被拆：no_bc 模拟档偶发段错误 /「Invalid device」中止（12-27 CI 两次）
 rp_draw_reset();rp_buf_reset();nvn_gpu_shader_release(prog.sh[0]);nvn_gpu_shader_release(prog.sh[1]);nvn_gpu_buf_release(pb,NULL,NULL);
 nvn_gpu_view_release(target_view);nvn_gpu_tex_release(tex);
 GPU(nvn_gpu_close(S2A_TEST_FENCE_NS,&err));REQUIRE(!s2a_vk_device_destroy(&d,1));
 if(bad){fprintf(stderr,"FAIL layer wrap: %u of %u layers wrong\n",bad,L);return 1;}
 printf("PASS layer wrap: layer0=%g layer1=%g layer31=%g (32 instances gl_Layer=instance+%d into %u layers)\n",l0,l1,l31,base,L);
 return 0;
}
