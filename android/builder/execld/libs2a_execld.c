/* libs2a_execld.so — LD_PRELOAD shim for the on-device packer's glibc guest (Android W^X).
 *
 * Android 10+ forbids an app with targetSdk >= 29 to execve() files in its own data directory
 * (SELinux: untrusted_app may not execute app_data_file). It may still mmap them executable, so
 * the glibc dynamic loader shipped in the APK's native library directory (S2A_LDSO) can load
 * any guest program from the data directory: `ld.so <program> args…` (vivo 12-05: T2 / T4b).
 * The guest itself (bash, python, coreutils, dotnet) spawns children with plain execve(), which
 * the kernel refuses. This shim rewrites those calls:
 *   execve(path, argv, envp) → execve(S2A_LDSO, [S2A_LDSO, "--argv0", argv[0], path, argv[1..]], envp')
 * when path is a dynamically linked ELF whose PT_INTERP is a glibc loader (ld-linux*), or a
 * "#!" script whose interpreter is one (the interpreter becomes the program, as the kernel
 * would do). Anything else — Android's own /system binaries (bionic, linker64), static ELF —
 * goes to the kernel unchanged. envp' = envp with S2A_SELF_EXE=<path>, so the child's
 * readlink / realpath of /proc/self/exe (which names the loader) answer the program instead:
 * the dotnet muxer locates hostfxr from its own path this way.
 *
 * Unset S2A_LDSO = every call goes straight to the kernel (zero intervention on a desktop host).
 * Child-safe: execve may run between vfork() and exec, so the rewrite uses only stack buffers
 * and raw syscalls (no malloc, no locks, no stdio).
 * glibc's execv / execvp / execvpe / execl* / posix_spawn* call the internal __execve, which an
 * interposer cannot see, so those entry points are reimplemented here on top of execve.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <elf.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <spawn.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>

#define MAX_ARGS 4096
#define MAX_ENVS 4096
#define SELF_KEY "S2A_SELF_EXE="

static long raw_execve(const char *p, char *const a[], char *const e[]) { return syscall(SYS_execve, p, a, e); }

static const char *env_get(char *const envp[], const char *key) {   /* key includes '=' */
    size_t n = strlen(key);
    for (char *const *e = envp; e && *e; e++) if (!strncmp(*e, key, n)) return *e + n;
    return NULL;
}

/* glibc loader as PT_INTERP?  1 = yes, 0 = no (bionic / static / not ELF), -1 = unreadable */
static int elf_glibc(int fd) {
    Elf64_Ehdr h;
    if (pread(fd, &h, sizeof h, 0) != (ssize_t)sizeof h) return 0;
    if (memcmp(h.e_ident, ELFMAG, SELFMAG) || h.e_ident[EI_CLASS] != ELFCLASS64 || h.e_phentsize != sizeof(Elf64_Phdr)) return 0;
    for (unsigned i = 0; i < h.e_phnum && i < 64; i++) {
        Elf64_Phdr ph;
        if (pread(fd, &ph, sizeof ph, (off_t)(h.e_phoff + (Elf64_Off)i * sizeof ph)) != (ssize_t)sizeof ph) return 0;
        if (ph.p_type != PT_INTERP) continue;
        char in[256] = {0};
        size_t len = ph.p_filesz < sizeof in - 1 ? ph.p_filesz : sizeof in - 1;
        if (pread(fd, in, len, (off_t)ph.p_offset) <= 0) return 0;
        return strstr(in, "/ld-linux") != NULL;
    }
    return 0;
}

/* Rewrite and exec; returns only on failure (errno set) or when the target is not ours (returns 1). */
static int try_rewrite(const char *path, char *const argv[], char *const envp[], int depth) {
    const char *ldso = env_get(envp, "S2A_LDSO=");
    if (!ldso || !*ldso || depth > 4) return 1;
    int fd = (int)syscall(SYS_openat, AT_FDCWD, path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return 1;                                   /* let the kernel report it */
    char head[256];
    ssize_t n = pread(fd, head, sizeof head - 1, 0);
    int glibc = n > 0 ? elf_glibc(fd) : 0;
    syscall(SYS_close, fd);
    if (n <= 0) return 1;
    head[n] = 0;

    int argc = 0;
    while (argv && argv[argc]) if (++argc >= MAX_ARGS - 8) { errno = E2BIG; return -1; }
    char *na[MAX_ARGS];
    int k = 0;
    if (n > 2 && head[0] == '#' && head[1] == '!') {        /* script: exec the interpreter on it */
        char *s = head + 2, *eol = strchr(s, '\n');
        if (!eol) return 1;
        *eol = 0;
        while (*s == ' ' || *s == '\t') s++;
        char *interp = s;
        while (*s && *s != ' ' && *s != '\t') s++;
        char *arg = NULL;
        if (*s) { *s++ = 0; while (*s == ' ' || *s == '\t') s++; if (*s) { arg = s; size_t l = strlen(arg); while (l && (arg[l - 1] == ' ' || arg[l - 1] == '\t' || arg[l - 1] == '\r')) arg[--l] = 0; } }
        na[k++] = interp;
        if (arg) na[k++] = arg;
        na[k++] = (char *)path;
        for (int i = 1; i < argc; i++) na[k++] = argv[i];
        na[k] = NULL;
        return try_rewrite(interp, na, envp, depth + 1);    /* interpreter is ELF (or another script) */
    }
    if (!glibc) return 1;

    char *ne[MAX_ENVS];
    char self[PATH_MAX + sizeof SELF_KEY];
    size_t pl = strlen(path);
    if (pl >= PATH_MAX) { errno = ENAMETOOLONG; return -1; }
    memcpy(self, SELF_KEY, sizeof SELF_KEY - 1);
    memcpy(self + sizeof SELF_KEY - 1, path, pl + 1);
    int m = 0;
    for (char *const *e = envp; e && *e; e++) {
        if (!strncmp(*e, SELF_KEY, sizeof SELF_KEY - 1)) continue;
        if (m >= MAX_ENVS - 2) { errno = E2BIG; return -1; }
        ne[m++] = *e;
    }
    ne[m++] = self;
    ne[m] = NULL;

    na[k++] = (char *)ldso;
    na[k++] = "--argv0";
    na[k++] = argc ? argv[0] : (char *)path;
    na[k++] = (char *)path;
    for (int i = 1; i < argc; i++) na[k++] = argv[i];
    na[k] = NULL;
    raw_execve(ldso, na, ne);
    return -1;
}

int execve(const char *path, char *const argv[], char *const envp[]) {
    int r = try_rewrite(path, argv, envp, 0);
    if (r < 0) return -1;
    long rc = raw_execve(path, argv, envp);
    if (rc < 0) { errno = (int)-rc; }   /* syscall() already sets errno; keep it */
    return -1;
}

int execv(const char *path, char *const argv[]) { return execve(path, argv, environ); }

int execvpe(const char *file, char *const argv[], char *const envp[]) {
    if (!*file) { errno = ENOENT; return -1; }   /* glibc 声明 file 非空 */
    if (strchr(file, '/')) return execve(file, argv, envp);
    const char *p = env_get(envp, "PATH=");
    if (!p) p = "/usr/local/bin:/usr/bin:/bin";
    int saw_eacces = 0;
    size_t fl = strlen(file);
    while (1) {
        const char *c = strchr(p, ':');
        size_t dl = c ? (size_t)(c - p) : strlen(p);
        char buf[PATH_MAX];
        if (dl + fl + 2 <= sizeof buf) {
            if (dl) { memcpy(buf, p, dl); buf[dl] = '/'; memcpy(buf + dl + 1, file, fl + 1); }
            else memcpy(buf, file, fl + 1);
            execve(buf, argv, envp);
            if (errno == EACCES) saw_eacces = 1;
            else if (errno != ENOENT && errno != ENOTDIR && errno != ESTALE && errno != ELOOP && errno != ENAMETOOLONG) return -1;
        }
        if (!c) break;
        p = c + 1;
    }
    if (saw_eacces) errno = EACCES;
    return -1;
}

int execvp(const char *file, char *const argv[]) { return execvpe(file, argv, environ); }

#define COLLECT_ARGS(first, ap, out, extra)                                   \
    do {                                                                      \
        int i_ = 0; out[i_++] = (char *)(first);                              \
        while (i_ < MAX_ARGS - 1 && (out[i_] = va_arg(ap, char *)) != NULL) i_++; \
        out[i_] = NULL; extra;                                                \
    } while (0)

int execl(const char *path, const char *arg, ...) {
    char *a[MAX_ARGS]; va_list ap; va_start(ap, arg); COLLECT_ARGS(arg, ap, a, (void)0); va_end(ap);
    return execve(path, a, environ);
}
int execlp(const char *file, const char *arg, ...) {
    char *a[MAX_ARGS]; va_list ap; va_start(ap, arg); COLLECT_ARGS(arg, ap, a, (void)0); va_end(ap);
    return execvp(file, a);
}
int execle(const char *path, const char *arg, ...) {
    char *a[MAX_ARGS]; char **e; va_list ap; va_start(ap, arg); COLLECT_ARGS(arg, ap, a, e = va_arg(ap, char **)); va_end(ap);
    return execve(path, a, e);
}

/* posix_spawn(p): glibc spawns through the internal __execve, so a glibc-guest target is spawned as the loader. */
static int spawn_impl(pid_t *pid, const char *path, const posix_spawn_file_actions_t *fa, const posix_spawnattr_t *at,
                      char *const argv[], char *const envp[], int use_path) {
    static int (*real_spawn)(pid_t *, const char *, const posix_spawn_file_actions_t *, const posix_spawnattr_t *, char *const[], char *const[]);
    static int (*real_spawnp)(pid_t *, const char *, const posix_spawn_file_actions_t *, const posix_spawnattr_t *, char *const[], char *const[]);
    if (!env_get(envp, "S2A_LDSO=")) {
        if (use_path) { if (!real_spawnp) real_spawnp = dlsym(RTLD_NEXT, "posix_spawnp"); return real_spawnp(pid, path, fa, at, argv, envp); }
        if (!real_spawn) real_spawn = dlsym(RTLD_NEXT, "posix_spawn");
        return real_spawn(pid, path, fa, at, argv, envp);
    }
    /* glibc still runs the file actions and attributes; it spawns the loader (which is executable from
     * the native library directory) with the rewritten argv instead of the guest file. */
    char *na[MAX_ARGS];
    char resolved[PATH_MAX];
    const char *target = path;
    if (use_path && !strchr(path, '/')) {
        const char *p = env_get(envp, "PATH=");
        if (!p) p = "/usr/local/bin:/usr/bin:/bin";
        target = NULL;
        size_t fl = strlen(path);
        while (p) {
            const char *c = strchr(p, ':');
            size_t dl = c ? (size_t)(c - p) : strlen(p);
            if (dl + fl + 2 <= sizeof resolved) {
                memcpy(resolved, p, dl); resolved[dl] = '/'; memcpy(resolved + dl + 1, path, fl + 1);
                if (!access(resolved, X_OK) || !access(resolved, R_OK)) { target = resolved; break; }
            }
            p = c ? c + 1 : NULL;
        }
        if (!target) return ENOENT;
    }
    int fd = open(target, O_RDONLY | O_CLOEXEC);
    int glibc = fd >= 0 ? elf_glibc(fd) : 0;
    char head[2] = {0};
    if (fd >= 0) { if (pread(fd, head, 2, 0) != 2) head[0] = 0; close(fd); }
    if (!real_spawn) real_spawn = dlsym(RTLD_NEXT, "posix_spawn");
    if (!glibc && !(head[0] == '#' && head[1] == '!')) return real_spawn(pid, target, fa, at, argv, envp);
    int argc = 0;
    while (argv && argv[argc] && argc < MAX_ARGS - 8) argc++;
    const char *ldso = env_get(envp, "S2A_LDSO=");
    int k = 0;
    char line[256];
    if (!glibc) {   /* "#!" script */
        int sfd = open(target, O_RDONLY | O_CLOEXEC);
        ssize_t n = sfd >= 0 ? read(sfd, line, sizeof line - 1) : -1;
        if (sfd >= 0) close(sfd);
        if (n <= 2) return ENOEXEC;
        line[n] = 0;
        char *s = line + 2, *eol = strchr(s, '\n');
        if (!eol) return ENOEXEC;
        *eol = 0;
        while (*s == ' ' || *s == '\t') s++;
        char *interp = s;
        while (*s && *s != ' ' && *s != '\t') s++;
        char *arg = NULL;
        if (*s) { *s++ = 0; while (*s == ' ' || *s == '\t') s++; if (*s) arg = s; }
        na[k++] = (char *)ldso; na[k++] = "--argv0"; na[k++] = interp; na[k++] = interp;
        if (arg) na[k++] = arg;
        na[k++] = (char *)target;
    } else {
        na[k++] = (char *)ldso; na[k++] = "--argv0"; na[k++] = argc ? argv[0] : (char *)target; na[k++] = (char *)target;
    }
    for (int i = 1; i < argc; i++) na[k++] = argv[i];
    na[k] = NULL;
    char *ne[MAX_ENVS];
    char self[PATH_MAX + sizeof SELF_KEY];
    snprintf(self, sizeof self, "%s%s", SELF_KEY, glibc ? target : na[3]);
    int m = 0;
    for (char *const *e = envp; e && *e && m < MAX_ENVS - 2; e++) if (strncmp(*e, SELF_KEY, sizeof SELF_KEY - 1)) ne[m++] = *e;
    ne[m++] = self; ne[m] = NULL;
    return real_spawn(pid, ldso, fa, at, na, ne);
}

int posix_spawn(pid_t *pid, const char *path, const posix_spawn_file_actions_t *fa, const posix_spawnattr_t *at,
                char *const argv[], char *const envp[]) { return spawn_impl(pid, path, fa, at, argv, envp, 0); }
int posix_spawnp(pid_t *pid, const char *file, const posix_spawn_file_actions_t *fa, const posix_spawnattr_t *at,
                 char *const argv[], char *const envp[]) { return spawn_impl(pid, file, fa, at, argv, envp, 1); }

/* /proc/self/exe names the loader; answer the program the shim (or the app) started. */
static const char *self_exe(void) { const char *s = getenv("S2A_SELF_EXE"); return s && *s ? s : NULL; }
static int is_self_exe(const char *p) { return p && (!strcmp(p, "/proc/self/exe") || !strcmp(p, "/proc/thread-self/exe")); }

ssize_t readlink(const char *p, char *buf, size_t len) {
    const char *s = is_self_exe(p) ? self_exe() : NULL;
    if (s) { size_t l = strlen(s); if (l > len) l = len; memcpy(buf, s, l); return (ssize_t)l; }
    return syscall(SYS_readlinkat, AT_FDCWD, p, buf, len);
}

ssize_t readlinkat(int dirfd, const char *p, char *buf, size_t len) {
    const char *s = is_self_exe(p) ? self_exe() : NULL;
    if (s) { size_t l = strlen(s); if (l > len) l = len; memcpy(buf, s, l); return (ssize_t)l; }
    return syscall(SYS_readlinkat, dirfd, p, buf, len);
}

char *realpath(const char *p, char *resolved) {
    static char *(*real)(const char *, char *);
    if (!real) real = dlsym(RTLD_NEXT, "realpath");
    const char *s = is_self_exe(p) ? self_exe() : NULL;
    return real(s ? s : p, resolved);
}
