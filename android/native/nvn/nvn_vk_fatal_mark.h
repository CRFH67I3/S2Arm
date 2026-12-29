// 驱动建管线必崩的安全阀 + 出事着色器取回（只给 backend_vulkan.c 用；文件读写与名单逻辑都在这里，单测 android/tests/nvn_vk_fatal_mark_test.c 直接调）。
// 为什么要：有的驱动（Adreno 750 某版，#3545）一建某一对程序的图形管线就在驱动里空指针崩，按预热进度必现、和缓存历史无关；
//   崩溃行只带程序键，手上没有那对着色器就没法离线复现。这里做两件事，都只认设备事实，不按游戏开关、玩家看不到选项：
//   ① 安全阀：建管线前把「哪个线程、哪一对、哪个阶段」写进标记文件，建完清掉；本线程原生崩溃时（信号处理里）再写下崩的是哪个槽。
//      下一局打开时只有「上一局确实原生崩溃、而且崩的那个线程的标记还在」才把这一对记进本驱动的名单；预热碰到名单里的对就跳过。
//      上一局正常退出 / 被系统杀掉时残留的标记不算（只打一行，不记名单）。名单最多 NVK_FM_LIST 条（满了挤掉最早的），换驱动版本整份作废。
//      这只是安全阀，不是根修：绘制路径照常建（建成 / 失败都打一行），下一份诊断能看出这一对在真实状态下建不建得出来。
//   ② 取回：名单里新记的对、以及调用方点名要的程序（黑屏那种无附件绘制），键记进「待取回」表；之后哪一局装载到这把键，
//      就把交给驱动的最终 SPIR-V 按十六进制分行写进宿主日志（只写一次，写过打标记），诊断包就带上了。
// 标记文件在缓存目录旁的「<缓存目录>.valve/」里一份（nvk_fatal_mark.bin），不进缓存目录本身（那里只放管线缓存，按文件数 / 大小核对）；定长；建管线前后各一次 pwrite（不 fsync：进程崩溃时内核页缓存照样落盘，掉电才丢，丢了只少一次记录）。
#pragma once
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define NVK_FM_MAGIC 0x314d4653u   // "SFM1"
#define NVK_FM_VER 1u
#define NVK_FM_SLOTS 16u            // 记标记的线程槽（预热线程 + 绘制提交线程，实测不超过十来条）；槽满的线程不记，只少一次记录
#define NVK_FM_NOTE 448u            // 当时的致命注记（程序键 + 管线状态摘要，nvn_vk_pipe_note.h 最坏 405 字节）
#define NVK_FM_LIST 32u             // 名单上限
#define NVK_FM_CAP 8u               // 待取回程序键上限（环：满了覆盖最早的）
#define NVK_FM_NAME "nvk_fatal_mark.bin"
#define NVK_FM_SUBDIR_SUFFIX ".valve"   // 放标记文件的目录 = 缓存目录名 + 这个后缀（同级）

enum { NVK_FM_WARM = 1, NVK_FM_DRAW = 2 };   // 阶段：预热（后台预建）/ 绘制路径（真要画时同步建）

struct nvk_fm_drv { uint32_t vendor, device, version, pad; uint8_t uuid[16]; };   // 驱动身份：pipelineCacheUUID 随驱动版本变
struct nvk_fm_rec { uint32_t state, stage; uint64_t vs, fs; char note[NVK_FM_NOTE]; };   // state 1 = 正在建
struct nvk_fm_ent { struct nvk_fm_drv drv; uint64_t vs, fs; uint32_t stage, pad; };
struct nvk_fm_cap { uint64_t key; uint32_t dumped, pad; };
struct nvk_fm_file {
    uint32_t magic, ver;
    int32_t crashed;                 // 上一局原生崩溃时崩的槽；-1 = 没崩
    uint32_t nlist;
    struct nvk_fm_drv drv;           // 写这份标记的那一局的驱动
    struct nvk_fm_rec slot[NVK_FM_SLOTS];
    struct nvk_fm_ent list[NVK_FM_LIST];
    struct nvk_fm_cap cap[NVK_FM_CAP];
    uint32_t ncap_next, pad;
};

typedef void (*nvk_fm_log_fn)(int red, const char *line);

struct nvk_fm {
    int fd;                          // -1 = 没打开（没有缓存目录 / 打不开）：什么都不记，名单为空
    struct nvk_fm_file f;            // 打开时读进来的；名单 / 待取回表此后只在 nvk_fm_open 与 nvk_fm_cap_add / nvk_fm_cap_take 里改
    _Atomic uintptr_t owner[NVK_FM_SLOTS];
    _Atomic uint32_t building[NVK_FM_SLOTS];
    _Atomic uint32_t hit_logged[NVK_FM_LIST], draw_logged[NVK_FM_LIST];
    _Atomic int32_t crashed;         // 本局信号处理写进文件的崩溃槽（-1 = 没有）：那次故障被恢复、建管线照常做完时 nvk_fm_end 撤回
    pthread_mutex_t cap_mu;
};
#define NVK_FM_INIT {.fd = -1, .cap_mu = PTHREAD_MUTEX_INITIALIZER, .crashed = -1}   // 静态对象用它初始化（fd 不能是 0）

static inline const char *nvk_fm_stage_name(uint32_t s) { return s == NVK_FM_WARM ? "预热" : s == NVK_FM_DRAW ? "绘制路径" : "?"; }
static inline int nvk_fm_drv_same(const struct nvk_fm_drv *a, const struct nvk_fm_drv *b) {
    return a->vendor == b->vendor && a->device == b->device && a->version == b->version && !memcmp(a->uuid, b->uuid, sizeof a->uuid);
}
static inline int nvk_fm_pwrite(int fd, const void *p, size_t n, size_t off) {
    const char *c = p;
    while (n) {
        ssize_t k = pwrite(fd, c, n, (off_t)off);
        if (k < 0 && errno == EINTR) continue;
        if (k <= 0) return -1;
        c += k; n -= (size_t)k; off += (size_t)k;
    }
    return 0;
}
static inline void nvk_fm_logf(nvk_fm_log_fn log, int red, const char *fmt, ...) __attribute__((format(printf, 3, 4)));
static inline void nvk_fm_logf(nvk_fm_log_fn log, int red, const char *fmt, ...) {
    if (!log) return;
    char b[768];
    va_list ap; va_start(ap, fmt); vsnprintf(b, sizeof b, fmt, ap); va_end(ap);
    log(red, b);
}
static inline void nvk_fm_cap_put_locked(struct nvk_fm *m, uint64_t key) {
    if (!key) return;
    for (unsigned i = 0; i < NVK_FM_CAP; ++i) if (m->f.cap[i].key == key) return;   // 已在表里（取过的也算：一把键只取一次）
    const unsigned i = m->f.ncap_next % NVK_FM_CAP;
    m->f.cap[i] = (struct nvk_fm_cap){.key = key};
    m->f.ncap_next = (i + 1) % NVK_FM_CAP;
}

// 打开（每次建设备时调一次；再调先关旧的）。dir 为空 / 打不开：fd = -1，名单为空，之后各调用都是空操作。
static inline void nvk_fm_open(struct nvk_fm *m, const char *dir, const struct nvk_fm_drv *drv, nvk_fm_log_fn log) {
    if (m->fd >= 0) close(m->fd);
    m->fd = -1;
    memset(&m->f, 0, sizeof m->f);
    for (unsigned i = 0; i < NVK_FM_SLOTS; ++i) { atomic_store(&m->owner[i], 0); atomic_store(&m->building[i], 0); }
    for (unsigned i = 0; i < NVK_FM_LIST; ++i) { atomic_store(&m->hit_logged[i], 0); atomic_store(&m->draw_logged[i], 0); }
    atomic_store(&m->crashed, -1);
    if (!dir || !dir[0] || !drv) return;
    char vdir[560], path[600];
    if ((size_t)snprintf(vdir, sizeof vdir, "%s" NVK_FM_SUBDIR_SUFFIX, dir) >= sizeof vdir) return;
    if (mkdir(vdir, 0700) != 0 && errno != EEXIST) { nvk_fm_logf(log, 1, "建管线安全阀：标记目录建不了（errno %d），本局不记标记", errno); return; }
    if ((size_t)snprintf(path, sizeof path, "%s/%s", vdir, NVK_FM_NAME) >= sizeof path) return;
    int fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0600);
    if (fd < 0) { nvk_fm_logf(log, 1, "建管线安全阀：标记文件打不开（errno %d），本局不记标记", errno); return; }
    struct nvk_fm_file old;
    ssize_t got = pread(fd, &old, sizeof old, 0);
    const int have = got == (ssize_t)sizeof old && old.magic == NVK_FM_MAGIC && old.ver == NVK_FM_VER && old.nlist <= NVK_FM_LIST;
    if (have) {
        memcpy(m->f.list, old.list, sizeof old.list);
        m->f.nlist = old.nlist;
        memcpy(m->f.cap, old.cap, sizeof old.cap);
        m->f.ncap_next = old.ncap_next % NVK_FM_CAP;
        const int c = old.crashed;
        for (unsigned i = 0; i < NVK_FM_SLOTS; ++i) {
            const struct nvk_fm_rec *r = &old.slot[i];
            if (r->state != 1) continue;
            char note[NVK_FM_NOTE + 1];
            memcpy(note, r->note, NVK_FM_NOTE); note[NVK_FM_NOTE] = 0;
            if ((int)i != c) {   // 上一局没在这条线程上原生崩溃：被杀 / 正常退出时正好在建，不能怪这一对
                nvk_fm_logf(log, 0, "建管线安全阀：上一局退出时%s线程还在建 vs=%016llx fs=%016llx，但上一局不是在建它时原生崩溃：不记名单",
                            nvk_fm_stage_name(r->stage), (unsigned long long)r->vs, (unsigned long long)r->fs);
                continue;
            }
            unsigned k = 0;
            for (; k < m->f.nlist; ++k)
                if (m->f.list[k].vs == r->vs && m->f.list[k].fs == r->fs && nvk_fm_drv_same(&m->f.list[k].drv, &old.drv)) break;
            if (k == m->f.nlist) {
                if (m->f.nlist == NVK_FM_LIST) { memmove(m->f.list, m->f.list + 1, sizeof m->f.list[0] * (NVK_FM_LIST - 1)); --m->f.nlist; }
                m->f.list[m->f.nlist++] = (struct nvk_fm_ent){.drv = old.drv, .vs = r->vs, .fs = r->fs, .stage = r->stage};
            }
            nvk_fm_cap_put_locked(m, r->vs);
            nvk_fm_cap_put_locked(m, r->fs);
            nvk_fm_logf(log, 1, "建管线安全阀：上一局在%s建 vs=%016llx fs=%016llx 时原生崩溃，记入名单（驱动 %x/%x/%x，名单 %u/%u 条）；当时：%s",
                        nvk_fm_stage_name(r->stage), (unsigned long long)r->vs, (unsigned long long)r->fs,
                        old.drv.vendor, old.drv.device, old.drv.version, m->f.nlist, NVK_FM_LIST, note);
        }
    }
    // 换驱动版本：名单整份作废（驱动修了 / 换了，同一对未必还崩）
    unsigned keep = 0, dropped = 0;
    for (unsigned i = 0; i < m->f.nlist; ++i) {
        if (nvk_fm_drv_same(&m->f.list[i].drv, drv)) m->f.list[keep++] = m->f.list[i];
        else ++dropped;
    }
    m->f.nlist = keep;
    if (dropped) nvk_fm_logf(log, 1, "建管线安全阀：驱动换了（现 %x/%x/%x），名单作废 %u 条", drv->vendor, drv->device, drv->version, dropped);
    if (keep) nvk_fm_logf(log, 1, "建管线安全阀：本驱动名单 %u 条生效，预热跳过这些对", keep);
    m->f.magic = NVK_FM_MAGIC; m->f.ver = NVK_FM_VER; m->f.crashed = -1; m->f.drv = *drv;
    if (nvk_fm_pwrite(fd, &m->f, sizeof m->f, 0) != 0) {
        nvk_fm_logf(log, 1, "建管线安全阀：标记文件写不进（errno %d），本局不记标记", errno);
        close(fd);
        return;
    }
    m->fd = fd;
}

// 名单下标；不在 = -1。名单打开后不再变，读不用锁。
static inline int nvk_fm_listed(const struct nvk_fm *m, uint64_t vs, uint64_t fs) {
    for (unsigned i = 0; i < m->f.nlist; ++i) if (m->f.list[i].vs == vs && m->f.list[i].fs == fs) return (int)i;
    return -1;
}
// 名单命中时打一次（每条每局一次）；返回 1 = 这次是首次
static inline int nvk_fm_once(_Atomic uint32_t *flag) { uint32_t z = 0; return atomic_compare_exchange_strong(flag, &z, 1u); }

static inline int nvk_fm_slot_of(struct nvk_fm *m, uintptr_t me, int take) {
    for (unsigned i = 0; i < NVK_FM_SLOTS; ++i) if (atomic_load_explicit(&m->owner[i], memory_order_relaxed) == me) return (int)i;
    if (!take) return -1;
    for (unsigned i = 0; i < NVK_FM_SLOTS; ++i) { uintptr_t z = 0; if (atomic_compare_exchange_strong(&m->owner[i], &z, me)) return (int)i; }
    return -1;
}
// 建之前：本线程的槽写「正在建」；返回槽号（-1 = 没记）。建完必须调 nvk_fm_end。
static inline int nvk_fm_begin(struct nvk_fm *m, uint32_t stage, uint64_t vs, uint64_t fs, const char *note) {
    if (m->fd < 0) return -1;
    const int s = nvk_fm_slot_of(m, (uintptr_t)pthread_self(), 1);
    if (s < 0) return -1;
    struct nvk_fm_rec r = {.state = 1, .stage = stage, .vs = vs, .fs = fs};
    if (note) { size_t n = strlen(note); if (n >= NVK_FM_NOTE) n = NVK_FM_NOTE - 1; memcpy(r.note, note, n); }
    if (nvk_fm_pwrite(m->fd, &r, sizeof r, offsetof(struct nvk_fm_file, slot) + (size_t)s * sizeof r) != 0) return -1;
    atomic_store_explicit(&m->building[s], 1u, memory_order_release);
    return s;
}
static inline void nvk_fm_end(struct nvk_fm *m, int s) {
    if (s < 0 || m->fd < 0) return;
    atomic_store_explicit(&m->building[s], 0u, memory_order_release);
    const uint32_t idle = 0;
    (void)nvk_fm_pwrite(m->fd, &idle, sizeof idle, offsetof(struct nvk_fm_file, slot) + (size_t)s * sizeof(struct nvk_fm_rec));
    int32_t mine = s;   // 本槽记过崩溃、却又走到这里（那次故障被恢复了）：撤回，免得之后这条线程被杀时把别的对误记进名单
    if (atomic_compare_exchange_strong(&m->crashed, &mine, -1)) {
        const int32_t none = -1;
        (void)nvk_fm_pwrite(m->fd, &none, sizeof none, offsetof(struct nvk_fm_file, crashed));
    }
}
// 信号处理里调（本线程原生崩溃）：只读内存 + 一次 pwrite，不拿锁不分配。本线程没在建就什么都不写。
static inline void nvk_fm_crash(struct nvk_fm *m) {
    if (m->fd < 0) return;
    const int s = nvk_fm_slot_of(m, (uintptr_t)pthread_self(), 0);
    if (s < 0 || !atomic_load_explicit(&m->building[s], memory_order_acquire)) return;
    const int32_t v = s;
    atomic_store(&m->crashed, v);
    (void)nvk_fm_pwrite(m->fd, &v, sizeof v, offsetof(struct nvk_fm_file, crashed));
}

// 待取回：调用方点名的程序键（去重；取过的不再记）。持久化，之后哪一局装载到就取。
static inline void nvk_fm_cap_add(struct nvk_fm *m, uint64_t key) {
    if (m->fd < 0 || !key) return;
    pthread_mutex_lock(&m->cap_mu);
    nvk_fm_cap_put_locked(m, key);
    (void)nvk_fm_pwrite(m->fd, m->f.cap, sizeof m->f.cap, offsetof(struct nvk_fm_file, cap));
    (void)nvk_fm_pwrite(m->fd, &m->f.ncap_next, sizeof m->f.ncap_next, offsetof(struct nvk_fm_file, ncap_next));
    pthread_mutex_unlock(&m->cap_mu);
}
// 装载到一把键时问：要不要取回？要 = 返回 1 并当场标成已取（同一把键之后不再取）。
static inline int nvk_fm_cap_take(struct nvk_fm *m, uint64_t key) {
    if (m->fd < 0 || !key) return 0;
    int take = 0;
    pthread_mutex_lock(&m->cap_mu);
    for (unsigned i = 0; i < NVK_FM_CAP; ++i)
        if (m->f.cap[i].key == key && !m->f.cap[i].dumped) {
            m->f.cap[i].dumped = 1;
            (void)nvk_fm_pwrite(m->fd, &m->f.cap[i], sizeof m->f.cap[i], offsetof(struct nvk_fm_file, cap) + i * sizeof m->f.cap[i]);
            take = 1;
            break;
        }
    pthread_mutex_unlock(&m->cap_mu);
    return take;
}

// SPIR-V 分行写（同 runtime/src/crash_android_fatal.inc 的「fatal spv」：每行 1 KB 原始字节、16 字节一组，避开诊断包脱敏的 40 / 64 位门槛）。
//   取回：grep 'fatal spv <标签>=<键>' 宿主日志 | 按 i/n 排好 | sed 's/.* [0-9]*\/[0-9]* //' | xxd -r -p > x.spv
#define NVK_FM_SPV_ROW 1024u
#define NVK_FM_SPV_MAX (512u * 1024u)
static inline void nvk_fm_spv_dump(nvk_fm_log_fn log, const char *label, uint64_t key, const void *code, size_t bytes) {
    if (!log || !code || !bytes) return;
    const unsigned char *b = code;
    const size_t n = bytes > NVK_FM_SPV_MAX ? NVK_FM_SPV_MAX : bytes;
    const unsigned rows = (unsigned)((n + NVK_FM_SPV_ROW - 1) / NVK_FM_SPV_ROW);
    static const char h[] = "0123456789abcdef";
    char line[2 * NVK_FM_SPV_ROW + NVK_FM_SPV_ROW / 16 + 128];
    for (unsigned r = 0; r < rows; ++r) {
        int o = snprintf(line, sizeof line, "fatal spv %s=%016llx bytes=%zu %u/%u ", label, (unsigned long long)key, bytes, r + 1, rows);
        const size_t lo = (size_t)r * NVK_FM_SPV_ROW, hi = lo + NVK_FM_SPV_ROW < n ? lo + NVK_FM_SPV_ROW : n;
        for (size_t k = lo; k < hi && (size_t)o + 4 < sizeof line; ++k) {
            if (k > lo && (k - lo) % 16 == 0) line[o++] = ' ';
            line[o++] = h[b[k] >> 4]; line[o++] = h[b[k] & 15];
        }
        line[o] = 0;
        log(0, line);
    }
}
