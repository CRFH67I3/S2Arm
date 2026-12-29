// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 复用回放替身，刻意把提交和完成分开。事件值不能提前写回，已排队的信号却必须能唤醒队列。
#define nvn_gpu_fence_wait fixture_fence_wait
#define nvn_gpu_cmd_commit fixture_commit
#define nvn_plat_flag fixture_flag
#define main replay_other_tests_main
#include "t_nvn_replay.c"
#undef main
#undef nvn_plat_flag
#undef nvn_gpu_cmd_commit
#undef nvn_gpu_fence_wait
static int g_xq_chunks;
static int g_xq_cpu_gate_test = -1;
int nvn_plat_flag(const char *name, int dflt) {
    if (!strcmp(name, "nvk_par_chunks")) return g_xq_chunks;
    if (!strcmp(name, "nvk_xq_cpu_gate") && g_xq_cpu_gate_test >= 0) return g_xq_cpu_gate_test;
    return fixture_flag(name, dflt);
}
#include "rp_rec.h"

// HLE 入口直接取自 hle_nvn.c（nvn_replay.mk），不接异步提交线程或 GL 队列。
static pthread_mutex_t submit_mu = PTHREAD_MUTEX_INITIALIZER;
static void xq_lock(void) { pthread_mutex_lock(&submit_mu); }
static void xq_unlock(void) { pthread_mutex_unlock(&submit_mu); }
static void aq_sync_drain_if_deferred(const void *s) { (void)s; }
static void nvn_sync_dropped_note(void) {}
static void sync_ext_queue_wait(const sync_t *s) { (void)s; }
static int sync_ext_wait(const sync_t *s, uint64_t ns, int *ext) { (void)s; (void)ns; return *ext = 0; }
static uint64_t g_nvn_qws_n, g_nvn_qws_unfenced;
static _Atomic uint64_t g_syncwait_blocks;
#define LOG(...) ((void)0)
#define NVN(name, ret, ...) static ret h_##name(__VA_ARGS__)
#include "rp_xqueue_hle.inc"
#undef NVN
#undef LOG

static NVNqueue qa, qb, qc;
static void event(stream *s, volatile uint32_t *p, uint32_t mode, uint32_t v) {
    uint8_t *a = put(s, OP_SIGNAL_EVENT, 16);
    memcpy(a, &p, 8);
    memcpy(a + 8, &mode, 4);
    memcpy(a + 12, &v, 4);
}
static void submit(void *q, stream *s) {
    uint64_t h = (uintptr_t)s->b;
    nvn_be_submit(q, &h, 1);
}
static void t_order(void) {
    volatile uint32_t gate = 0, tail = 0;
    stream a = {0}, b = {0}, c = {0};
    event(&a, &gate, NVN_EV_WAIT, 7);
    event(&a, &tail, 1, 1);
    end(&a);
    event(&b, &gate, 0, 7);
    end(&b);
    event(&c, &gate, NVN_EV_WAIT, 7);
    event(&c, &tail, 1, 2);
    end(&c);
    nvn_be_event_gpu_recorded(&gate);
    submit(&qa, &a);
    CHECK(nvn_be_xq_any());
    CHECK(rp_S.patch_size == 3);   // 本局第一笔就停靠，外层仍应保留 NVN 初值。
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(tail == 0);
    int before = g_main_commits;
    submit(&qb, &b);
    CHECK(!nvn_be_xq_any() && g_main_commits == before + 2);
    submit(&qc, &c);
    CHECK(!nvn_be_xq_any() && gate == 0 && tail == 0);
    fake_complete_first(1);
    CHECK(gate == 7 && tail == 0);
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(tail == 3);
}

void rp_prefix_test_rc(int *skip, int *active, uint32_t *npend, uint32_t *occ_n);
static void branch_to(stream *s, uint32_t op, stream *dst) {
    uint64_t h = (uintptr_t)dst->b;
    memcpy(put(s, op, 8), &h, 8);
}
// 在恢复段交给后端时观察 A。返回调用方后，应当看到 B 的状态。
static int watch_resume, saw_resume;
nvn_gpu_rc nvn_gpu_cmd_commit(nvn_gpu_cmd c, uint64_t signal, nvn_gpu_done_fn done, void *u, nvn_gpu_err *err) {
    if (watch_resume && !c->is_pre && ++saw_resume == 2) {
        int skip, active; uint32_t np, occ;
        rp_prefix_test_rc(&skip, &active, &np, &occ);
        CHECK(skip && active && np == 1 && rp_occl_active());
        CHECK(rp_S.alpha_ref == 0.25f && rp_R.sc.w == 16 && rp_S.rast_discard);
        CHECK(rp_pass_slot_tex(0) && rp_pass_slot_tex(0)->serial == g_qrt.serial);
    }
    return fixture_commit(c, signal, done, u, err);
}
static void check_graphics(void) {
    int skip, active; uint32_t np, occ;
    rp_prefix_test_rc(&skip, &active, &np, &occ);
    CHECK(!skip && !active && !np && !rp_occl_active());
    CHECK(rp_S.alpha_ref == 0.75f && rp_R.sc.w == 32 && !rp_S.rast_discard);
    CHECK(rp_pass_slot_tex(0) && rp_pass_slot_tex(0)->serial == 202);
}
static void t_nested(void) {
    pass_fresh();
    g_rcond = 1; g_tick = 123;
    stream a = {0}, call = {0}, inner = {0}, jump = {0}, last = {0}, b = {0};
    uint64_t ts[4] = {0};
    volatile uint32_t gate = UINT32_MAX - 1, mark = 0;
    tex_t other = mk_tex(202, 0, NVN_FORMAT_RGBA8, 64, 36, 1, 0);
    put_set_rt(&b, &other, NULL);
    ((p_scissor *)put(&b, OP_SCISSOR, sizeof(p_scissor)))->w = 32;
    ((p_alpha_ref *)put(&b, OP_ALPHA_REF, sizeof(p_alpha_ref)))->ref = 0.75f;
    end(&b);
    submit(&qb, &b);
    fake_complete(NVN_GPU_DONE_OK);
    check_graphics();
    q_env(&a);
    p_scissor *sc = put(&a, OP_SCISSOR, sizeof *sc); sc->w = sc->h = 16;
    ((p_alpha_ref *)put(&a, OP_ALPHA_REF, sizeof(p_alpha_ref)))->ref = 0.25f;
    q_draw(&a);
    q_counter(&a, OP_REPORT_COUNTER, NVN_COUNTER_TYPE_TIMESTAMP, ts);
    ((p_render_cond *)put(&a, OP_RENDER_COND, sizeof(p_render_cond)))->mode = 3;
    ((p_rast_discard *)put(&a, OP_RAST_DISCARD, sizeof(p_rast_discard)))->on = 1;
    q_counter(&a, OP_RESET_COUNTER, NVN_COUNTER_TYPE_SAMPLES_PASSED, NULL);
    branch_to(&a, OP_CALL, &call);
    branch_to(&call, OP_CALL, &inner);
    branch_to(&inner, OP_JUMP, &jump);
    event(&jump, &gate, NVN_EV_WAIT | 1, 0);
    q_draw(&jump);   // 仍在条件渲染禁用区内
    event(&jump, &mark, 0, 10); end(&jump);
    event(&call, &mark, NVN_EV_WAIT, 10); event(&call, &mark, 1, 2); end(&call);
    event(&a, &mark, NVN_EV_WAIT, 12); event(&a, &mark, 1, 4); end(&a);
    event(&last, &mark, NVN_EV_WAIT, 16); event(&last, &mark, 1, 8); end(&last);
    uint64_t h[] = {(uintptr_t)a.b, (uintptr_t)last.b};
    int draws = g_gdraws;
    nvn_be_submit(&qa, h, 2);
    CHECK(nvn_be_xq_any() && g_gdraws == draws + 1);
    CHECK(!rp_pass_is_open() && !rp_tex_clear_active && !g_fake_cmd.live && !rp_rec_cur->ret_n);
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(mark == 0 && ts[1] == 123);
    h[1] = 0;   // 句柄数组只借到 submit 返回
    check_graphics();
    b.n = 0;
    event(&b, &gate, 1, 3); end(&b);
    watch_resume = 1;
    submit(&qb, &b);
    watch_resume = 0;
    CHECK(!nvn_be_xq_any() && gate == UINT32_MAX - 1 && mark == 0);
    CHECK(saw_resume == 2 && g_gdraws == draws + 1);
    check_graphics();
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(mark == 24 && gate == 1);
    g_rcond = 0;
    pass_fresh();
}

// 同 hle_nvn.c ev_signal：只记一笔，不在打信号的线程上回放
static void signal_only(volatile uint32_t *val, uint32_t v) {
    __atomic_store_n(val, v, __ATOMIC_SEQ_CST);
    nvn_be_event_written(val);
    if (nvn_be_xq_any()) nvn_be_xq_note_signal();
}
// 打信号后紧接着到了一个放行点（下一次提交 / 冲刷）：顺序类用例只关心放行之后的次序
static void cpu_signal(volatile uint32_t *val, uint32_t v) {
    signal_only(val, v);
    xq_lock();
    if (nvn_be_xq_any()) nvn_be_xq_resume_ready();
    xq_unlock();
}
// A1 已经恢复并排空，A2 才提交。此时调用方仍保留自己的状态，A2 只发绘制。
enum tail_action { TAIL_NEXT, TAIL_FINALIZE, TAIL_SHUTDOWN };
static void t_tail(int queue_wait, enum tail_action reuse) {
    pass_fresh();
    stream a = {0}, owner = {0}, next = {0};
    volatile uint32_t gate = 0;
    sync_t s = {0};
    if (queue_wait) {
        sync_reg(&s);
        event(&owner, &gate, NVN_EV_WAIT, 1); end(&owner);
        submit(&qb, &owner);
        CHECK(nvn_be_xq_fence(&qb, &s) && h_nvnQueueWaitSync(&qa, (NVNsync *)&s));
    } else event(&a, &gate, NVN_EV_WAIT, 1);
    tex_t target = mk_tex(301, 0, NVN_FORMAT_RGBA8, 64, 36, 1, 0);
    q_env(&a); put_set_rt(&a, &target, NULL);
    p_scissor *sc = put(&a, OP_SCISSOR, sizeof *sc); sc->w = 48; sc->h = 36;
    ((p_alpha_ref *)put(&a, OP_ALPHA_REF, sizeof(p_alpha_ref)))->ref = 0.625f;
    q_draw(&a); end(&a);
    int draws = g_gdraws, reds = g_red_lines;
    submit(&qa, &a);
    CHECK(nvn_be_xq_any() && g_gdraws == draws);
    cpu_signal(&gate, 1);
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(!nvn_be_xq_any() && !rp_pass_slot_tex(0) && g_gdraws == draws + 1);
    if (queue_wait && reuse == TAIL_NEXT) {
        // A2 还没来，A 又单独等了一道栅栏。该等待本身不应消费掉 A1 的状态。
        cpu_signal(&gate, 0);
        submit(&qb, &owner);
        CHECK(nvn_be_xq_fence(&qb, &s) && h_nvnQueueWaitSync(&qa, (NVNsync *)&s));
        cpu_signal(&gate, 1);
        fake_complete(NVN_GPU_DONE_OK);
        CHECK(!nvn_be_xq_any() && !rp_pass_slot_tex(0));
    }
    if (queue_wait) sync_unreg(&s);
    if (reuse == TAIL_FINALIZE) h_nvnQueueFinalize(&qa);
    else if (reuse == TAIL_SHUTDOWN) CHECK(!nvn_be_shutdown_session());
    else q_draw(&next);
    end(&next);
    submit(&qa, &next);
    fake_complete(NVN_GPU_DONE_OK);
    const tex_t *rt = rp_pass_slot_tex(0);
    printf("A2 %s reuse=%d alpha=%.3f scissor=%d RT=%llu draws=%d reds=%d %s\n",
           queue_wait ? "QueueWaitSync" : "event", reuse, rp_S.alpha_ref, rp_R.sc.w,
           (unsigned long long)(rt ? rt->serial : 0), g_gdraws - draws, g_red_lines - reds,
           g_red_lines == reds ? "" : g_last_red);
    if (reuse != TAIL_NEXT) CHECK(!rt && rp_S.alpha_ref == 0 && rp_R.sc.w == 0);
    else {
        CHECK(rp_S.alpha_ref == 0.625f && rp_R.sc.w == 48 && rt && rt->serial == 301);
        CHECK(g_gdraws == draws + 2);
    }
    CHECK(g_red_lines == reds);
    pass_fresh();
}

struct owed_waiter {
    sync_t *s;
    _Atomic int started;
    int owed, ret, published;
    uint64_t f;
};
static void *wait_owed(void *arg) {
    struct owed_waiter *w = arg;
    w->owed = nvn_be_xq_owed(w->s, NULL);
    atomic_store(&w->started, 1);
    // 同 hle_nvn.c nvnSyncWait：回 2 = 等的时候来了信号、发布还没放行（打信号的一方或本线程放行后才发布），回去再等，不当已发布
    struct timespec t0, t; clock_gettime(CLOCK_MONOTONIC, &t0);
    while ((w->ret = nvn_be_xq_owed_wait(w->s, 2000000000ull)) == 2) {
        clock_gettime(CLOCK_MONOTONIC, &t);
        if (t.tv_sec - t0.tv_sec > 2) break;
        sched_yield();
    }
    w->published = sync_published(w->s, &w->f);
    return NULL;
}
uint64_t nvn_be_xq_sig_wakes(void);
static void start_waiter(struct owed_waiter *w, pthread_t *thread) {
    CHECK(!pthread_create(thread, NULL, wait_owed, w));
    while (!atomic_load(&w->started)) sched_yield();
}
static void t_owed(void) {
    stream a = {0}, a2 = {0}, c = {0};
    volatile uint32_t gate = 0, mark = 0;
    event(&a, &gate, NVN_EV_WAIT, 1); event(&a, &mark, 0, 1); end(&a);
    event(&a2, &gate, NVN_EV_WAIT, 2); event(&a2, &mark, 1, 4); end(&a2);
    event(&c, &mark, 1, 2); end(&c);
    sync_t s = {0}, later = {0}, gone = {0};
    sync_reg(&s); sync_reg(&later); sync_reg(&gone);
    sync_publish(&s, 42);
    nvn_be_event_written(&gate);
    submit(&qa, &a);
    CHECK(nvn_be_xq_fence(&qa, &s) && !sync_published(&s, NULL));
    void *owner = NULL;
    CHECK(nvn_be_xq_owed(&s, &owner) && owner == &qa);
    CHECK(!nvn_be_xq_owed_wait(&s, 0) && !nvn_be_xq_owed_wait(&s, 1000000));
    submit(&qa, &a2);   // C 在 A2 提交之后才等 A1；等当前队尾会多等一道闸。
    int accepted = h_nvnQueueWaitSync(&qc, (NVNsync *)&s);
    printf("QueueWaitSync owed=%d\n", accepted);
    CHECK(accepted && !g_nvn_qws_unfenced);
    int before = g_main_commits;
    submit(&qc, &c);
    CHECK(g_main_commits == before);
    CHECK(nvn_be_xq_fence(&qa, &later));
    CHECK(nvn_be_xq_fence(&qa, &gone));
    pthread_t thread;
    struct owed_waiter forget = {.s = &gone};
    start_waiter(&forget, &thread);
    h_nvnSyncFinalize((NVNsync *)&gone);
    CHECK(!pthread_join(thread, NULL));
    CHECK(forget.owed && forget.ret && !forget.published && !nvn_be_xq_owed(&gone, NULL));
    sync_reg(&gone);
    struct owed_waiter publish = {.s = &s};
    start_waiter(&publish, &thread);
    g_watch_sync = &s;
    // 固定次序：先只记信号，等等待方被信号叫醒（nvn_be_xq_owed_wait 回 2：有信号、发布还没放行）后再放行。
    //   12-26 门禁偶发红（第 273 行）就是等待方落在「记信号」与「放行发布」之间、把 2 当成已发布；原先 cpu_signal 一气呵成，落不落进这个窗口看调度
    const uint64_t wakes = nvn_be_xq_sig_wakes();
    signal_only(&gate, 1);
    while (nvn_be_xq_sig_wakes() == wakes) sched_yield();
    if (nvn_be_xq_any()) nvn_be_xq_resume_ready();
    g_watch_sync = NULL;
    CHECK(!pthread_join(thread, NULL));
    CHECK(publish.owed && publish.ret == 1 && publish.published && publish.f == g_pend[1].signal);
    CHECK(!g_watch_pub_at_commit && !nvn_be_xq_owed(&s, NULL));
    CHECK(nvn_be_xq_any() && nvn_be_xq_owed(&later, NULL) && !sync_published(&later, NULL));
    fake_complete(NVN_GPU_DONE_OK);
    printf("A1 + C before A2: mark=%u\n", mark);
    CHECK(mark == 3);   // C 只等第一道栅栏，不能被 A 后加的第二笔等待阻塞
    cpu_signal(&gate, 2);
    CHECK(!nvn_be_xq_any() && sync_published(&later, NULL) && !sync_published(&gone, NULL));
    CHECK(!nvn_be_xq_fence(&qa, &gone) && nvn_be_xq_owed_wait(&later, 0));
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(mark == 7);
    sync_unreg(&s); sync_unreg(&gone); sync_unreg(&later);
}

// 轮询只观察，阻塞等真实已交的段时才推进替身 GPU。
nvn_gpu_rc nvn_gpu_fence_wait(uint64_t v, uint64_t ns, nvn_gpu_err *err) {
    if (ns && g_npend && v > g_fdone) fake_complete(NVN_GPU_DONE_OK);
    return fixture_fence_wait(v, ns, err);
}
struct hle_waiter { NVNsync *sync; _Atomic int done; int result; };
static void *wait_hle(void *arg) {
    struct hle_waiter *w = arg;
    w->result = h_nvnSyncWait(w->sync, 100000000);
    atomic_store(&w->done, 1);
    return NULL;
}
// CPU 事件信号只记一笔：打信号的线程不回放停住的队列；下一次提交（任意队列）放行。
//   期望直接按语义数：信号后绘制数不变、还停着；空提交之后绘制 +1、不再停。
uint64_t nvn_be_xq_sig_wakes(void);
static void t_signal_deferred(void) {
    pass_fresh();
    stream a = {0}, b = {0};
    volatile uint32_t gate = 0;
    event(&a, &gate, NVN_EV_WAIT, 1);
    tex_t target = mk_tex(311, 0, NVN_FORMAT_RGBA8, 64, 36, 1, 0);
    q_env(&a); put_set_rt(&a, &target, NULL); q_draw(&a); end(&a);
    end(&b);
    const int draws = g_gdraws;
    submit(&qa, &a);
    CHECK(nvn_be_xq_any() && g_gdraws == draws);
    signal_only(&gate, 1);
    const int after_signal = g_gdraws, parked = nvn_be_xq_any(), pending = nvn_be_xq_signal_pending();
    submit(&qb, &b);
    fake_complete(NVN_GPU_DONE_OK);
    printf("XQ signal deferred: draws after signal +%d (expect 0), parked %d (expect 1), pending %d (expect 1); after next submit +%d (expect 1), parked %d (expect 0)\n",
           after_signal - draws, parked, pending, g_gdraws - draws, nvn_be_xq_any());
    CHECK(after_signal == draws && parked && pending);
    CHECK(g_gdraws == draws + 1 && !nvn_be_xq_any() && !nvn_be_xq_signal_pending());
    pass_fresh();
}
// 信号已到、栅栏还欠在停住的队列上：nvnSyncWait 在调用线程放行，不进阻塞等待（不白等 100 毫秒）
static void t_signal_syncwait(void) {
    stream a = {0};
    volatile uint32_t gate = 0, mark = 0;
    event(&a, &gate, NVN_EV_WAIT, 1); event(&a, &mark, 0, 1); end(&a);
    NVNsync sync = {0}; sync_t *s = (sync_t *)&sync;
    sync_reg(s);
    submit(&qa, &a);
    CHECK(nvn_be_xq_fence(&qa, s) && nvn_be_xq_owed(s, NULL));
    signal_only(&gate, 1);
    const uint64_t blocks = atomic_load(&g_syncwait_blocks);
    (void)h_nvnSyncWait(&sync, 0);
    const int owed = nvn_be_xq_owed(s, NULL);
    fake_complete(NVN_GPU_DONE_OK);   // mark 是流里 GPU 写的事件：替身 GPU 完成后才落
    printf("XQ signal then SyncWait: owed %d (expect 0), blocking waits +%llu (expect 0), mark after GPU %u (expect 1)\n",
           owed, (unsigned long long)(atomic_load(&g_syncwait_blocks) - blocks), mark);
    CHECK(!owed && atomic_load(&g_syncwait_blocks) == blocks && mark == 1);
    sync_unreg(s);
}
// 另一线程正阻塞在 nvnSyncWait 等欠在停住队列上的栅栏：信号叫醒它、它自己放行（按叫醒次数判，不量墙钟；
//   没叫醒就只能等满 100 毫秒走冲刷，叫醒数不涨）
static void t_signal_wakes_waiter(void) {
    stream a = {0};
    volatile uint32_t gate = 0, mark = 0;
    event(&a, &gate, NVN_EV_WAIT, 1); event(&a, &mark, 0, 1); end(&a);
    NVNsync sync = {0}; sync_t *s = (sync_t *)&sync;
    sync_reg(s);
    submit(&qa, &a);
    CHECK(nvn_be_xq_fence(&qa, s) && nvn_be_xq_owed(s, NULL));
    const uint64_t wakes = nvn_be_xq_sig_wakes(), blocks = atomic_load(&g_syncwait_blocks);
    struct hle_waiter w = {.sync = &sync};
    pthread_t th;
    CHECK(!pthread_create(&th, NULL, wait_hle, &w));
    while (atomic_load(&g_syncwait_blocks) == blocks) sched_yield();   // 等待线程已进入阻塞等待
    signal_only(&gate, 1);
    CHECK(!pthread_join(th, NULL));
    printf("XQ signal wakes SyncWait waiter: wakes +%llu (expect 1), owed %d (expect 0), mark %u (expect 1)\n",
           (unsigned long long)(nvn_be_xq_sig_wakes() - wakes), nvn_be_xq_owed(s, NULL), mark);
    CHECK(nvn_be_xq_sig_wakes() == wakes + 1 && !nvn_be_xq_owed(s, NULL) && mark == 1);
    fake_complete(NVN_GPU_DONE_OK);
    sync_unreg(s);
}
// 兜底：游戏打完信号后直接读事件内存空转（不调 nvnEventGetValue、不提交），等停住队列里 GPU 写的事件。
//   上屏线程的 present（nvn_be_xq_flush）必须把信号后已满足的队列放行，空转才出得来。没兜底就一直空转（单测 30 秒超时红）
struct spinner { volatile uint32_t *gate, *mark; _Atomic int signaled, done; };
static void *spin_poll(void *arg) {
    struct spinner *p = arg;
    signal_only(p->gate, 1);
    atomic_store(&p->signaled, 1);
    while (!__atomic_load_n(p->mark, __ATOMIC_SEQ_CST)) sched_yield();
    atomic_store(&p->done, 1);
    return NULL;
}
static void t_signal_spin_present(void) {
    stream a = {0};
    volatile uint32_t gate = 0, mark = 0;
    event(&a, &gate, NVN_EV_WAIT, 1); event(&a, &mark, 0, 1); end(&a);
    submit(&qa, &a);
    CHECK(nvn_be_xq_any());
    struct spinner p = {.gate = &gate, .mark = &mark};
    pthread_t th;
    CHECK(!pthread_create(&th, NULL, spin_poll, &p));
    while (!atomic_load(&p.signaled)) sched_yield();
    const int parked_before = nvn_be_xq_any();
    nvn_be_xq_flush(&qc, "a present on it");   // 上屏线程上屏别的队列
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(!pthread_join(th, NULL));
    printf("XQ signal then spin on memory: parked before present %d (expect 1), released by present %d (expect 1), mark %u (expect 1)\n",
           parked_before, atomic_load(&p.done), mark);
    CHECK(parked_before && atomic_load(&p.done) && mark == 1 && !nvn_be_xq_any());
}
static void t_recorded(int queued) {
    volatile uint32_t gate = 0, mark = 0;
    stream a = {0}, second = {0}, call = {0}, jump = {0};
    NVNsync sync = {0}, gone = {0};
    sync_t *s = (sync_t *)&sync;
    sync_reg(s); sync_reg(&gone);
    if (!queued) sync_publish(s, 0);
    event(&a, &gate, NVN_EV_WAIT, 1);
    stream *work = queued ? &second : &a;
    branch_to(work, OP_CALL, &call);
    branch_to(&call, OP_JUMP, &jump);
    event(&jump, &mark, 0, 1);
    put_fence(&jump, s);
    put_fence(&jump, (sync_t *)&gone);
    // 本片的栅栏不能等第二道闸，更不能把整个提交末尾的栅栏提前发布。
    event(&jump, &gate, NVN_EV_WAIT, 2);
    event(&jump, &mark, 1, 2); end(&jump);
    end(&a); end(&second);
    submit(&qa, &a);
    if (queued) submit(&qa, &second);
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(nvn_be_xq_owed(&gone, NULL));
    h_nvnSyncFinalize(&gone);
    sync_reg(&gone);
    sync_t tail = {0}; sync_reg(&tail); CHECK(nvn_be_xq_fence(&qa, &tail));
    void *owner = NULL;
    int poll = h_nvnSyncWait(&sync, 0);
    CHECK(poll == NVN_SYNC_WAIT_RESULT_TIMEOUT_EXPIRED);
    CHECK(nvn_be_xq_owed(s, &owner) && owner == &qa && !sync_published(s, NULL));
    pthread_t thread;
    struct hle_waiter w = {.sync = &sync};
    uint64_t blocks = atomic_load(&g_syncwait_blocks);
    CHECK(!pthread_create(&thread, NULL, wait_hle, &w));
    while (!atomic_load(&w.done) && atomic_load(&g_syncwait_blocks) == blocks) sched_yield();
    int early = atomic_load(&w.done);
    CHECK(!early && mark == 0);
    g_watch_sync = s; g_watch_pub_at_commit = -1;
    cpu_signal(&gate, 1);
    CHECK(!pthread_join(thread, NULL));
    g_watch_sync = NULL;
    printf("OP_FENCE_SYNC %s: poll=%d early=%d result=%d mark=%u\n",
           queued ? "queued fresh" : "parked reused", poll, early, w.result, mark);
    CHECK(w.result == NVN_SYNC_WAIT_RESULT_CONDITION_SATISFIED && mark == 1);
    uint64_t f = 0;
    CHECK(!g_watch_pub_at_commit && !nvn_be_xq_owed(s, NULL) && sync_published(s, &f) && f == nvn_be_last_fence());
    CHECK(nvn_be_xq_owed(&tail, NULL) && !sync_published(&tail, NULL));
    CHECK(!sync_published((sync_t *)&gone, NULL) && !nvn_be_xq_owed(&gone, NULL));
    cpu_signal(&gate, 2);
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(mark == 3 && s->fence == f && tail.fence > f && !nvn_be_xq_any());
    h_nvnSyncFinalize(&sync); h_nvnSyncFinalize(&gone); sync_unreg(&tail);
}
static void t_recorded_point(void) {
    // 同一笔提交两次停靠。C 等第一段中的命令栅栏，不应等 A 的第二个 WAIT。
    volatile uint32_t gate = 0, mark = 0;
    stream a = {0}, c = {0};
    sync_t first = {0}, later = {0};
    sync_reg(&first); sync_reg(&later);
    event(&a, &gate, NVN_EV_WAIT, 1);
    event(&a, &mark, 0, 1); put_fence(&a, &first);
    event(&a, &gate, NVN_EV_WAIT, 2); put_fence(&a, &later); end(&a);
    event(&c, &mark, 1, 2); end(&c);
    submit(&qa, &a);
    CHECK(h_nvnQueueWaitSync(&qc, (NVNsync *)&first));
    submit(&qc, &c);
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(!mark);
    // 别的队列又给 later 围栏。重停时不能夺回它，迟到的回放也不能覆盖它。
    CHECK(!nvn_be_xq_fence(&qb, &later));
    sync_publish(&later, 42);
    cpu_signal(&gate, 1);
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(mark == 3 && nvn_be_xq_any() && !nvn_be_xq_owed(&first, NULL));
    CHECK(!nvn_be_xq_owed(&later, NULL) && later.fence == 42);
    cpu_signal(&gate, 2);
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(!nvn_be_xq_any() && later.fence == 42);
    sync_unreg(&first); sync_unreg(&later);
}

static void cmd_wait(stream *s, const sync_t *sync) {
    memcpy(put(s, OP_WAIT_SYNC, sizeof sync), &sync, sizeof sync);
}
static void t_cmd_wait(int recorded) {
    // 等 A1 的栅栏，A 后面的第二道闸无关。分别覆盖同一提交内的记录和队尾栅栏。
    volatile uint32_t gate = 0, order = 0, rest = 0;
    stream a = {0}, later = {0}, c = {0}, call = {0}, jump = {0}, last = {0};
    sync_t s = {0}, done = {0}; sync_reg(&s); sync_reg(&done);
    event(&a, &gate, NVN_EV_WAIT, 1);
    event(&a, &order, 0, 100);
    if (recorded) put_fence(&a, &s);
    event(recorded ? &a : &later, &gate, NVN_EV_WAIT, 2);
    end(&a); end(&later);
    submit(&qa, &a);
    if (!recorded) {
        CHECK(nvn_be_xq_fence(&qa, &s));
        submit(&qa, &later);
    }
    for (int i = 0; i < 18; i++) put(&c, OP_BARRIER, 4);
    branch_to(&c, OP_CALL, &call);
    branch_to(&call, OP_JUMP, &jump);
    cmd_wait(&jump, &s);
    event(&jump, &order, 1, 1); end(&jump);
    event(&c, &rest, 1, 2); end(&c);
    event(&last, &rest, 1, 4); put_fence(&last, &done); end(&last);
    uint64_t h[] = {(uintptr_t)c.b, (uintptr_t)last.b};
    int reds = g_red_lines;
    nvn_unimpl_reset();
    g_xq_chunks = 2;
    nvn_be_submit(&qc, h, 2);
    g_xq_chunks = 0;
    h[1] = 0;
    CHECK(!rp_split_current_plan() && !rp_rec_cur->ret_n);
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(!order && !rest && nvn_be_xq_owed(&done, NULL) && !sync_published(&done, NULL));
    uint32_t early = order;
    cpu_signal(&gate, 1); fake_complete(NVN_GPU_DONE_OK);
    printf("OP_WAIT_SYNC %s early=%u order=%u rest=%u reds=%d %s\n", recorded ? "recorded" : "tail",
           early, order, rest, g_red_lines - reds, g_red_lines == reds ? "" : g_last_red);
    CHECK(nvn_be_xq_any() && order == 101 && rest == 6);
    CHECK(sync_published(&s, NULL) && sync_published(&done, NULL) && done.fence > s.fence);
    CHECK(g_red_lines == reds && !nvn_unimpl_count("sync", "wait_sync_unpublished"));
    cpu_signal(&gate, 2); fake_complete(NVN_GPU_DONE_OK);
    CHECK(!nvn_be_xq_any() && order == 101 && rest == 6);
    sync_unreg(&s); sync_unreg(&done);
}
static void t_cmd_cycle(int fences_only) {
    // A 等事件，B 等 A 的栅栏。若事件来自 CPU，A 醒后又等 B 的栅栏，形成纯栅栏环。
    volatile uint32_t gate = 0, mark = 0;
    stream a = {0}, b = {0};
    sync_t s = {0}, t = {0}; sync_reg(&s); sync_reg(&t);
    event(&a, &gate, NVN_EV_WAIT, 1);
    if (fences_only) cmd_wait(&a, &t);
    event(&a, &mark, 1, 1); put_fence(&a, &s); end(&a);
    cmd_wait(&b, &s);
    if (!fences_only) event(&b, &gate, 0, 1);
    event(&b, &mark, 1, 2); put_fence(&b, &t); end(&b);
    int reds = g_red_lines;
    nvn_unimpl_reset();
    submit(&qa, &a); submit(&qb, &b);
    if (fences_only) {
        CHECK(nvn_be_xq_owed(&t, NULL) && g_red_lines == reds);
        cpu_signal(&gate, 1);
    }
    fake_complete(NVN_GPU_DONE_OK);
    printf("OP_WAIT_SYNC cycle %s mark=%u reds=%d %s\n", fences_only ? "sync" : "mixed", mark, g_red_lines - reds, g_last_red);
    CHECK(!nvn_be_xq_any() && mark == 3 && sync_published(&s, NULL) && sync_published(&t, NULL));
    CHECK(g_red_lines == reds + 1 && strstr(g_last_red, "cycle") && !nvn_unimpl_count("sync", "wait_sync_unpublished"));
    sync_unreg(&s); sync_unreg(&t);
}

static void t_mixed_cycle(void) {
    // B 等 A 的栅栏，C 等 B 的事件，A 所需的信号最后才排到 C 后面。
    volatile uint32_t x = 0, y = 0;
    stream a = {0}, b = {0}, c = {0}, last = {0};
    sync_t s = {0}; sync_reg(&s);
    event(&a, &x, NVN_EV_WAIT, 1); end(&a);
    event(&b, &y, 0, 1); end(&b);
    event(&c, &y, NVN_EV_WAIT, 1); end(&c);
    event(&last, &x, 0, 1); end(&last);
    int reds = g_red_lines;
    submit(&qa, &a);
    CHECK(nvn_be_xq_fence(&qa, &s) && h_nvnQueueWaitSync(&qb, (NVNsync *)&s));
    submit(&qb, &b); submit(&qc, &c);
    CHECK(g_red_lines == reds && nvn_be_xq_any());
    submit(&qc, &last);
    CHECK(!nvn_be_xq_any() && g_red_lines == reds + 1 && strstr(g_last_red, "cycle"));
    nvn_be_xq_flush(&qc, "test cleanup");
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(x == 1 && y == 1 && sync_published(&s, NULL));
    sync_unreg(&s);
}

static void t_many_signals(void) {
    // A 发 65 个不同事件，但不发 Y。A → B 没有反向依赖，不能因信号表满而判环。
    volatile uint32_t x = 0, y = 0, values[65] = {0};
    stream a = {0}, b = {0};
    sync_t s = {0}; sync_reg(&s);
    event(&a, &x, NVN_EV_WAIT, 1);
    for (int i = 0; i < 65; i++) event(&a, &values[i], 0, 1);
    put_fence(&a, &s); end(&a);
    event(&b, &y, NVN_EV_WAIT, 1); event(&b, &x, 0, 1); end(&b);
    int reds = g_red_lines;
    submit(&qa, &a); submit(&qb, &b);
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(g_red_lines == reds && !x && !values[64] && nvn_be_xq_owed(&s, NULL));
    cpu_signal(&y, 1);
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(x && values[64] && sync_published(&s, NULL) && !nvn_be_xq_any());
    sync_unreg(&s);
}

static void t_cycle3(void) {
    volatile uint32_t x = 0, y = 0, z = 0;
    stream a = {0}, b = {0}, c = {0};
    event(&a, &x, NVN_EV_WAIT, 1); event(&a, &y, 0, 1); end(&a);
    event(&b, &y, NVN_EV_WAIT, 1); event(&b, &z, 0, 1); end(&b);
    event(&c, &z, NVN_EV_WAIT, 1); event(&c, &x, 0, 1); end(&c);
    int reds = g_red_lines;
    submit(&qa, &a); submit(&qb, &b);
    CHECK(g_red_lines == reds && nvn_be_xq_any());
    submit(&qc, &c);
    CHECK(!nvn_be_xq_any() && g_red_lines == reds + 1 && strstr(g_last_red, "cycle"));
    nvn_be_xq_flush(&qc, "test cleanup");
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(x == 1 && y == 1 && z == 1);
}
static void t_finalize(void) {
    stream a = {0};
    volatile uint32_t gate = 0, mark = 0;
    event(&a, &gate, NVN_EV_WAIT, 1); event(&a, &mark, 0, 1); end(&a);
    sync_t s = {0}; sync_reg(&s);
    submit(&qa, &a);
    CHECK(nvn_be_xq_fence(&qa, &s));
    h_nvnQueueFinalize(&qa);
    CHECK(!nvn_be_xq_any() && !nvn_be_xq_owed(&s, NULL) && sync_published(&s, NULL));
    CHECK(strstr(g_last_red, "QueueFinalize"));
    nvn_be_xq_flush(&qa, "test cleanup");
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(mark == 1);
    sync_unreg(&s);
}

static void t_release(void) {
    volatile uint32_t x = 0, y = 0, mark = 0;
    stream a = {0}, b = {0}, nested = {0}, more = {0};
    event(&a, &x, NVN_EV_WAIT, 1);
    branch_to(&a, OP_CALL, &nested); end(&a);
    event(&nested, &y, 0, 1); end(&nested);
    event(&b, &y, NVN_EV_WAIT, 1); end(&b);
    event(&more, &x, 0, 1); end(&more);
    uint64_t h[] = {(uintptr_t)b.b, (uintptr_t)more.b};
    int reds = g_red_lines;
    submit(&qa, &a);
    nvn_be_submit(&qb, h, 2);
    CHECK(!nvn_be_xq_any() && g_red_lines == reds + 1 && strstr(g_last_red, "cycle"));
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(x == 1 && y == 1);
    cpu_signal(&x, 1); cpu_signal(&y, 1);
    stream parked = {0}, empty = {0};
    event(&parked, &x, NVN_EV_WAIT, 8); event(&parked, &mark, 1, 1);
    event(&parked, &y, NVN_EV_WAIT, 8); event(&parked, &mark, 1, 2); end(&parked);
    end(&empty);
    submit(&qa, &parked);
    for (int i = 0; i < 255; i++) { submit(&qb, &empty); fake_complete(NVN_GPU_DONE_OK); }
    CHECK(nvn_be_xq_any() && mark == 0);
    submit(&qb, &empty);
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(nvn_be_xq_any() && mark == 1 && strstr(g_last_red, "256"));
    cpu_signal(&y, 8);
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(!nvn_be_xq_any() && mark == 3);
    cpu_signal(&x, 8); cpu_signal(&x, 1);
    stream twice = {0}, c = {0};
    event(&twice, &x, NVN_EV_WAIT, 9);
    event(&twice, &y, NVN_EV_WAIT, 9); event(&twice, &mark, 0, 10); end(&twice);
    event(&c, &mark, 1, 1); end(&c);
    submit(&qa, &twice);
    sync_t barrier = {0}; sync_reg(&barrier);
    CHECK(nvn_be_xq_fence(&qa, &barrier) && h_nvnQueueWaitSync(&qc, (NVNsync *)&barrier));
    submit(&qc, &c);
    nvn_be_xq_flush(&qc, "QueueFinish");
    CHECK(!nvn_be_xq_any() && strstr(g_last_red, "QueueFinish"));
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(mark == 11);
    sync_unreg(&barrier);
    cpu_signal(&x, 9); cpu_signal(&y, 9);
}

static void t_shutdown(void) {
    stream a = {0}, b = {0};
    volatile uint32_t gate = 0, pending = 0, tail = 0;
    event(&a, &gate, NVN_EV_WAIT, 2); event(&a, &tail, 1, 1); end(&a);
    event(&b, &pending, 1, 1); end(&b);
    submit(&qa, &a);
    submit(&qa, &a);
    sync_t s = {0}; sync_reg(&s);
    CHECK(nvn_be_xq_fence(&qa, &s) && nvn_be_xq_any());
    CHECK(h_nvnQueueWaitSync(&qc, (NVNsync *)&s));
    submit(&qc, &a);
    submit(&qb, &b);
    CHECK(nvn_be_shutdown_session() == 0);
    CHECK(!nvn_be_xq_any() && !nvn_be_xq_owed(&s, NULL) && !sync_published(&s, NULL));
    stream check = {0};
    event(&check, &pending, NVN_EV_WAIT, 1); event(&check, &tail, 1, 8); end(&check);
    submit(&qc, &check);
    CHECK(nvn_be_xq_any());
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(pending == 0 && tail == 0);
    cpu_signal(&gate, 2);
    cpu_signal(&pending, 1);
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(!nvn_be_xq_any() && tail == 8 && !sync_published(&s, NULL));
    sync_unreg(&s);
    nvn_be_shutdown_session();
}

static void t_prefix(void) {
    stream a = {0}, inner = {0};
    volatile uint32_t gate = 0, mark = 0;
    uint64_t report[2] = {0};
    sync_t s = {0}; sync_reg(&s);
    event(&a, &gate, 0, UINT32_MAX);
    branch_to(&a, OP_CALL, &inner);
    event(&inner, &gate, 1, 3);
    event(&inner, &gate, NVN_EV_WAIT, 2); end(&inner);
    event(&a, &mark, 1, 3);
    q_counter(&a, OP_REPORT_COUNTER, NVN_COUNTER_TYPE_TIMESTAMP, report);
    put_fence(&a, &s); end(&a);
    int reds = g_red_lines;
    static struct rp_rec worker;
    rp_rec_init(&worker);
    rp_rec_install(&worker);
    nvn_be_sub_begin();
    rp_prefix_walk(a.b);
    CHECK(!sync_published(&s, NULL) && !worker.ret_n && !worker.skip_defer);
    rp_exec_set_skip_defer(1);
    nvn_be_exec(a.b);
    CHECK(worker.skip_defer && !worker.ret_n);
    rp_exec_set_skip_defer(0);
    uint64_t f = nvn_be_sub_commit(), pub = 0;
    rp_rec_install(NULL);
    CHECK(sync_published(&s, &pub) && pub == f && !report[1]);
    CHECK(g_red_lines == reds && !nvn_be_xq_any() && !gate && !mark);
    g_tick = 234; fake_complete(NVN_GPU_DONE_OK);
    CHECK(gate == 2 && mark == 3 && report[1] == 234);
    sync_unreg(&s);

    // 直接回放没有队列：未满足时只在前缀走报一次红，worker 不得重放事件。
    stream unmet = {0};
    event(&unmet, &gate, NVN_EV_WAIT, 9);
    event(&unmet, &mark, 1, 4); end(&unmet);
    nvn_be_event_gpu_recorded(&gate);
    rp_rec_install(&worker);
    nvn_be_sub_begin();
    rp_prefix_walk(unmet.b);
    rp_exec_set_skip_defer(1);
    nvn_be_exec(unmet.b);
    rp_exec_set_skip_defer(0);
    nvn_be_sub_commit();
    rp_rec_install(NULL);
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(g_red_lines == reds + 1 && strstr(g_last_red, "直接回放") && mark == 7);
    CHECK(!rp_rec_cur->skip_defer && !nvn_be_xq_any());

    // 够切两块的流，嵌套 WAIT 使整条列表保持串行，不能预发等待后的命令。
    stream split = {0}, wait = {0};
    g_xq_chunks = 2;
    for (int i = 0; i < 18; i++) put(&split, OP_BARRIER, 4);
    branch_to(&split, OP_CALL, &wait);
    event(&split, &mark, 1, 8); end(&split);
    end(&wait);
    submit(&qa, &split);
    CHECK(rp_split_current_plan() != NULL);
    fake_complete(NVN_GPU_DONE_OK);
    wait.n = 0; event(&wait, &gate, NVN_EV_WAIT, 3); end(&wait);
    submit(&qa, &split);
    CHECK(!rp_split_current_plan() && nvn_be_xq_any());
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(mark == 15);
    cpu_signal(&gate, 3); fake_complete(NVN_GPU_DONE_OK);
    CHECK(mark == 23 && !nvn_be_xq_any());
    g_xq_chunks = 0;
}
static void t_pending(void) {
    // WRITE 覆盖头一笔加，ADD 并入同段及前段；部分落地之后两笔 ADD 都不能再算。
    volatile uint32_t val = 11, tail = 0;
    stream a = {0}, b = {0}, c = {0}, d = {0};
    event(&a, &val, 1, 10);
    event(&a, &val, 0, UINT32_MAX);
    event(&a, &val, 1, 3); end(&a);
    event(&b, &val, 1, 5); event(&b, &val, NVN_EV_WAIT, 7); end(&b);
    event(&c, &val, NVN_EV_WAIT, 7); event(&c, &tail, 1, 1); end(&c);
    submit(&qa, &a); submit(&qb, &b); submit(&qc, &c);
    CHECK(!nvn_be_xq_any() && val == 11 && tail == 0);
    fake_complete_first(1); submit(&qc, &c);
    CHECK(!nvn_be_xq_any() && val == 2 && tail == 0);
    fake_complete_first(1); submit(&qc, &c);
    CHECK(!nvn_be_xq_any() && val == 7 && tail == 0);
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(tail == 3);

    // EQUAL 不接受更大的值。差恰为 2^31 时 GEQUAL_WRAP 不满足。
    event(&d, &val, NVN_EV_WAIT, 6);
    event(&d, &val, NVN_EV_WAIT | 1, 0x80000006u);
    event(&d, &tail, 1, 4); end(&d);
    submit(&qc, &d);
    CHECK(nvn_be_xq_any());
    sync_t s = {0}; sync_reg(&s);
    CHECK(nvn_be_xq_fence(&qc, &s));
    cpu_signal(&val, 6);
    CHECK(nvn_be_xq_any() && nvn_be_xq_owed(&s, NULL));
    a.n = 0;
    event(&a, &val, 0, 5); end(&a);   // 差 0x7fffffff，满足
    submit(&qa, &a);
    CHECK(!nvn_be_xq_any() && sync_published(&s, NULL));
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(tail == 7 && val == 5);
    sync_unreg(&s);

    // 失败的提交没有写，不能留下一个虚假的预测值。
    b.n = 0; event(&b, &val, 1, 5); end(&b);
    submit(&qb, &b);
    fake_complete(NVN_GPU_DONE_FAILED);
    CHECK(val == 5);
    stream failed = {0};
    event(&failed, &val, NVN_EV_WAIT, 10); end(&failed);
    submit(&qc, &failed);
    CHECK(nvn_be_xq_any());
    cpu_signal(&val, 10);
    CHECK(!nvn_be_xq_any());
    fake_complete(NVN_GPU_DONE_OK);
}

static void t_worker(void) {
    // CPU 线程可接手恢复。在装了 worker 的线程上，整笔 submit 仍是 defer 的唯一所有者。
    static struct rp_rec worker;
    rp_rec_init(&worker);
    rp_rec_install(&worker);
    rp_exec_set_skip_defer(1);
    volatile uint32_t gate = 0, mark = 0;
    stream a = {0};
    event(&a, &gate, NVN_EV_WAIT, 1); event(&a, &mark, 1, 1); end(&a);
    submit(&qa, &a);
    CHECK(nvn_be_xq_any() && worker.skip_defer && !worker.ret_n && !worker.sub);
    cpu_signal(&gate, 1);
    CHECK(worker.skip_defer && !worker.ret_n && !worker.cmd);
    rp_exec_set_skip_defer(0);
    rp_rec_install(NULL);
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(!nvn_be_xq_any() && mark == 1 && !rp_rec_cur->skip_defer);
}
static void t_late(void) {
    // 闭环的信号可以在两条队列都已停靠之后才提交。
    volatile uint32_t x = 0, y = 0;
    stream a = {0}, b = {0}, more = {0};
    event(&a, &x, NVN_EV_WAIT, 1); event(&a, &y, 0, 1); end(&a);
    event(&b, &y, NVN_EV_WAIT, 1); end(&b);
    event(&more, &x, 0, 1); end(&more);
    submit(&qa, &a); submit(&qb, &b);
    CHECK(nvn_be_xq_any());
    int reds = g_red_lines;
    submit(&qb, &more);
    CHECK(!nvn_be_xq_any() && g_red_lines == reds + 1 && strstr(g_last_red, "cycle"));
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(x == 1 && y == 1);
    cpu_signal(&x, 1); cpu_signal(&y, 1);
    fake_complete(NVN_GPU_DONE_OK);

    // 同步对象被另一队列重新围栏，不能在原队列恢复时写回旧欠账。
    cpu_signal(&x, 0);
    sync_t s = {0}; sync_reg(&s);
    submit(&qa, &a);
    CHECK(nvn_be_xq_fence(&qa, &s));
    CHECK(!nvn_be_xq_fence(&qb, &s) && !nvn_be_xq_owed(&s, NULL));
    sync_publish(&s, 123);
    cpu_signal(&x, 1);
    CHECK(s.fence == 123);
    fake_complete(NVN_GPU_DONE_OK);
    sync_unreg(&s);
}
void rp_xq_gate_test_stats(uint64_t out[10]);
int rp_xq_gate_test_waiting(void);

struct gate_signaler {
    volatile uint32_t *ev;
    uint32_t val;
    _Atomic int armed;       // 1 = 等主线程进入 rp_xq_gate_wait_release() 阻塞后再写内存并打信号
    uint32_t *write_dst;
    uint32_t write_val;
    uint32_t *check_dst;     // 打信号前断言尚未被延迟 OP 覆盖
    uint32_t check_expect;
    int check_ok;
    int bump_pg0;            // 1 = 写 g_pmem 第 0 页后推进脏页代号
};
static void *gate_signal_thread(void *arg) {
    struct gate_signaler *g = arg;
    if (atomic_load(&g->armed)) {
        while (!rp_xq_gate_test_waiting()) sched_yield();
        if (g->check_dst) g->check_ok = (*g->check_dst == g->check_expect);
    }
    if (g->write_dst) {
        *g->write_dst = g->write_val;
        if (g->bump_pg0) {
            g_dirty_written = ++g_dirty_now;
            g_pg_gen[0] = g_dirty_written;
        }
    }
    __atomic_store_n(g->ev, g->val, __ATOMIC_SEQ_CST);
    nvn_be_event_written(g->ev);
    return NULL;
}
static void gate_register_other_thread(volatile uint32_t *ev, uint32_t val) {
    struct gate_signaler g = {.ev = ev, .val = val};
    pthread_t th;
    CHECK(!pthread_create(&th, NULL, gate_signal_thread, &g));
    CHECK(!pthread_join(th, NULL));
}

static void put_update_ub_u32(stream *s, uint64_t addr, uint32_t v) {
    uint8_t *a = put(s, OP_UPDATE_UB, 24);
    uint64_t len = 4;
    memcpy(a, &addr, 8);
    memcpy(a + 8, &len, 8);
    memcpy(a + 16, &v, 4);
}
static void put_copy_b2b(stream *s, uint64_t src, uint64_t dst, uint64_t len) {
    uint8_t *a = put(s, OP_COPY_B2B, 24);
    memcpy(a, &src, 8);
    memcpy(a + 8, &dst, 8);
    memcpy(a + 16, &len, 8);
}

// 1) 跨线程纯 CPU 事件进门控预录：不停车、延迟 OP_UPDATE_UB / OP_COPY_B2B 在 CPU_SIG 后按流序落地；
//    负对照：nvk_xq_cpu_gate=0 时同一流必须停车。
static void t_cpu_gate_defer_and_off(void) {
    CHECK(!nvn_be_shutdown_session());
    g_xq_cpu_gate_test = 1;
    static _Alignas(4096) uint32_t pool[1024];
    memset(pool, 0, sizeof pool);
    pool[0] = 0x11111111u;   // src（写事件线程在 CPU_SIG 前改为 0x22222222）
    pool[1] = 0xAAAAAAAAu;   // dst（OP_UPDATE_UB 应延迟到 CPU_SIG 后才改成 0x33333333）
    pool[2] = 0x00000000u;   // copy_dst（OP_COPY_B2B 应看到新值 0x22222222）
    nvn_be_pool_add(pool, sizeof pool);

    volatile uint32_t gate = 0, mark = 0;
    gate_register_other_thread(&gate, 1);

    stream a = {0};
    event(&a, &gate, NVN_EV_WAIT, 2);
    put_update_ub_u32(&a, (uint64_t)(uintptr_t)&pool[1], 0x33333333u);
    put_copy_b2b(&a, (uint64_t)(uintptr_t)&pool[0], (uint64_t)(uintptr_t)&pool[2], 4);
    event(&a, &mark, 0, 9);
    end(&a);

    struct gate_signaler sig = {
        .ev = &gate, .val = 2, .armed = 1,
        .write_dst = &pool[0], .write_val = 0x22222222u,
        .check_dst = &pool[1], .check_expect = 0xAAAAAAAAu,
    };
    pthread_t th;
    CHECK(!pthread_create(&th, NULL, gate_signal_thread, &sig));
    submit(&qa, &a);
    CHECK(!pthread_join(th, NULL));
    fake_complete(NVN_GPU_DONE_OK);

    uint64_t st[10] = {0};
    rp_xq_gate_test_stats(st);
    printf("CPU gate defer: entered=%llu wait=%llu timeouts=%llu defer_ops=%llu pre_untouched=%d dst=0x%x copy=0x%x\n",
           (unsigned long long)st[0], (unsigned long long)st[2], (unsigned long long)st[3],
           (unsigned long long)st[5], sig.check_ok, pool[1], pool[2]);
    CHECK(!nvn_be_xq_any() && st[0] == 1 && st[3] == 0 && st[5] == 2);
    CHECK(sig.check_ok && pool[1] == 0x33333333u && pool[2] == 0x22222222u && mark == 9);

    // 负对照：关闭 nvk_xq_cpu_gate 后，相同跨线程 CPU 事件必须走停车路径
    CHECK(!nvn_be_shutdown_session());
    g_xq_cpu_gate_test = 0;
    nvn_be_pool_add(pool, sizeof pool);
    gate = 0; mark = 0;
    gate_register_other_thread(&gate, 1);
    submit(&qa, &a);
    rp_xq_gate_test_stats(st);
    printf("CPU gate off neg-ctrl: parked=%d entered=%llu\n", nvn_be_xq_any(), (unsigned long long)st[0]);
    CHECK(nvn_be_xq_any() && st[0] == 0);
    cpu_signal(&gate, 2);
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(!nvn_be_xq_any() && mark == 9);

    nvn_be_pool_del(pool);
    g_xq_cpu_gate_test = -1;
    CHECK(!nvn_be_shutdown_session());
}

// 2) 同线程 CPU 事件与混合/GPU 事件绝不进门控，必须走常规停车
static void t_cpu_gate_exclusions(void) {
    CHECK(!nvn_be_shutdown_session());
    g_xq_cpu_gate_test = 1;
    volatile uint32_t same_ev = 1, gpu_ev = 1;
    nvn_be_event_written(&same_ev);   // 同线程写
    gate_register_other_thread(&gpu_ev, 1);
    nvn_be_event_gpu_recorded(&gpu_ev);   // 标记 GPU 也写过

    stream a = {0}, b = {0};
    event(&a, &same_ev, NVN_EV_WAIT, 2); end(&a);
    event(&b, &gpu_ev, NVN_EV_WAIT, 2); end(&b);

    submit(&qa, &a);
    submit(&qb, &b);
    uint64_t st[10] = {0};
    rp_xq_gate_test_stats(st);
    printf("CPU gate exclusions: parked=%d entered=%llu\n", nvn_be_xq_any(), (unsigned long long)st[0]);
    CHECK(nvn_be_xq_any() && st[0] == 0);
    cpu_signal(&same_ev, 2);
    cpu_signal(&gpu_ev, 2);
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(!nvn_be_xq_any());
    g_xq_cpu_gate_test = -1;
    CHECK(!nvn_be_shutdown_session());
}

// 3) WaitEvent 之前已有非空命令（g_xq_batch_used=1）：拒绝进门控，计数 skip_dirty 并正常停车
static void t_cpu_gate_dirty_batch(void) {
    CHECK(!nvn_be_shutdown_session());
    g_xq_cpu_gate_test = 1;
    volatile uint32_t gate = 0;
    gate_register_other_thread(&gate, 1);

    stream a = {0};
    put(&a, OP_BARRIER, 4);
    event(&a, &gate, NVN_EV_WAIT, 2);
    end(&a);

    submit(&qa, &a);
    uint64_t st[10] = {0};
    rp_xq_gate_test_stats(st);
    printf("CPU gate dirty batch: parked=%d entered=%llu skip_dirty=%llu\n",
           nvn_be_xq_any(), (unsigned long long)st[0], (unsigned long long)st[7]);
    CHECK(nvn_be_xq_any() && st[0] == 0 && st[7] == 1);
    cpu_signal(&gate, 2);
    fake_complete(NVN_GPU_DONE_OK);
    CHECK(!nvn_be_xq_any());
    g_xq_cpu_gate_test = -1;
    CHECK(!nvn_be_shutdown_session());
}

// 4) 读写型 SSBO 当前提交登记（g->sub == sub）下，rp_buf_gate_resync 必须把 CPU_SIG 前的新脏页补录到 g_pre
static void t_cpu_gate_buf_resync_ssbo(void) {
    CHECK(!nvn_be_shutdown_session());
    pass_fresh();
    g_xq_cpu_gate_test = 1;
    g_pg_tracked = 1;
    memset(g_pmem, 0, sizeof g_pmem);
    memset(g_pg_gen, 0, sizeof g_pg_gen);
    uint32_t init_v = 0x12345678u;
    memcpy(g_pmem, &init_v, 4);
    g_dirty_written = ++g_dirty_now;
    g_pg_gen[0] = g_dirty_written;
    nvn_be_pool_add(g_pmem, sizeof g_pmem);

    // 先做一次普通提交：把 g_pmem 第 0 页同步进镜像并标干净
    stream warm = {0};
    q_env(&warm);
    g_fprog.nent[0] = 1;
    g_fprog.ent[0][0] = (nvn_gpu_layout_ent){
        .cls = NVN_GPU_RES_SSBO, .src_kind = NVN_RB_SBUFP, .src_reg = 0,
        .src_reg2 = UINT16_MAX, .access = NVN_GPU_ACC_R | NVN_GPU_ACC_W, .count = 1
    };
    p_bind_buf *sb = put(&warm, OP_BIND_SSBO, sizeof *sb);
    sb->stage = 0; sb->index = 0; sb->addr = (uint64_t)(uintptr_t)g_pmem; sb->size = PG;
    q_draw(&warm);
    end(&warm);
    submit(&qa, &warm);
    fake_complete(NVN_GPU_DONE_OK);

    // 第二笔：跨线程 CPU 事件进门控，绘制读写同一 SSBO（登记本次提交的 s->gw[0].sub == sub）；
    // 门控期间另一线程把 g_pmem 第 0 页改成 0x778899AA 并打 CPU_SIG，放行时 rp_buf_gate_resync 须经 g_pre 上传新值。
    volatile uint32_t gate = 0;
    gate_register_other_thread(&gate, 1);
    stream a = {0};
    event(&a, &gate, NVN_EV_WAIT, 2);
    q_draw(&a);
    end(&a);

    g_nbw = 0;
    g_gx_rec = 1; g_ngx = 0;
    struct gate_signaler sig = {
        .ev = &gate, .val = 2, .armed = 1,
        .write_dst = (uint32_t *)g_pmem, .write_val = 0x778899AAu, .bump_pg0 = 1,
    };
    pthread_t th;
    CHECK(!pthread_create(&th, NULL, gate_signal_thread, &sig));
    submit(&qa, &a);
    CHECK(!pthread_join(th, NULL));
    g_gx_rec = 0;
    fake_complete(NVN_GPU_DONE_OK);

    int saw_pre = 0;
    for (int i = 0; i < g_nbw; i++) {
        uint32_t head = 0;
        memcpy(&head, g_bw[i].head, 4);
        if (g_bw[i].pre && g_bw[i].off == 0 && head == 0x778899AAu) saw_pre = 1;
    }
    uint64_t st[10] = {0};
    rp_xq_gate_test_stats(st);
    printf("CPU gate SSBO resync: entered=%llu resync_pages=%llu saw_pre_newval=%d nbw=%d\n",
           (unsigned long long)st[0], (unsigned long long)st[9], saw_pre, g_nbw);
    CHECK(!nvn_be_xq_any() && st[0] == 1 && st[9] >= 1 && saw_pre);

    nvn_be_pool_del(g_pmem);
    g_xq_cpu_gate_test = -1;
    pass_fresh();
    CHECK(!nvn_be_shutdown_session());
}

// 5) 延迟句柄表（state_bind_handles_deferred）自适应门控：
//    静态表不早放（early=0, hdef_dirty=0）；检测到事件前改写后置 hdef_dirty=1；下一轮立即走早放（early=1）。
static void t_cpu_gate_hdef_adaptive(void) {
    CHECK(!nvn_be_shutdown_session());
    g_xq_cpu_gate_test = 1;
    uint64_t htbl[2] = {0x11ull, 0x22ull};
    volatile uint32_t gate = 0;
    gate_register_other_thread(&gate, 1);

    stream a = {0};
    event(&a, &gate, NVN_EV_WAIT, 2);
    p_bind_handles *bh = put(&a, OP_BIND_TEX, sizeof *bh + sizeof(p_bind_pool_bases));
    bh->stage = 1; bh->first = 0; bh->n = 2; bh->defer = 1; bh->src = (uint64_t)(uintptr_t)htbl;
    p_bind_pool_bases bases = {0, 0};
    memcpy(bh->h + bh->n, &bases, sizeof bases);
    end(&a);

    // 轮 1：静态表不改写
    struct gate_signaler s1 = {.ev = &gate, .val = 2, .armed = 1};
    pthread_t th;
    CHECK(!pthread_create(&th, NULL, gate_signal_thread, &s1));
    submit(&qa, &a);
    CHECK(!pthread_join(th, NULL));
    fake_complete(NVN_GPU_DONE_OK);
    uint64_t st[10] = {0};
    rp_xq_gate_test_stats(st);
    CHECK(st[0] == 1 && st[6] == 0 && st[8] == 0);

    // 轮 2：写事件线程在 CPU_SIG 前改写 htbl[0] → 释放核对发现变化，置 hdef_dirty=1
    a.n = 0;
    event(&a, &gate, NVN_EV_WAIT, 3);
    bh = put(&a, OP_BIND_TEX, sizeof *bh + sizeof(p_bind_pool_bases));
    bh->stage = 1; bh->first = 0; bh->n = 2; bh->defer = 1; bh->src = (uint64_t)(uintptr_t)htbl;
    memcpy(bh->h + bh->n, &bases, sizeof bases);
    end(&a);
    struct gate_signaler s2 = {.ev = &gate, .val = 3, .armed = 1, .write_dst = (uint32_t *)&htbl[0], .write_val = 0x55u};
    CHECK(!pthread_create(&th, NULL, gate_signal_thread, &s2));
    submit(&qa, &a);
    CHECK(!pthread_join(th, NULL));
    fake_complete(NVN_GPU_DONE_OK);
    rp_xq_gate_test_stats(st);
    CHECK(st[0] == 2 && st[6] == 0 && st[8] == 1);

    // 轮 3：hdef_dirty=1 已锁存，遇到延迟句柄绑定立刻走早放（early_rel +1）
    a.n = 0;
    event(&a, &gate, NVN_EV_WAIT, 4);
    bh = put(&a, OP_BIND_TEX, sizeof *bh + sizeof(p_bind_pool_bases));
    bh->stage = 1; bh->first = 0; bh->n = 2; bh->defer = 1; bh->src = (uint64_t)(uintptr_t)htbl;
    memcpy(bh->h + bh->n, &bases, sizeof bases);
    end(&a);
    struct gate_signaler s3 = {.ev = &gate, .val = 4, .armed = 1, .write_dst = (uint32_t *)&htbl[0], .write_val = 0x99u};
    CHECK(!pthread_create(&th, NULL, gate_signal_thread, &s3));
    submit(&qa, &a);
    CHECK(!pthread_join(th, NULL));
    fake_complete(NVN_GPU_DONE_OK);
    rp_xq_gate_test_stats(st);
    printf("CPU gate hdef adaptive: entered=%llu early_rel=%llu hdef_dirty=%llu bound=0x%llx\n",
           (unsigned long long)st[0], (unsigned long long)st[6], (unsigned long long)st[8],
           (unsigned long long)rp_S.tex[1][0]);
    CHECK(st[0] == 3 && st[6] == 1 && st[8] == 1 && (rp_S.tex[1][0] & 0xfffffu) == 0x99u);

    g_xq_cpu_gate_test = -1;
    CHECK(!nvn_be_shutdown_session());
}

// 6) 门控期内读写型 SSBO 已登记本次提交 GPU 写（g->sub == cur_sub）后，同一页被中途改脏并被后续绘制解析：
//    sync_run 必须按 gw_prev_covers_page 不跳过、sync_cpu_run 必须传 ignore_sub = cur_sub 经 g_pre 延拷；
//    释放后 g_pre 暂存片须拿到 CPU_SIG 前的最终值（即使之后不再触发新缺页，rp_buf_gate_resync 不介入）。
static int g_mid_ssbo_draw_n;
static void mid_ssbo_on_draw(void) {
    if (++g_mid_ssbo_draw_n == 1) {
        g_ngx = 0;   // 只统计 Draw 2（已登记本次提交 s->gw[0] 之后）是否经 g_pre 延拷
        uint32_t mid_v = 0x22222222u;
        memcpy(g_pmem, &mid_v, 4);
        g_dirty_written = ++g_dirty_now;
        g_pg_gen[0] = g_dirty_written;
    }
}
static void t_cpu_gate_mid_ssbo_sync_run(void) {
    CHECK(!nvn_be_shutdown_session());
    pass_fresh();
    g_xq_cpu_gate_test = 1;
    g_pg_tracked = 1;
    memset(g_pmem, 0, sizeof g_pmem);
    memset(g_pg_gen, 0, sizeof g_pg_gen);
    uint32_t init_v = 0x11111111u;
    memcpy(g_pmem, &init_v, 4);
    g_dirty_written = ++g_dirty_now;
    g_pg_gen[0] = g_dirty_written;
    nvn_be_pool_add(g_pmem, sizeof g_pmem);

    // 预热：把第 0 页同步进镜像并标干净
    stream warm = {0};
    q_env(&warm);
    g_fprog.nent[0] = 1;
    g_fprog.ent[0][0] = (nvn_gpu_layout_ent){
        .cls = NVN_GPU_RES_SSBO, .src_kind = NVN_RB_SBUFP, .src_reg = 0,
        .src_reg2 = UINT16_MAX, .access = NVN_GPU_ACC_R | NVN_GPU_ACC_W, .count = 1
    };
    p_bind_buf *sb = put(&warm, OP_BIND_SSBO, sizeof *sb);
    sb->stage = 0; sb->index = 0; sb->addr = (uint64_t)(uintptr_t)g_pmem; sb->size = PG;
    q_draw(&warm);
    end(&warm);
    submit(&qa, &warm);
    fake_complete(NVN_GPU_DONE_OK);

    // 门控提交：Draw 1 登记 s->gw[0]（sub == cur_sub），随后 mid_ssbo_on_draw 改脏第 0 页；
    // Draw 2 再次解析第 0 页（重绑触发解析），必须经 g_pre 分配暂存片并登记延拷。
    volatile uint32_t gate = 0;
    gate_register_other_thread(&gate, 1);
    stream a = {0};
    event(&a, &gate, NVN_EV_WAIT, 2);
    q_draw(&a);
    sb = put(&a, OP_BIND_SSBO, sizeof *sb);
    sb->stage = 0; sb->index = 0; sb->addr = (uint64_t)(uintptr_t)g_pmem; sb->size = PG;
    q_draw(&a);
    end(&a);

    g_mid_ssbo_draw_n = 0;
    g_prebind_observe_draw = mid_ssbo_on_draw;
    g_gx_rec = 1; g_ngx = 0;
    // bump_pg0 = 0：模拟写线程在 CPU_SIG 前落最终值但未再产生新缺页，确保只有 Draw 2 的 g_pre 延拷能把它带进镜像
    struct gate_signaler sig = {
        .ev = &gate, .val = 2, .armed = 1,
        .write_dst = (uint32_t *)g_pmem, .write_val = 0x55667788u, .bump_pg0 = 0,
    };
    pthread_t th;
    CHECK(!pthread_create(&th, NULL, gate_signal_thread, &sig));
    submit(&qa, &a);
    CHECK(!pthread_join(th, NULL));
    g_prebind_observe_draw = NULL;
    g_gx_rec = 0;
    fake_complete(NVN_GPU_DONE_OK);

    int saw_arena_newval = 0;
    for (int i = 0; i < g_ngx; i++) {
        if (g_gx[i].op == 'c' && g_gx[i].s == &g_arena_buf && g_gx[i].doff == 0 && g_gx[i].n == PG) {
            uint32_t head = 0;
            memcpy(&head, g_arena + g_gx[i].soff, 4);
            if (head == 0x55667788u) saw_arena_newval = 1;
        }
    }
    uint64_t st[10] = {0};
    rp_xq_gate_test_stats(st);
    printf("CPU gate mid-SSBO sync_run: entered=%llu copy_n=%llu resync=%llu ngx=%d saw_arena_newval=%d\n",
           (unsigned long long)st[0], (unsigned long long)st[4], (unsigned long long)st[9], g_ngx, saw_arena_newval);
    CHECK(!nvn_be_xq_any() && st[0] == 1 && st[4] >= 1 && st[9] == 0 && saw_arena_newval);

    nvn_be_pool_del(g_pmem);
    g_xq_cpu_gate_test = -1;
    pass_fresh();
    CHECK(!nvn_be_shutdown_session());
}

// 7) 门控期内延迟 OP_UPDATE_UB 与缓冲解析的交互：
//    a) 改写无关地址（other_pool）不触发早放（early_rel == 0），避免纯 UBO 误卡顿；
//    b) 改写与后续镜像解析重叠的地址（g_pmem）必须触发 rp_xq_gate_wait_early()（early_rel == 1），
//       落地新值后再同步镜像，镜像收到 0xCAFE1234。
static void t_cpu_gate_defer_ub_then_resolve(void) {
    CHECK(!nvn_be_shutdown_session());
    pass_fresh();
    g_xq_cpu_gate_test = 1;
    // 宿主单测无 mprotect 缺页信号，rp_op_update_ub 的 memcpy 不会自动推进 g_pg_gen；
    // 设 g_pg_tracked = 0 让每次新提交的 rp_buf_resolve 真实读取客体内存并同步到镜像，
    // 从而同时验证「未提前放行就会拷到旧值 0x11111111，早放落地后拷到 0xCAFE1234」。
    g_pg_tracked = 0;
    static _Alignas(4096) uint32_t other_pool[1024];
    memset(other_pool, 0, sizeof other_pool);
    other_pool[0] = 0xBBBBBBBBu;
    memset(g_pmem, 0, sizeof g_pmem);
    uint32_t init_v = 0x11111111u;
    memcpy(g_pmem, &init_v, 4);
    nvn_be_pool_add(g_pmem, sizeof g_pmem);
    nvn_be_pool_add(other_pool, sizeof other_pool);

    // 预热：把 g_pmem 第 0 页作为只读 SSBO 同步进镜像
    stream warm = {0};
    q_env(&warm);
    g_fprog.nent[0] = 1;
    g_fprog.ent[0][0] = (nvn_gpu_layout_ent){
        .cls = NVN_GPU_RES_SSBO, .src_kind = NVN_RB_SBUFP, .src_reg = 0,
        .src_reg2 = UINT16_MAX, .access = NVN_GPU_ACC_R, .count = 1
    };
    p_bind_buf *sb = put(&warm, OP_BIND_SSBO, sizeof *sb);
    sb->stage = 0; sb->index = 0; sb->addr = (uint64_t)(uintptr_t)g_pmem; sb->size = PG;
    q_draw(&warm);
    end(&warm);
    submit(&qa, &warm);
    fake_complete(NVN_GPU_DONE_OK);

    // 轮 A：延迟 OP_UPDATE_UB 写 other_pool，绘制解析 g_pmem → 不应早放
    volatile uint32_t gate = 0;
    gate_register_other_thread(&gate, 1);
    stream a = {0};
    event(&a, &gate, NVN_EV_WAIT, 2);
    put_update_ub_u32(&a, (uint64_t)(uintptr_t)&other_pool[0], 0x44444444u);
    sb = put(&a, OP_BIND_SSBO, sizeof *sb);
    sb->stage = 0; sb->index = 0; sb->addr = (uint64_t)(uintptr_t)g_pmem; sb->size = PG;
    q_draw(&a);
    end(&a);

    struct gate_signaler sa = {
        .ev = &gate, .val = 2, .armed = 1,
        .check_dst = &other_pool[0], .check_expect = 0xBBBBBBBBu,
    };
    pthread_t th;
    g_gx_rec = 1; g_ngx = 0;
    CHECK(!pthread_create(&th, NULL, gate_signal_thread, &sa));
    submit(&qa, &a);
    CHECK(!pthread_join(th, NULL));
    g_gx_rec = 0;
    fake_complete(NVN_GPU_DONE_OK);
    uint64_t st[10] = {0};
    rp_xq_gate_test_stats(st);
    CHECK(st[0] == 1 && st[5] == 1 && st[6] == 0 && sa.check_ok && other_pool[0] == 0x44444444u);

    // 轮 B：延迟 OP_UPDATE_UB 写 g_pmem，随后绘制解析 g_pmem → 必须触发早放并在同步前落地 0xCAFE1234
    stream b = {0};
    event(&b, &gate, NVN_EV_WAIT, 3);
    put_update_ub_u32(&b, (uint64_t)(uintptr_t)g_pmem, 0xCAFE1234u);
    sb = put(&b, OP_BIND_SSBO, sizeof *sb);
    sb->stage = 0; sb->index = 0; sb->addr = (uint64_t)(uintptr_t)g_pmem; sb->size = PG;
    q_draw(&b);
    end(&b);

    g_nbw = 0;
    struct gate_signaler sb_sig = {
        .ev = &gate, .val = 3, .armed = 1,
        .check_dst = (uint32_t *)g_pmem, .check_expect = 0x11111111u,
    };
    CHECK(!pthread_create(&th, NULL, gate_signal_thread, &sb_sig));
    submit(&qa, &b);
    CHECK(!pthread_join(th, NULL));
    fake_complete(NVN_GPU_DONE_OK);

    uint32_t ram_v = 0;
    memcpy(&ram_v, g_pmem, 4);
    int saw_mirror_cafe = 0;
    for (int i = 0; i < g_nbw; i++) {
        uint32_t head = 0;
        memcpy(&head, g_bw[i].head, 4);
        if (g_bw[i].off == 0 && head == 0xCAFE1234u) saw_mirror_cafe = 1;
    }
    rp_xq_gate_test_stats(st);
    printf("CPU gate defer UB then resolve: entered=%llu defer_ops=%llu early_rel=%llu pre_ok=%d ram=0x%x mirror_ok=%d nbw=%d\n",
           (unsigned long long)st[0], (unsigned long long)st[5], (unsigned long long)st[6],
           sb_sig.check_ok, ram_v, saw_mirror_cafe, g_nbw);
    CHECK(!nvn_be_xq_any() && st[0] == 2 && st[5] == 2 && st[6] == 1 && sb_sig.check_ok && ram_v == 0xCAFE1234u && saw_mirror_cafe);

    nvn_be_pool_del(other_pool);
    nvn_be_pool_del(g_pmem);
    g_xq_cpu_gate_test = -1;
    pass_fresh();
    CHECK(!nvn_be_shutdown_session());
}

int main(void) {
    rp_perf_refresh();
    t_order();
    t_nested();
    t_tail(0, TAIL_NEXT); t_tail(1, TAIL_NEXT);
    t_tail(1, TAIL_FINALIZE); t_tail(0, TAIL_SHUTDOWN);
    t_owed();
    t_recorded(0); t_recorded(1);
    t_recorded_point();
    t_cmd_wait(0); t_cmd_wait(1);
    t_cmd_cycle(0); t_cmd_cycle(1);
    t_cycle3();
    t_mixed_cycle();
    t_many_signals();
    t_finalize();
    t_release();
    t_shutdown();
    t_prefix();
    t_pending();
    t_worker();
    t_late();
    t_signal_deferred();
    t_signal_syncwait();
    t_signal_wakes_waiter();
    t_signal_spin_present();
    t_cpu_gate_defer_and_off();
    t_cpu_gate_exclusions();
    t_cpu_gate_dirty_batch();
    t_cpu_gate_buf_resync_ssbo();
    t_cpu_gate_hdef_adaptive();
    t_cpu_gate_mid_ssbo_sync_run();
    t_cpu_gate_defer_ub_then_resolve();
    CHECK(!nvn_be_shutdown_session());
    printf("%s t_rp_xqueue：%d 项检查，%d 项不通\n", g_fail ? "✗" : "✓", g_checks, g_fail);
    return g_fail != 0;
}
