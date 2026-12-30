// 非 SDK 程序夹具（#3631）：不是用任天堂 SDK 编的程序的最小替身，照 Horizon 装载 NSO 的约定从模块入口起（x0 = 0、x1 = 主线程句柄）。
//   只做三件事：几次系统调用（调试输出、GetInfo、QueryMemory、GetSystemTick）、经 sm 取 nvdrv 并 Initialize + Open 一个设备、ExitProcess。
//   每一步的结果用 OutputDebugString 打成一行（起局带 S2A_GUEST_LOG=1 时进宿主日志）：
//     S2A-HB:entry               入口起跑
//     S2A-HB:svc  <GetInfo rc> <QueryMemory rc>
//     S2A-HB:sm   <ConnectToNamedPort rc> <Initialize rc> <GetService rc>
//     S2A-HB:nv   <Initialize rc> <Initialize err> <Open rc> <fd> <Open err>
//   数都是 8 位十六进制。
// 编法见 android/tools/selftest_nso.py --homebrew（指令字已嵌在那里，出包不依赖编译器）：
//   clang -target aarch64-none-elf -O2 -ffreestanding -fno-builtin -fno-stack-protector -fno-asynchronous-unwind-tables -mcmodel=tiny
//         -mgeneral-regs-only -fno-vectorize -fno-slp-vectorize -c
//   产物只能有一个 .text、没有重定位（字串都是栈上的立即数，不进 .rodata）。不含任何游戏代码或数据。
typedef unsigned long long u64;
typedef unsigned int u32;
#define INLINE static inline __attribute__((always_inline))

INLINE u32 *tls(void) { u32 *p; __asm__ volatile("mrs %0, tpidrro_el0" : "=r"(p)); return p; }

INLINE void dbg(const char *s, u64 n) {
    register u64 x0 __asm__("x0") = (u64)s, x1 __asm__("x1") = n;
    __asm__ volatile("svc 0x27" : "+r"(x0), "+r"(x1) : : "x2", "x3", "x4", "x5", "x6", "x7", "memory");
}
INLINE u32 svc_get_info(u64 type, u64 handle, u64 sub) {
    register u64 x0 __asm__("x0"), x1 __asm__("x1") = type, x2 __asm__("x2") = handle, x3 __asm__("x3") = sub;
    __asm__ volatile("svc 0x29" : "=r"(x0), "+r"(x1), "+r"(x2), "+r"(x3) : : "x4", "x5", "x6", "x7", "memory");
    return (u32)x0;
}
INLINE u32 svc_query_memory(void *info, u64 addr) {
    register u64 x0 __asm__("x0") = (u64)info, x1 __asm__("x1") = 0, x2 __asm__("x2") = addr;
    __asm__ volatile("svc 0x06" : "+r"(x0), "+r"(x1), "+r"(x2) : : "x3", "x4", "x5", "x6", "x7", "memory");
    return (u32)x0;
}
INLINE u64 svc_tick(void) {
    register u64 x0 __asm__("x0");
    __asm__ volatile("svc 0x1e" : "=r"(x0) : : "x1", "x2", "x3", "x4", "x5", "x6", "x7", "memory");
    return x0;
}
INLINE u32 svc_connect(u32 *h, const void *name) {
    register u64 x0 __asm__("x0"), x1 __asm__("x1") = (u64)name;
    __asm__ volatile("svc 0x1f" : "=r"(x0), "+r"(x1) : : "x2", "x3", "x4", "x5", "x6", "x7", "memory");
    *h = (u32)x1; return (u32)x0;
}
INLINE u32 svc_send(u32 h) {
    register u64 x0 __asm__("x0") = h;
    __asm__ volatile("svc 0x21" : "+r"(x0) : : "x1", "x2", "x3", "x4", "x5", "x6", "x7", "memory");
    return (u32)x0;
}
INLINE u32 svc_heap(u64 *addr, u64 size) {
    register u64 x0 __asm__("x0"), x1 __asm__("x1") = size;
    __asm__ volatile("svc 0x01" : "=r"(x0), "+r"(x1) : : "x2", "x3", "x4", "x5", "x6", "x7", "memory");
    *addr = x1; return (u32)x0;
}
INLINE u32 svc_tmem(u32 *h, u64 addr, u64 size) {
    register u64 x0 __asm__("x0"), x1 __asm__("x1") = addr, x2 __asm__("x2") = size, x3 __asm__("x3") = 0;
    __asm__ volatile("svc 0x15" : "=r"(x0), "+r"(x1), "+r"(x2), "+r"(x3) : : "x4", "x5", "x6", "x7", "memory");
    *h = (u32)x1; return (u32)x0;
}
__attribute__((noreturn)) INLINE void svc_exit(void) {
    __asm__ volatile("svc 0x07" : : : "memory");
    __builtin_unreachable();
}

// CMIF 请求（HIPC type 4）：pid 可选、复制句柄 ≤ 2、发送缓冲 A ≤ 1、原始数据 raw_words 个字。数据段从 16 字节对齐处放 SFCI 头。
INLINE void cmif_request(u32 cmd, int send_pid, u32 nh, const u32 *handles, u64 abuf, u64 alen, const u32 *raw, u32 raw_words) {
    u32 *m = tls();
    u32 nbuf = alen ? 1 : 0, special = send_pid || nh;
    m[0] = 4 | (nbuf << 20);
    m[1] = ((16 + 16 + raw_words * 4 + 3) / 4) | (special ? 0x80000000u : 0);
    u32 i = 2;
    if (special) { m[i++] = (send_pid ? 1 : 0) | (nh << 1); if (send_pid) { m[i++] = 0; m[i++] = 0; } for (u32 k = 0; k < nh; k++) m[i++] = handles[k]; }
    if (nbuf) { m[i++] = (u32)alen; m[i++] = (u32)abuf; m[i++] = (u32)((abuf >> 36) & 7) << 2 | (u32)((alen >> 32) & 15) << 24 | (u32)((abuf >> 32) & 15) << 28; }
    i = (i + 3) & ~3u;   // TLS 按 0x200 对齐，字下标对齐到 4 = 地址对齐到 16
    m[i] = 0x49434653; m[i + 1] = 0; m[i + 2] = cmd; m[i + 3] = 0;
    for (u32 k = 0; k < raw_words; k++) m[i + 4 + k] = raw[k];
}
// 应答：返回 CMIF 结果；*out 指向原始数据；*handle = 第一个句柄（复制或转移）
INLINE u32 cmif_reply(const u32 **out, u32 *handle) {
    const u32 *m = tls();
    u32 i = 2;
    if (m[1] & 0x80000000u) { u32 h = m[i++]; if (h & 1) i += 2; u32 n = ((h >> 1) & 15) + ((h >> 5) & 15); if (n && handle) *handle = m[i]; i += n; }
    i = (i + 3) & ~3u;
    if (out) *out = m + i + 4;
    return m[i] == 0x4f434653 ? m[i + 2] : 0xdead;
}

INLINE void hex(char *d, u32 v) { for (int k = 7; k >= 0; k--) { u32 c = v & 15; d[k] = (char)(c < 10 ? '0' + c : 'a' + c - 10); v >>= 4; } }
// 把立即数 v 的低 n 个字节按小端写到 d（字串都这样拼，不进 .rodata）
INLINE void put(char *d, u64 v, int n) { for (int k = 0; k < n; k++) ((volatile char *)d)[k] = (char)(v >> (8 * k)); }
// 一行：「S2A-HB:」+ 5 字标签，后接若干个「空格 + 8 位十六进制」
INLINE void line(u64 tag, const u32 *v, int n) {
    char b[64];
    put(b, 0x3a42482d413253ull, 7);   // "S2A-HB:"
    put(b + 7, tag, 5);
    u64 at = 12;
    for (int k = 0; k < n; k++) { b[at++] = ' '; hex(b + at, v[k]); at += 8; }
    dbg(b, at);
}

void hb_entry(u64 x0, u64 x1) {
    (void)x0; (void)x1;
    u64 meminfo[6];
    u32 r[5];
    line(0x7972746e65ull, r, 0);                                  // "entry"
    r[0] = svc_get_info(4, 0xffff8001u, 0);                       // HeapRegionAddress
    u64 pc; __asm__ volatile("adr %0, ." : "=r"(pc));             // 本函数所在页（取地址不经重定位）
    r[1] = svc_query_memory(meminfo, pc);
    (void)svc_tick();
    line(0x2020637673ull, r, 2);                                  // "svc  "
    u32 sm = 0, nv = 0, tm = 0;
    u64 port = 0x3a6d73;                                          // "sm:"
    r[0] = svc_connect(&sm, &port);
    u32 zero[2] = {0, 0};
    cmif_request(0, 1, 0, 0, 0, 0, zero, 2);                       // sm Initialize（带 pid）
    r[1] = svc_send(sm); if (!r[1]) r[1] = cmif_reply(0, 0);
    u32 name[2] = {0x7264766e, 0x76};                              // "nvdrv"
    cmif_request(1, 0, 0, 0, 0, 0, name, 2);                       // sm GetService
    r[2] = svc_send(sm); if (!r[2]) r[2] = cmif_reply(0, &nv);
    line(0x2020206d73ull, r, 3);                                  // "sm   "
    u64 heap = 0;
    u32 hr = svc_heap(&heap, 0x200000);
    if (!hr) hr = svc_tmem(&tm, heap, 0x100000);
    u32 hs[2] = {0xffff8001u, tm};
    u32 size[2] = {0x100000, 0};
    cmif_request(3, 0, 2, hs, 0, 0, size, 2);                      // nvdrv Initialize(size, 本进程, 传输内存)
    const u32 *o = 0;
    r[0] = hr ? hr : svc_send(nv); r[1] = 0;
    if (!r[0]) { r[0] = cmif_reply(&o, 0); r[1] = o[0]; }
    char ps[24];
    put(ps, 0x68766e2f7665642full, 8);                            // "/dev/nvh"
    put(ps + 8, 0x6c7274632d74736full, 8);                        // "ost-ctrl"
    put(ps + 16, 0, 8);
    cmif_request(0, 0, 0, 0, (u64)ps, 16, 0, 0);                   // nvdrv Open("/dev/nvhost-ctrl")
    r[2] = svc_send(nv); r[3] = 0xffffffffu; r[4] = 0;
    if (!r[2]) { r[2] = cmif_reply(&o, 0); r[3] = o[0]; r[4] = o[1]; }
    line(0x202020766eull, r, 5);                                  // "nv   "
    svc_exit();
}
