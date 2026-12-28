// 命令记录区 / 虚拟池区：从区里切块、判断归属、还回。苹果（runtime/src/vawin.c）与 Linux 平台（android/native/runtime/platform/vawin_android.inc）共用这一份；
//   两边占区的时机不同（苹果在构造期，Linux 平台在 debug-env 设好之后 s2a_cmd_arena_late），占好之后的切法相同。
//   包含方先定义：CMD_ARENA、g_ca_base / g_ca_cut / g_va_cap / g_ca_used / g_va_used、g_ca_mu、LOG。
//   块按 16 KB 取整（苹果页大小，也是 4 KB 的整倍数）
void *s2a_cmd_arena_map(uint64_t len) {   // 录的进程：切一段可读写的；没有区 / 放的进程 / 切满返回 NULL（调用方退回 mmap(NULL)）
    if (!g_ca_base || !g_ca_cut || !len) return NULL;
    uint64_t n = (len + 16383) & ~16383ull; void *r = NULL;
    pthread_mutex_lock(&g_ca_mu);
    if (g_ca_used + n <= CMD_ARENA) {
        void *m = mmap((void *)(g_ca_base + g_ca_used), n, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON | MAP_FIXED, -1, 0);
        if (m == (void *)(g_ca_base + g_ca_used)) { r = m; g_ca_used += n; }
    } else { static int once; if (!once++) LOG("【红】命令记录区 %llu MB 切满：之后的命令记录宿主块回放放不回", (unsigned long long)(CMD_ARENA >> 20)); }
    pthread_mutex_unlock(&g_ca_mu);
    return r;
}
void *s2a_vp_arena_map(uint64_t len) {   // 录的进程：给一段不可访问的地址（区里本来就是本进程的 PROT_NONE 保留）；没有区 / 放的进程 / 切满返回 NULL
    if (!g_ca_base || !g_ca_cut || !len) return NULL;
    uint64_t n = (len + 16383) & ~16383ull; void *r = NULL;
    pthread_mutex_lock(&g_ca_mu);
    if (g_va_used + n <= g_va_cap) { r = (void *)(g_ca_base + CMD_ARENA + g_va_used); g_va_used += n; }
    else { static int once; if (!once++) LOG("【红】虚拟池区 %llu GB 切满：之后的虚拟池回放放不回", (unsigned long long)(g_va_cap >> 30)); }
    pthread_mutex_unlock(&g_ca_mu);
    return r;
}
int s2a_vp_arena_has(const void *p, uint64_t n) { uint64_t a = (uint64_t)(uintptr_t)p, b = g_ca_base + CMD_ARENA; return g_ca_base && a >= b && a + n <= b + g_va_cap; }
int s2a_cmd_arena_has(const void *p, uint64_t n) { uint64_t a = (uint64_t)(uintptr_t)p; return g_ca_base && a >= g_ca_base && a + n <= g_ca_base + CMD_ARENA; }
// 区里的块还回：盖回不可访问（地址不再切，录局里会话重建才走到）
void s2a_cmd_arena_unmap(void *p, uint64_t len) { if (s2a_cmd_arena_has(p, len)) mmap(p, len, PROT_NONE, MAP_PRIVATE | MAP_ANON | MAP_FIXED, -1, 0); else munmap(p, len); }
