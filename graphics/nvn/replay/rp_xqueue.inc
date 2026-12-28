// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 多条 NVN 队列共用一条后端时间线。未满足的 WAIT 只截断当前队列，不能占住
// GPU 等排在自己后面的信号。队列操作由 HLE 提交锁串行化，完成回调不取提交锁。

// 事件写仍归 sub_done。交后端后 post 表不再扩容，按提交顺序串起有事件的段，
// 不再复制一份有容量上限的在途表。写回和推进游标在同一把锁下，ADD 不会算两遍。
static pthread_mutex_t g_ev_mu = PTHREAD_MUTEX_INITIALIZER;
// 停靠读数（只计数、不改行为）：停了几次、停着时又排进几笔提交、由谁恢复（提交线程回放时 / 提交以外：CPU 发信号、SyncWait 超时、Finish、上屏）、
// 停了多久、强制放行几次。每 300 帧一行累计值，0 也打。队列操作都持 HLE 提交锁，计数不另加锁。
static uint64_t g_xqs_park, g_xqs_queued, g_xqs_res_sub, g_xqs_res_out, g_xqs_parked_ns, g_xqs_forced, g_xqs_last_frame;
static int g_xqs_in_submit;
static _Atomic uint64_t g_xqs_owed_waits, g_xqs_owed_wait_ns;   // SyncWait 在 CPU 上等欠着的栅栏（不持提交锁，原子计）
static struct sub *g_ev_head, *g_ev_tail;

// 来源仅用于判断直接回放能否短等 CPU、以及放行诊断。录到信号不等于提交了信号。
enum { EV_CPU = 1, EV_GPU = 2, EV_SOURCES = 256 };
static struct { volatile uint32_t *val; unsigned flags; long cpu_tid; } g_ev_sources[EV_SOURCES];
static pthread_cond_t g_ev_cv = PTHREAD_COND_INITIALIZER;
static unsigned ev_source(volatile uint32_t *val, unsigned add) {
    size_t i = ((uintptr_t)val >> 2) % EV_SOURCES;
    if (g_ev_sources[i].val != val) {
        if (!add) return 0;
        g_ev_sources[i].val = val;
        g_ev_sources[i].flags = 0;
        g_ev_sources[i].cpu_tid = 0;
    }
    if (add & EV_CPU) g_ev_sources[i].cpu_tid = (long)(uintptr_t)pthread_self();
    return g_ev_sources[i].flags |= add;
}
static int ev_source_cpu_other_locked(volatile uint32_t *val) {
    if (!val) return 0;
    size_t i = ((uintptr_t)val >> 2) % EV_SOURCES;
    return g_ev_sources[i].val == val &&
           g_ev_sources[i].flags == EV_CPU &&
           g_ev_sources[i].cpu_tid != 0 &&
           g_ev_sources[i].cpu_tid != (long)(uintptr_t)pthread_self();
}
void nvn_be_event_gpu_recorded(volatile uint32_t *val) {
    if (!val) return;
    pthread_mutex_lock(&g_ev_mu);
    ev_source(val, EV_GPU);
    pthread_mutex_unlock(&g_ev_mu);
}
void nvn_be_event_written(volatile uint32_t *val) {
    if (!val) return;
    pthread_mutex_lock(&g_ev_mu);
    ev_source(val, EV_CPU);
    pthread_cond_broadcast(&g_ev_cv);
    pthread_mutex_unlock(&g_ev_mu);
}

static void ev_submit(struct sub *s) {
    pthread_mutex_lock(&g_ev_mu);
    if (g_ev_tail) g_ev_tail->ev_next = s;
    else g_ev_head = s;
    g_ev_tail = s;
    s->ev_live = 1;
    pthread_mutex_unlock(&g_ev_mu);
}

static void ev_land(struct sub *s, int i) {
    struct post *p = &s->p[i];
    pthread_mutex_lock(&g_ev_mu);
    if (s->ev_live) {
        void *guest = (void *)p->val;
        uint32_t *event = rp_rw_ptr(guest, sizeof *event);
        if (p->mode == 1) __atomic_fetch_add(event, p->v, __ATOMIC_SEQ_CST);
        else __atomic_store_n(event, p->v, __ATOMIC_SEQ_CST);
        s->ev_cursor = i + 1;
        rp_rw_written(guest, event, sizeof *event);
    }
    pthread_mutex_unlock(&g_ev_mu);
}

// 成功与失败都恰好一次。后端按序回调；收局时已脱链的旧段不再碰新局。
static void ev_retire(struct sub *s) {
    pthread_mutex_lock(&g_ev_mu);
    if (s->ev_live) {
        // 正常完成总是队首。提交当场失败的回调只撤它自己，保留先前的在途写。
        struct sub *prev = NULL;
        for (struct sub *p = g_ev_head; p != s; p = p->ev_next) prev = p;
        if (prev) prev->ev_next = s->ev_next;
        else g_ev_head = s->ev_next;
        if (g_ev_tail == s) g_ev_tail = prev;
        s->ev_live = 0;
    }
    pthread_mutex_unlock(&g_ev_mu);
}

typedef struct { volatile uint32_t *val; uint32_t mode, v; } xq_wait;
static uint32_t ev_fold(const struct sub *s, volatile uint32_t *val, uint32_t cur) {
    for (int i = s->ev_cursor; i < s->n; i++) {
        const struct post *p = &s->p[i];
        if (p->val == val) cur = p->mode == 1 ? cur + p->v : p->v;
    }
    return cur;
}

static int ev_ready_locked(xq_wait w) {
    struct rp_rec *const R = rp_rec_cur;
    uint32_t cur = __atomic_load_n((uint32_t *)rp_rw_ptr((const void *)w.val, 4), __ATOMIC_SEQ_CST);
    for (const struct sub *s = g_ev_head; s; s = s->ev_next) cur = ev_fold(s, w.val, cur);
    if (g_sub && g_sub->has_events) cur = ev_fold(g_sub, w.val, cur);
    return w.mode == 1 ? (int32_t)(cur - w.v) >= 0 : cur == w.v;
}

static int ev_ready(xq_wait w) {
    rp_rw_scope(1);
    pthread_mutex_lock(&g_ev_mu);
    int ok = ev_ready_locked(w);
    pthread_mutex_unlock(&g_ev_mu);
    rp_rw_scope(-1);
    return ok;
}
// 后端只有整段栅栏，不能在唯一的 GPU 队列上等后面的提交。直接回放仅对
// 已知的 CPU 写者限时等一次，强制排空持提交锁，不能阻塞后续提交。
static void ev_release(xq_wait w, const char *why, int direct) {
    rp_rw_scope(1);
    pthread_mutex_lock(&g_ev_mu);
    if (direct && ev_source(w.val, 0) == EV_CPU) {
        uint64_t until = mono_now_ns() + 100000000ull;
        while (!ev_ready_locked(w) && ev_source(w.val, 0) == EV_CPU)
            if (mono_cond_wait_until(&g_ev_cv, &g_ev_mu, until)) break;
    }
    unsigned source = ev_source(w.val, 0);
    int ready = ev_ready_locked(w);
    pthread_mutex_unlock(&g_ev_mu);
    rp_rw_scope(-1);
    if (ready) return;
    g_xqs_forced++;
    char msg[320];
    snprintf(msg, sizeof msg, "跨队列等待未满足，强制放行：%s (event=%p mode=%u value=%u cpu=%d gpu=%d)",
             why, (void *)w.val, w.mode, w.v, !!(source & EV_CPU), !!(source & EV_GPU));
    red("%s", msg);
}

// 每项保留一次原始提交的边界。重停时只替换队首，后面的提交仍各自开段。
typedef struct xq_state {
    struct xq_state *next;
    void *q;
    struct rp_state s;
    struct rp_target r;
    struct rp_pass_binding binding;
    int skip, active, counting;
    uint32_t np, cap;
    uint64_t pend[];
} xq_state;

// 普通提交也可能停在任意一条 WAIT 上。复用提交前的快照，正常路径不逐笔分配。
static xq_state *g_xq_outer;
typedef struct xq_fence {
    struct xq_fence *next;
    fsync_t ref;
} xq_fence;

enum { XQ_WATCHDOG = 256 };
typedef struct xq_work {
    struct xq_work *next;
    xq_state *state;
    xq_wait wait;
    uint64_t ticket, through;   // 重新停靠保留原提交的编号。QueueWaitSync 只等到指定栅栏
    fsync_t point;             // 命令内栅栏在同一提交再次停靠前就可能发布
    xq_fence *fences;
    uint64_t since, t0;   // t0：建项时刻（停靠读数：恢复时累计停了多久）
    volatile uint32_t **sig;
    unsigned nsig, sig_cap;
    int n;
    uint64_t h[];
} xq_work;
typedef struct xq {
    struct xq *next;
    void *q;
    xq_work *head, *tail;
    struct xq *todo;
    int seen;
} xq;
static xq *g_xq;
static int g_xq_graph_dirty;
static uint64_t g_xq_ticket, g_xq_subs;
static pthread_mutex_t g_xq_mu = PTHREAD_MUTEX_INITIALIZER;   // 跨线程 any 与欠账查询
static struct xq_piece {
    void *q;
    const xq_state *state;
    const xq_work *work;
    xq_work *park;
} *g_xq_cur;

static xq *xq_find(void *q) {
    for (xq *e = g_xq; e; e = e->next) if (e->q == q) return e;
    return NULL;
}
static void *xq_alloc(size_t n) {
    void *p = calloc(1, n);
    if (!p) { red("%s", "跨队列等待：无法保留提交，回放中止"); abort(); }
    return p;
}
static xq_state *xq_state_save(xq_state *x) {
    if (!x || x->cap < g_rc_npend) {
        free(x);
        x = xq_alloc(sizeof *x + (size_t)g_rc_npend * sizeof *x->pend);
        x->cap = g_rc_npend;
    }
    x->s = rp_S;
    x->r = rp_R;
    if (rp_pass_binding_save) rp_pass_binding_save(&x->binding);
    x->skip = g_rc_skip;
    x->active = g_rc_active;
    x->counting = g_occ_counting;
    x->np = g_rc_npend;
    // 本编译单元可能从不登记时间戳报告（g_rc_pend 一直是 NULL、np 一直是 0）：带上指针判断，GCC 加固检查才不会判 memcpy 收到空指针。
    if (x->np && g_rc_pend) memcpy(x->pend, g_rc_pend, (size_t)x->np * sizeof *x->pend);
    return x;
}
static void xq_state_load(const xq_state *x) {
    // 整份替换也要换所有绑定代号（含分离贴图），不能命中另一队列的缓存。
    rp_state_reset();
    rp_S = x->s;
    rp_R = x->r;
    if (rp_pass_binding_load) rp_pass_binding_load(&x->binding);
    g_rc_skip = x->skip;
    g_rc_active = x->active;
    g_occ_counting = x->counting;
    // pend 的底层数组只扩不缩，容量至少是保存这份快照时的长度。
    g_rc_npend = x->np;
    if (x->np && g_rc_pend) memcpy(g_rc_pend, x->pend, (size_t)x->np * sizeof *x->pend);
}
static xq *xq_get(void *q) {
    xq *e = xq_find(q);
    if (!e) {
        e = xq_alloc(sizeof *e);
        e->q = q;
        pthread_mutex_lock(&g_xq_mu);
        e->next = g_xq;
        g_xq = e;
        pthread_mutex_unlock(&g_xq_mu);
    }
    return e;
}
static void xq_drop(xq *e) {
    pthread_mutex_lock(&g_xq_mu);
    xq **link = &g_xq;
    while (*link != e) link = &(*link)->next;
    *link = e->next;
    pthread_mutex_unlock(&g_xq_mu);
    free(e);
}
int nvn_be_xq_any(void) {
    pthread_mutex_lock(&g_xq_mu);
    int any = g_xq != NULL;
    pthread_mutex_unlock(&g_xq_mu);
    return any;
}
static xq_work *xq_work_new(int n) {
    xq_work *w = xq_alloc(sizeof *w + (size_t)n * sizeof *w->h);
    w->since = g_xq_subs;
    w->t0 = mono_now_ns();
    w->ticket = ++g_xq_ticket;
    w->n = n;
    return w;
}
// 欠账与提交分开存放。SyncWait / Finalize 不持提交锁，不能让它们访问正在回放的队首。
typedef struct xq_owed {
    struct xq_owed *next;
    sync_t *s;
    uint32_t gen;
    void *q;
    uint64_t ticket;
    int recorded;
} xq_owed;
static xq_owed *g_owed;
static pthread_cond_t g_xq_cv = PTHREAD_COND_INITIALIZER;
// CPU 事件信号（nvnEventSignal）只记一笔，不在打信号的线程上回放：原先游戏线程持提交锁当场把停住的队列整段回放，
//   上屏线程的提交被同一把锁挡住（真机慢帧：上屏线程在 CPU 上 6 毫秒、不在 176 毫秒）。回放留给下一次提交（xq_submit 先恢复）、
//   冲刷点（QueueFinish / present / Finalize 经 nvn_be_xq_flush）、CPU 等欠的栅栏前（nvnSyncWait）与读事件值（nvnEventGetValue）。
static _Atomic int g_xq_sig;
static uint64_t g_xqs_sig_wakes;   // 欠栅栏的 CPU 等待被信号叫醒、自己去放行的次数（单测按次数判，不量墙钟）
void nvn_be_xq_note_signal(void) {   // 顺手叫醒在等欠栅栏的 CPU 线程（nvn_be_xq_owed_wait）：它自己放行，不白等到 100 毫秒
    atomic_store_explicit(&g_xq_sig, 1, memory_order_release);
    pthread_mutex_lock(&g_xq_mu); pthread_cond_broadcast(&g_xq_cv); pthread_mutex_unlock(&g_xq_mu);
}
int nvn_be_xq_signal_pending(void) { return atomic_load_explicit(&g_xq_sig, memory_order_acquire); }
uint64_t nvn_be_xq_sig_wakes(void) { pthread_mutex_lock(&g_xq_mu); uint64_t n = g_xqs_sig_wakes; pthread_mutex_unlock(&g_xq_mu); return n; }   // 单测读数
static xq_owed **xq_owed_locked(const void *s) {
    xq_owed **p = &g_owed;
    while (*p && (*p)->s != s) p = &(*p)->next;
    return p;
}
static int xq_owe(void *q, uint64_t ticket, sync_t *s, uint32_t recorded_gen) {
    pthread_mutex_lock(&g_xq_mu);
    // 与 Finalize 的摘表互斥。重新围栏先撤旧值，迟到发布仍由 sync_publish_gen 核代号。
    pthread_mutex_lock(&g_synct.mu);
    const sync_slot_t *slot = sync_find_locked(s);
    uint32_t gen = slot && (!recorded_gen || slot->gen == recorded_gen) ? slot->gen : 0;
    if (gen) {
        __atomic_store_n(&s->fenced, 0, __ATOMIC_RELEASE);
        __atomic_store_n(&s->ext_ev, NULL, __ATOMIC_RELAXED);
    }
    pthread_mutex_unlock(&g_synct.mu);
    if (gen) {
        xq_owed **p = xq_owed_locked(s);
        if (!*p) *p = xq_alloc(sizeof **p);
        **p = (xq_owed){(*p)->next, s, gen, q, ticket, recorded_gen != 0};
    }
    pthread_mutex_unlock(&g_xq_mu);
    return gen != 0;
}
int nvn_be_xq_fence(void *q, void *sv) {
    xq *e = xq_find(q);
    if (!sv) return 0;
    if (!e) {
        // 另一条队列重新围栏将由 HLE 立即发布，旧欠账不能覆盖这个新值。
        if (g_xq) nvn_be_xq_sync_forget(sv);
        return 0;
    }
    return xq_owe(q, e->tail->ticket, sv, 0);
}
static void xq_remove_owed(xq_owed **p) {
    xq_owed *old = *p;
    *p = old->next;
    free(old);
    pthread_cond_broadcast(&g_xq_cv);
}
static void xq_publish_owed(uint64_t ticket, uint64_t fence) {
    pthread_mutex_lock(&g_xq_mu);
    for (xq_owed **p = &g_owed; *p; ) {
        xq_owed *o = *p;
        if (o->ticket != ticket) { p = &o->next; continue; }
        // CALL 重定向可能使预扫的记录消失；不能把未执行的命令当队尾栅栏发布。
        if (!o->recorded) sync_publish_gen(o->s, o->gen, fence, NULL, 0, SYNC_SRC_XQ);
        else red("%s", "跨队列等待：预扫的命令栅栏未回放，撤销欠账");
        xq_remove_owed(p);
    }
    pthread_mutex_unlock(&g_xq_mu);
}
void nvn_be_xq_sync_forget(const void *s) {
    pthread_mutex_lock(&g_xq_mu);
    xq_owed **p = xq_owed_locked(s);
    if (*p) xq_remove_owed(p);
    pthread_mutex_unlock(&g_xq_mu);
}
int nvn_be_xq_owed(const void *s, void **q) {
    pthread_mutex_lock(&g_xq_mu);
    xq_owed *o = *xq_owed_locked(s);
    int found = o != NULL;
    if (found && q) *q = o->q;
    pthread_mutex_unlock(&g_xq_mu);
    return found;
}
int nvn_be_xq_owed_wait(const void *s, uint64_t ns) {
    const uint64_t now = mono_now_ns();
    const uint64_t deadline = ns > UINT64_MAX - now ? UINT64_MAX : now + ns;
    pthread_mutex_lock(&g_xq_mu);
    const xq_owed *o = *xq_owed_locked(s);
    uint32_t gen = o ? o->gen : 0;
    int sig = 0;
    while (o && o->gen == gen) {
        if (atomic_load_explicit(&g_xq_sig, memory_order_acquire)) { sig = 1; g_xqs_sig_wakes++; break; }
        int rc = mono_cond_wait_until(&g_xq_cv, &g_xq_mu, deadline);
        o = *xq_owed_locked(s);
        if (rc) break;
    }
    int released = !o || o->gen != gen ? 1 : sig ? 2 : 0;   // 2 = 有信号待放行：调用方持提交锁 resume_ready 后再看
    pthread_mutex_unlock(&g_xq_mu);
    atomic_fetch_add_explicit(&g_xqs_owed_waits, 1, memory_order_relaxed);
    { const uint64_t t = mono_now_ns(); if (t > now) atomic_fetch_add_explicit(&g_xqs_owed_wait_ns, t - now, memory_order_relaxed); }
    return released;
}

static int xq_has_fence(const xq_work *w, fsync_t ref) {
    for (xq_fence *p = w ? w->fences : NULL; p; p = p->next)
        if (p->ref.s == ref.s && p->ref.gen == ref.gen) return 1;
    return 0;
}
static void xq_register(void *q, xq_work *w, const xq_work *prior) {
    for (xq_fence *p = w->fences; p; p = p->next) {
        // 重停时已登记过的记录不能夺回后来别的队列重围的同步对象。
        if (!xq_has_fence(prior, p->ref)) xq_owe(q, w->ticket, p->ref.s, p->ref.gen);
    }
}
static void fsync_publish(uint64_t f) {
    for (int i = 0; i < g_nfsync; i++) {
        fsync_t ref = g_fsync[i];
        if (g_xq_cur && xq_has_fence(g_xq_cur->park, ref)) continue;
        const xq_work *work = g_xq_cur ? g_xq_cur->work : NULL;
        if (!work && !g_xq) {
            sync_publish_gen(ref.s, ref.gen, f, NULL, 0, SYNC_SRC_REPLAY);
            continue;
        }
        pthread_mutex_lock(&g_xq_mu);
        xq_owed **p = xq_owed_locked(ref.s);
        // 旧的已排队记录只能结自己的账。后来重新围栏或 Finalize 之后不能覆盖新对象。
        if (!xq_has_fence(work, ref) || (*p && (*p)->recorded && (*p)->ticket == work->ticket && (*p)->gen == ref.gen)) {
            if (sync_publish_gen(ref.s, ref.gen, f, NULL, 0, SYNC_SRC_REPLAY) && *p) xq_remove_owed(p);
        }
        pthread_mutex_unlock(&g_xq_mu);
    }
    g_nfsync = 0;
}
static void xq_work_free(xq_work *w) {
    while (w->fences) {
        xq_fence *p = w->fences;
        w->fences = p->next;
        free(p);
    }
    free(w->sig);
    free(w->state);
    free(w);
}

// 同队列下一笔继承绑定，但条件渲染账按原提交边界重开。
static xq_state *xq_next_state(void) {
    xq_state *x = xq_state_save(NULL);
    x->skip = x->active = 0;
    x->np = 0;
    return x;
}
// 恢复结束时要还原外层调用方。若下一笔尚未到达，保留一份只给本队列
// 消费的状态。它不属于停靠表，不应使 xq_any 为真或让新栅栏记成欠账。
static xq_state *g_xq_saved;
static xq_state *xq_take_state(void *q) {
    for (xq_state **p = &g_xq_saved; *p; p = &(*p)->next) {
        xq_state *x = *p;
        if (x->q != q) continue;
        *p = x->next;
        x->next = NULL;
        return x;
    }
    return NULL;
}
static void xq_handoff(xq *e, xq_state *x) {
    if (e->head) e->head->state = x;
    else {
        x->q = e->q;
        x->next = g_xq_saved;
        g_xq_saved = x;
    }
}
static void xq_append(xq *e, xq_work *w) {
    if (w->nsig || w->through) g_xq_graph_dirty = 1;
    if (e->tail) e->tail->next = w;
    else e->head = w;
    e->tail = w;
}
// 两种 WaitSync 都锁定所等的那次提交。命令栅栏还要记下记录点，
// 因为同一笔提交在这道栅栏发布后仍可能再次停靠。
static xq_work *xq_wait_work(void *owner, const void *sync, int n) {
    pthread_mutex_lock(&g_xq_mu);
    const xq_owed *o = *xq_owed_locked(sync);
    xq_work *w = NULL;
    if (o && o->q == owner) {
        w = xq_work_new(n);
        w->through = o->ticket;
        if (o->recorded) w->point = (fsync_t){o->s, o->gen};
    }
    pthread_mutex_unlock(&g_xq_mu);
    return w;
}
void nvn_be_xq_wait_queue(void *q, void *owner, const void *sync) {
    if (q == owner) return;
    xq_work *w = xq_wait_work(owner, sync, 0);
    if (!w) return;
    xq *e = xq_get(q);
    if (!e->head) {
        w->state = xq_take_state(q);
        if (!w->state) w->state = xq_next_state();
    }
    xq_append(e, w);
}
static xq *xq_dependency(const xq_work *w) {
    if (!w->through) return NULL;
    // 只存全局唯一的提交号，不保留被等队列的指针（QueueFinalize 后地址可复用）。
    for (xq *e = g_xq; e; e = e->next) {
        if (e->head->ticket > w->through || e->tail->ticket < w->through) continue;
        for (const xq_work *p = e->head; p && p->ticket <= w->through; p = p->next)
            if (p->ticket == w->through) return !w->point.s || xq_has_fence(p, w->point) ? e : NULL;
    }
    return NULL;
}
static int xq_ready(const xq_work *w) {
    return w->wait.val ? ev_ready(w->wait) : !xq_dependency(w);
}

// 只在停靠或排到已停靠的队列后面时扫一次。记信号地址，不在其它队列回放时
// 反复解引用旧流。CALL 按设备地址解析，深度同 exec_list，跳转环有全局步数上限。
static int xq_signals(const xq_work *w, volatile uint32_t *val) {
    for (; w; w = w->next) {
        for (unsigned i = 0; i < w->nsig; i++) if (w->sig[i] == val) return 1;
    }
    return 0;
}
static void xq_sig_walk(xq_work *w, const uint8_t *p, unsigned depth, unsigned *budget) {
    while (p) {
        if (!*budget) { red("%s", "跨队列等待：命令预扫超过步数上限"); return; }
        --*budget;
        op_hdr h; memcpy(&h, p, sizeof h);
        if (rec_bad(h) || h.op == OP_END) return;
        const uint8_t *a = p + 8;
        if (h.op == OP_JUMP && h.size >= 16) { memcpy(&p, a, 8); continue; }
        if (h.op == OP_CALL && h.size >= 16 && depth < 64) {
            uint64_t t;
            if (nvn_cmd_call_resolve_rec(a, h.size, &t) >= 0)
                xq_sig_walk(w, (const uint8_t *)(uintptr_t)t, depth + 1, budget);
        }
        if (h.op == OP_FENCE_SYNC && h.size >= 24) {
            fsync_t ref; uint64_t gen;
            memcpy(&ref.s, a, 8); memcpy(&gen, a + 8, 8); ref.gen = (uint32_t)gen;
            if (ref.s && ref.gen && !xq_has_fence(w, ref)) {
                xq_fence *f = xq_alloc(sizeof *f);
                *f = (xq_fence){w->fences, ref};
                w->fences = f;
            }
        }
        if (h.op == OP_SIGNAL_EVENT && h.size >= 24) {
            volatile uint32_t *val; uint32_t mode;
            memcpy(&val, a, 8); memcpy(&mode, a + 8, 4);
            if (!(mode & NVN_EV_WAIT)) {
                // 表满不能当成「发所有事件」，否则无环的队列也会被强制放行。
                if (w->nsig == w->sig_cap) {
                    w->sig_cap = w->sig_cap ? w->sig_cap * 2 : 8;
                    volatile uint32_t **v = xq_alloc(w->sig_cap * sizeof *v);
                    if (w->nsig) memcpy(v, w->sig, w->nsig * sizeof *v);
                    free(w->sig);
                    w->sig = v;
                }
                w->sig[w->nsig++] = val;
            }
        }
        p += h.size;
    }
}
static void xq_scan(xq_work *w) {
    unsigned budget = 1u << 20;
    for (int i = 0; i < w->n && budget; i++)
        xq_sig_walk(w, (const uint8_t *)(uintptr_t)w->h[i], 0, &budget);
}
// 只在没有就绪队首时判环。等待事件的边指向会发信号的队列，等待栅栏的边指向
// 该次提交的队列。用队列本身作工作表，既不限制队列数，也不递归占用回放线程栈。
static int xq_cycle(xq *start) {
    for (xq *e = g_xq; e; e = e->next) e->seen = 0;
    start->todo = NULL;
    xq *todo = start;
    while (todo) {
        xq *e = todo;
        todo = e->todo;
        xq *dep = xq_dependency(e->head);
        for (xq *t = g_xq; t; t = t->next) {
            if (t == e || t->seen) continue;
            if (dep ? t != dep : !xq_signals(t->head, e->head->wait.val)) continue;
            if (t == start) return 1;
            t->seen = 1;
            t->todo = todo;
            todo = t;
        }
    }
    return 0;
}

// ---------- 纯 CPU 侧跨线程事件门控预录（开关 nvk_xq_cpu_gate，缺省 1）----------
// 多线程游戏里提交线程常在另一 CPU 线程写完动态缓冲并调 nvnEventSignal 之前就提前提交命令，队列开头用 WaitEvent 等该事件。
// 若直接在 CPU 侧停靠队列，本帧回放编码要等写事件线程跑完才开始，CPU 与上一帧 GPU 串行。
// 改为门控预录：立刻开始回放编码（与上一帧 GPU 并行），门控期内对暂存 / 镜像的客体拷贝记进延拷表、
// 改缓冲命令（OP_UPDATE_UB / COPY_B2B / CLEAR_BUF）按流序入表，事件未满足前暂不交段；
// 事件一满足（或提交/交段前限时等待至满足），先在 g_pre 补录门控期间变脏的池镜像页与 GMEM 热片，再按流序补拷最新字节后交 Vulkan。
#pragma weak nvn_dirty_now
extern uint64_t rp_cpu_write_gen __attribute__((weak));
extern void rp_write_note(uint64_t addr, uint64_t len) __attribute__((weak));
extern uint64_t rp_write_mark(void) __attribute__((weak));
extern int rp_write_touched(uint64_t mark, uint64_t addr, uint64_t len) __attribute__((weak));
void rp_buf_gate_resync(uint64_t dirty0, uint64_t *out_n, uint64_t *out_b) __attribute__((weak));
void rp_gmem_gate_resync(uint64_t dirty0, uint64_t *out_n, uint64_t *out_b) __attribute__((weak));

enum { XQ_GA_COPY = 0, XQ_GA_UPDATE_UB = 1, XQ_GA_COPY_B2B = 2, XQ_GA_CLEAR_BUF = 3 };
typedef struct {
    uint8_t kind;
    void *dst;
    const void *src;
    uint64_t len;      // XQ_GA_COPY: byte len; XQ_GA_*: offset into g_xq_gate.imm
    const void *rec;   // XQ_GA_*: original rec pointer
} rp_xq_gact_t;

enum { XQ_HDEF_MAX = 16, XQ_HDEF_BYTES = 256 };
typedef struct {
    const void *src;
    uint16_t len;
    uint8_t snap[XQ_HDEF_BYTES];
} rp_xq_hdef_t;

static int g_xq_cpu_gate_flag = -1;
static unsigned g_xq_cpu_gate_k;
static int xq_cpu_gate_on(void) {
    if (g_xq_cpu_gate_flag < 0 || !(++g_xq_cpu_gate_k & 63))
        g_xq_cpu_gate_flag = nvn_plat_flag("nvk_xq_cpu_gate", 1) != 0;
    return g_xq_cpu_gate_flag;
}

static struct {
    int active;
    int kick_cut;
    int hdef_dirty;   // 曾观测到延迟句柄表在 CPU_SIG 前被写事件线程改写：此后改走早放
    xq_wait wait;
    uint64_t dirty0, wmark0;
    rp_xq_gact_t *acts;
    int nacts, cap;
    uint8_t *imm;
    size_t nimm, imm_cap;
    rp_xq_hdef_t hdef[XQ_HDEF_MAX];
    int nhdef;
    uint64_t entered, fast_rel, wait_rel, wait_ns, timeouts, copy_n, copy_b, defer_ops;
    uint64_t resync_gm_n, resync_gm_b, resync_buf_n, resync_buf_b, early_rel, skip_dirty;
#ifdef S2A_RP_PREFIX_TEST
    _Atomic int waiting;
#endif
} g_xq_gate;

static inline int ev_cond(uint32_t cur, uint32_t mode, uint32_t v) {
    return mode == 1 ? (int32_t)(cur - v) >= 0 : cur == v;
}

int rp_xq_gate_active(void) { return g_xq_gate.active; }
nvn_gpu_cmd rp_xq_gate_pre_cmd(void) { return rp_pre_cmd(); }
int rp_xq_gate_write_touched(uint64_t addr, uint64_t len) {
    return g_xq_gate.active && rp_write_touched && rp_write_touched(g_xq_gate.wmark0, addr, len);
}
static int rp_xq_gate_take_kick(void) { int k = g_xq_gate.kick_cut; g_xq_gate.kick_cut = 0; return k; }

static void xq_gate_do_release(int waited) {
    if (!g_xq_gate.active) return;
    uint64_t cn = 0, cb = 0, ops = 0;
    const uint64_t dirty0 = g_xq_gate.dirty0;
    // 先清 active，使补脏与延迟执行的 rp_op_* 不再重入门控。
    g_xq_gate.active = 0;
    g_xq_gate.kick_cut = 1;
    g_xq_gate.wait = (xq_wait){0};
    // 门控期间原本干净、随后才被写事件线程改写的池镜像页与 GMEM 热片：
    // 在 CPU_SIG 落地后、动作表里的 OP_UPDATE_UB 改动客体内存之前，把这些新脏页补录到前置段 g_pre（严格先于 g_cmd 执行）。
    // 先补池镜像再补 GMEM（若某脏段与在途 GPU 写重叠，GMEM 补同步直接从已更新的池镜像拷）。
    // 门限取 dirty0 - 1：兜住「进入门控前瞬间刚缺页解保护、写线程随即续写同页未再触发缺页」的边界页（rp_buf 仍按 m->synced 去重）。
    if (dirty0 && nvn_dirty_now) {
        const uint64_t since = dirty0 > 1 ? dirty0 - 1 : 0;
        if (rp_buf_gate_resync) rp_buf_gate_resync(since, &g_xq_gate.resync_buf_n, &g_xq_gate.resync_buf_b);
        if (rp_gmem_gate_resync) rp_gmem_gate_resync(since, &g_xq_gate.resync_gm_n, &g_xq_gate.resync_gm_b);
    }
    const int n = g_xq_gate.nacts;
    g_xq_gate.nacts = 0;
    for (int i = 0; i < n; i++) {
        rp_xq_gact_t *e = &g_xq_gate.acts[i];
        switch (e->kind) {
            case XQ_GA_COPY:
                if (e->dst && e->src && e->len) {
                    memcpy(e->dst, e->src, (size_t)e->len);
                    cn++; cb += e->len;
                }
                break;
            case XQ_GA_UPDATE_UB:
                rp_op_update_ub(g_xq_gate.imm + e->len, e->rec);
                ops++;
                break;
            case XQ_GA_COPY_B2B:
                rp_op_copy_b2b(g_xq_gate.imm + e->len, e->rec);
                ops++;
                break;
            case XQ_GA_CLEAR_BUF:
                rp_op_clear_buf((const p_clear_buf *)(const void *)(g_xq_gate.imm + e->len), e->rec);
                ops++;
                break;
        }
    }
    // 核对门控期间跳过的延迟句柄表（state_bind_handles_deferred）在 CPU_SIG 前是否被写事件线程改写过：
    // 若有任一处变化，后续全部切回早放，不赌静态。
    const int nh = g_xq_gate.nhdef;
    g_xq_gate.nhdef = 0;
    for (int i = 0; i < nh && !g_xq_gate.hdef_dirty; i++) {
        if (memcmp(g_xq_gate.hdef[i].src, g_xq_gate.hdef[i].snap, g_xq_gate.hdef[i].len) != 0) {
            g_xq_gate.hdef_dirty = 1;
            nvn_plat_log(NVN_PLAT_LOG_INFO, "xqueue", "CPU 事件门控检测到延迟句柄表在事件前被改写，后续改为早放");
        }
    }
    g_xq_gate.nimm = 0;
    g_xq_gate.copy_n += cn;
    g_xq_gate.copy_b += cb;
    g_xq_gate.defer_ops += ops;
    if (waited) g_xq_gate.wait_rel++; else g_xq_gate.fast_rel++;
}

int rp_xq_gate_try_release(void) {
    if (!g_xq_gate.active) return 1;
    uint32_t cur = __atomic_load_n((const uint32_t *)g_xq_gate.wait.val, __ATOMIC_ACQUIRE);
    if (!ev_cond(cur, g_xq_gate.wait.mode, g_xq_gate.wait.v)) return 0;
    xq_gate_do_release(0);
    return 1;
}

void rp_xq_gate_wait_release(void) {
    if (!g_xq_gate.active) return;
    if (rp_xq_gate_try_release()) return;
    const uint64_t t0 = mono_now_ns();
    const uint64_t dl = t0 + 500000000ull;   // 500ms 安全阀：长于重帧（60–120ms），避免未等完就抢放
    int met = 0;
    rp_rw_scope(1);
    pthread_mutex_lock(&g_ev_mu);
#ifdef S2A_RP_PREFIX_TEST
    atomic_store_explicit(&g_xq_gate.waiting, 1, memory_order_release);
#endif
    while (!(met = ev_ready_locked(g_xq_gate.wait))) {
        if (mono_cond_wait_until(&g_ev_cv, &g_ev_mu, dl)) {
            met = ev_ready_locked(g_xq_gate.wait);
            break;
        }
    }
#ifdef S2A_RP_PREFIX_TEST
    atomic_store_explicit(&g_xq_gate.waiting, 0, memory_order_release);
#endif
    pthread_mutex_unlock(&g_ev_mu);
    rp_rw_scope(-1);
    g_xq_gate.wait_ns += mono_now_ns() - t0;
    if (!met) {
        g_xq_gate.timeouts++;
        static int warned;
        if (warned++ < 8) {
            char m[200];
            snprintf(m, sizeof m, "CPU 事件门控等待 500ms 超时强放：事件 %p 目标 %u 当前 %u",
                     (const void *)g_xq_gate.wait.val, g_xq_gate.wait.v,
                     g_xq_gate.wait.val ? __atomic_load_n((const uint32_t *)g_xq_gate.wait.val, __ATOMIC_ACQUIRE) : 0u);
            red("%s", m);
        }
    }
    xq_gate_do_release(1);
}

void rp_xq_gate_wait_early(void) {
    if (!g_xq_gate.active) return;
    g_xq_gate.early_rel++;
    rp_xq_gate_wait_release();
}

// 延迟句柄表（state_bind_handles_deferred）的自适应门控：
// 多数游戏句柄表在提交前即已写定，早放会提前打断整帧并行预录；这里先拍下快照继续预录，
// 待 CPU_SIG 落地后核对是否变化，一旦观测到某款游戏确实会在事件前改写，永久退回早放。
void rp_xq_gate_check_hdef(const void *src, size_t bytes) {
    if (!g_xq_gate.active || !src || !bytes) return;
    if (g_xq_gate.hdef_dirty || bytes > XQ_HDEF_BYTES) {
        rp_xq_gate_wait_early();
        return;
    }
    if (g_xq_gate.nhdef < XQ_HDEF_MAX) {
        rp_xq_hdef_t *h = &g_xq_gate.hdef[g_xq_gate.nhdef++];
        h->src = src;
        h->len = (uint16_t)bytes;
        memcpy(h->snap, src, bytes);
    }
}

static int xq_gate_push_act(rp_xq_gact_t act) {
    if (g_xq_gate.nacts == g_xq_gate.cap) {
        int ncap = g_xq_gate.cap ? g_xq_gate.cap * 2 : 512;
        rp_xq_gact_t *na = realloc(g_xq_gate.acts, (size_t)ncap * sizeof *na);
        if (!na) return 0;
        g_xq_gate.acts = na;
        g_xq_gate.cap = ncap;
    }
    g_xq_gate.acts[g_xq_gate.nacts++] = act;
    return 1;
}

void rp_xq_gate_defer_copy(void *dst, const void *src, uint64_t len) {
    if (!dst || !src || !len) return;
    if (!g_xq_gate.active) {
        memcpy(dst, src, (size_t)len);
        return;
    }
    // 调用方可能持 g_bmu 等内部锁：这里只登记延拷，绝不重入释放（放行只在顶层边界发生）
    if (!xq_gate_push_act((rp_xq_gact_t){XQ_GA_COPY, dst, src, len, NULL})) {
        memcpy(dst, src, (size_t)len);
    }
}

static int rp_xq_gate_defer_op(uint8_t kind, const void *payload, size_t plen, const void *rec, uint64_t wr_addr, uint64_t wr_len) {
    if (!g_xq_gate.active || rp_xq_gate_try_release()) return 0;
    const size_t off = (g_xq_gate.nimm + 7u) & ~(size_t)7u;
    if (off + plen > g_xq_gate.imm_cap) {
        size_t ncap = g_xq_gate.imm_cap ? g_xq_gate.imm_cap * 2 : 4096;
        while (ncap < off + plen) ncap *= 2;
        uint8_t *nb = realloc(g_xq_gate.imm, ncap);
        if (!nb) { rp_xq_gate_wait_release(); return 0; }
        g_xq_gate.imm = nb;
        g_xq_gate.imm_cap = ncap;
    }
    memcpy(g_xq_gate.imm + off, payload, plen);
    g_xq_gate.nimm = off + plen;
    if (!xq_gate_push_act((rp_xq_gact_t){kind, NULL, NULL, (uint64_t)off, rec})) {
        rp_xq_gate_wait_release();
        return 0;
    }
    // 立刻推进写代号与写日志：门控期内后续绑到同地址的 UBO 会另分新暂存片、排在本操作之后补拷
    if (&rp_cpu_write_gen) rp_cpu_write_gen++;
    if (rp_write_note && wr_len) rp_write_note(wr_addr, wr_len);
    return 1;
}

static int xq_gate_enter(xq_wait wait) {
    if (!xq_cpu_gate_on()) return 0;
    if (g_xq_gate.active) {
        if (g_xq_gate.wait.val == wait.val && g_xq_gate.wait.mode == wait.mode && g_xq_gate.wait.v == wait.v)
            return 1;
        // 已有另一个事件在门控中：先把它等完落盘，再由调用方重判当前事件。
        rp_xq_gate_wait_release();
        return 0;
    }
    // 当前批里已有 WaitEvent 之前的 GPU 命令时不得进门控：否则 g_pre 补脏、直写镜像与 g_slc 切片表会串染前序绘制。
    if (g_xq_batch_used) {
        pthread_mutex_lock(&g_ev_mu);
        int eligible = ev_source_cpu_other_locked(wait.val);
        pthread_mutex_unlock(&g_ev_mu);
        if (eligible) g_xq_gate.skip_dirty++;
        return 0;
    }
    pthread_mutex_lock(&g_ev_mu);
    int eligible = ev_source_cpu_other_locked(wait.val);
    pthread_mutex_unlock(&g_ev_mu);
    if (!eligible) return 0;
    g_xq_gate.active = 1;
    g_xq_gate.kick_cut = 0;
    g_xq_gate.wait = wait;
    g_xq_gate.dirty0 = nvn_dirty_now ? nvn_dirty_now() : 0;
    g_xq_gate.wmark0 = rp_write_mark ? rp_write_mark() : 0;
    g_xq_gate.nacts = 0;
    g_xq_gate.nimm = 0;
    g_xq_gate.nhdef = 0;
    g_xq_gate.entered++;
    return 1;
}

#ifdef S2A_RP_PREFIX_TEST
int rp_xq_gate_test_waiting(void) { return atomic_load_explicit(&g_xq_gate.waiting, memory_order_acquire); }
void rp_xq_gate_test_stats(uint64_t out[10]) {
    out[0] = g_xq_gate.entered;
    out[1] = g_xq_gate.fast_rel;
    out[2] = g_xq_gate.wait_rel;
    out[3] = g_xq_gate.timeouts;
    out[4] = g_xq_gate.copy_n;
    out[5] = g_xq_gate.defer_ops;
    out[6] = g_xq_gate.early_rel;
    out[7] = g_xq_gate.skip_dirty;
    out[8] = (uint64_t)g_xq_gate.hdef_dirty;
    out[9] = g_xq_gate.resync_buf_n + g_xq_gate.resync_gm_n;
}
#endif

// 两种命令内等待都要保留内层余流、逐层 CALL 的返回点和本次提交余下的句柄。
static int xq_park(const uint8_t *next, xq_wait wait, void *owner, const sync_t *sync) {
    if (g_xq_gate.active) rp_xq_gate_wait_release();
    struct rp_rec *const R = rp_rec_cur;
    int n = 1 + g_ret_n + g_rest_n;
    xq_work *w = sync ? xq_wait_work(owner, sync, n) : xq_work_new(n);
    if (!w) return 0;   // 同步对象已从欠表撤销
    w->wait = wait;
    w->h[0] = (uintptr_t)next;
    for (int i = 0; i < g_ret_n; i++) w->h[i + 1] = (uintptr_t)g_ret_cont[g_ret_n - i - 1];
    if (g_rest_n) memcpy(w->h + 1 + g_ret_n, g_rest_h, (size_t)g_rest_n * sizeof *w->h);
    xq_scan(w);
    if (g_xq_cur->work) w->ticket = g_xq_cur->work->ticket;
    xq_register(g_xq_cur->q, w, g_xq_cur->work);
    g_xq_cur->park = w;
    g_xqs_park++;
    return 1;
}

static int ev_wait(xq_wait wait, const uint8_t *next) {
    if (!wait.val || ev_ready(wait)) return 0;
    if (!g_xq_cur) {
        ev_release(wait, "直接回放", 1);
        return 0;
    }
    if (xq_gate_enter(wait)) return 0;
    if (ev_ready(wait)) return 0;
    return xq_park(next, wait, NULL, NULL);
}

static uint64_t xq_piece(struct xq_piece *piece, const uint64_t *h, int n);
static void xq_run(void *q, const uint64_t *h, int n, xq_work *work) {
    xq_state *saved = work ? NULL : xq_take_state(q);
    struct xq_piece piece = {.q = q, .state = work ? work->state : saved, .work = work};
    state_init_once();
    g_xq_outer = xq_state_save(g_xq_outer);
    g_xq_cur = &piece;
    uint64_t fence = xq_piece(&piece, h, n);
    g_xq_cur = NULL;
    free(saved);
    if (piece.park) {
        g_xq_graph_dirty = 1;
        piece.park->state = xq_state_save(NULL);
        xq *e = xq_get(q);
        piece.park->next = e->head;
        e->head = piece.park;
        if (!e->tail) e->tail = e->head;
    } else if (work) {
        xq_publish_owed(work->ticket, fence);
        xq_handoff(xq_find(q), xq_next_state());
    }
    // 正常提交仍保持长期状态；只有停靠和代别的队列恢复时才还原调用方。
    if (work || piece.park) xq_state_load(g_xq_outer);
}
static void xq_resume(xq *e) {
    g_xq_graph_dirty = 1;
    xq_work *w = e->head;
    if (g_xqs_in_submit) g_xqs_res_sub++; else g_xqs_res_out++;
    { const uint64_t now = mono_now_ns(); if (now > w->t0) g_xqs_parked_ns += now - w->t0; }
    e->head = w->next;
    if (!e->head) e->tail = NULL;
    if (w->through && !w->n) {   // QueueWaitSync 只有依赖，命令缓冲内的等待还有余流要执行
        xq_publish_owed(w->ticket, nvn_be_last_fence());
        xq_handoff(e, w->state);
        w->state = NULL;
    } else xq_run(e->q, w->h, w->n, w);
    xq_work_free(w);
    if (!e->head) xq_drop(e);
}
void nvn_be_xq_resume_ready(void) {
    atomic_store_explicit(&g_xq_sig, 0, memory_order_relaxed);   // 下面整表重查：此刻之前的信号都算进去
    for (;;) {
        xq *e = g_xq;
        while (e && !xq_ready(e->head)) e = e->next;
        if (!e) {
            if (!g_xq_graph_dirty) break;
            g_xq_graph_dirty = 0;
            for (e = g_xq; e; e = e->next)
                if (e->head->wait.val && xq_cycle(e)) break;
            if (e) ev_release(e->head->wait, "cycle（队列互等）", 0);
            else {
                // 续段可能等到更晚提交的栅栏，环上不一定还有事件边。
                for (e = g_xq; e; e = e->next)
                    if (e->head->through && xq_cycle(e)) break;
                if (!e) break;
                red("%s", "跨队列栅栏互等，强制放行：cycle");
            }
        }
        xq_resume(e);
    }
}
// 先处理依赖队列，不能让 QueueFinish / present 越过前面的 QueueWaitSync。
// 沿依赖查找前先解环。每片都可能重停，不能只放一次。
void nvn_be_xq_flush(void *q, const char *why) {
    if (g_xq_graph_dirty || nvn_be_xq_signal_pending()) nvn_be_xq_resume_ready();
    xq *e;
    while ((e = xq_find(q))) {
        xq *owner;
        while ((owner = xq_dependency(e->head))) e = owner;
        if (e->head->wait.val) ev_release(e->head->wait, why ? why : "flush", 0);
        xq_resume(e);
        nvn_be_xq_resume_ready();
    }
}
void nvn_be_xq_finalize(void *q) {
    nvn_be_xq_flush(q, "QueueFinalize");
    free(xq_take_state(q));
}
static void xq_reset(void) {
    while (g_xq) {
        xq *e = g_xq;
        while (e->head) {
            xq_work *w = e->head;
            e->head = w->next;
            xq_work_free(w);
        }
        xq_drop(e);
    }
    pthread_mutex_lock(&g_xq_mu);
    while (g_owed) xq_remove_owed(&g_owed);
    pthread_mutex_unlock(&g_xq_mu);
    g_exec_at = NULL;
    nvn_be_exec_rest(NULL, 0);
    memset(g_ret_cont, 0, sizeof g_ret_cont);
    memset(g_call_stack, 0, sizeof g_call_stack);
    while (g_xq_saved) free(xq_take_state(g_xq_saved->q));
    free(g_xq_outer); g_xq_outer = NULL;
    g_xq_graph_dirty = 0;
    g_xq_ticket = g_xq_subs = 0;
    g_xqs_park = g_xqs_queued = g_xqs_res_sub = g_xqs_res_out = g_xqs_parked_ns = g_xqs_forced = g_xqs_last_frame = 0;
    g_xq_cur = NULL;
    free(g_xq_gate.acts);
    free(g_xq_gate.imm);
    memset(&g_xq_gate, 0, sizeof g_xq_gate);
    g_xq_cpu_gate_flag = -1;
    g_xq_cpu_gate_k = 0;
    g_xq_batch_used = 0;
    pthread_mutex_lock(&g_ev_mu);
    for (struct sub *s = g_ev_head; s; s = s->ev_next) s->ev_live = 0;
    g_ev_head = g_ev_tail = NULL;
    memset(g_ev_sources, 0, sizeof g_ev_sources);
    pthread_mutex_unlock(&g_ev_mu);
}

static void xq_submit_body(void *q, const uint64_t *h, int n);
static void xq_stats_note(void) {
    const uint64_t f = rp_frame();
    if (f / 300 == g_xqs_last_frame / 300) return;
    g_xqs_last_frame = f;
    char b[512];
    int o = snprintf(b, sizeof b, "cross-queue up to frame %llu: parks %llu, submissions queued behind a park %llu, resumed while submitting %llu / outside a submission %llu, "
             "%.1f ms parked in all, forced releases %llu; CPU waits on owed fences %llu, %.1f ms",
             (unsigned long long)f, (unsigned long long)g_xqs_park, (unsigned long long)g_xqs_queued, (unsigned long long)g_xqs_res_sub,
             (unsigned long long)g_xqs_res_out, (double)g_xqs_parked_ns / 1e6, (unsigned long long)g_xqs_forced,
             (unsigned long long)atomic_load_explicit(&g_xqs_owed_waits, memory_order_relaxed),
             (double)atomic_load_explicit(&g_xqs_owed_wait_ns, memory_order_relaxed) / 1e6);
    if (g_xq_gate.entered && o > 0 && (size_t)o < sizeof b) {
        snprintf(b + o, sizeof b - (size_t)o,
                 "; CPU gate: entered %llu (fast %llu / wait %llu %.1f ms, timeouts %llu, early %llu, skip_dirty %llu), "
                 "copies %llu (%.1f MB), defer_ops %llu, resync buf %llu (%.1f MB) / gm %llu (%.1f MB)",
                 (unsigned long long)g_xq_gate.entered, (unsigned long long)g_xq_gate.fast_rel,
                 (unsigned long long)g_xq_gate.wait_rel, (double)g_xq_gate.wait_ns / 1e6,
                 (unsigned long long)g_xq_gate.timeouts, (unsigned long long)g_xq_gate.early_rel,
                 (unsigned long long)g_xq_gate.skip_dirty, (unsigned long long)g_xq_gate.copy_n,
                 (double)g_xq_gate.copy_b / 1048576.0, (unsigned long long)g_xq_gate.defer_ops,
                 (unsigned long long)g_xq_gate.resync_buf_n, (double)g_xq_gate.resync_buf_b / 1048576.0,
                 (unsigned long long)g_xq_gate.resync_gm_n, (double)g_xq_gate.resync_gm_b / 1048576.0);
    }
    nvn_plat_log(NVN_PLAT_LOG_INFO, "xqueue", b);
}
static void xq_submit(void *q, const uint64_t *h, int n) {
    g_xqs_in_submit = 1;
    xq_submit_body(q, h, n);
    g_xqs_in_submit = 0;
    xq_stats_note();
}
static void xq_submit_body(void *q, const uint64_t *h, int n) {
    g_xq_subs++;
    xq *e = xq_find(q);
    if (e) {
        g_xqs_queued++;
        xq_work *w = xq_work_new(n);
        if (n) memcpy(w->h, h, (size_t)n * sizeof *h);
        xq_scan(w);
        xq_register(q, w, NULL);
        xq_append(e, w);
    } else xq_run(q, h, n, NULL);
    if (!g_xq) return;
    nvn_be_xq_resume_ready();
    for (e = g_xq; e; ) {
        if (!e->head->wait.val || g_xq_subs - e->head->since < XQ_WATCHDOG) { e = e->next; continue; }
        // 只有当前这一道等待已超龄；后面新遇到的 WAIT 单独计龄。栅栏依赖由其源队列推进。
        ev_release(e->head->wait, "watchdog 256 submissions", 0);
        xq_resume(e);
        nvn_be_xq_resume_ready();
        e = g_xq;
    }
}
