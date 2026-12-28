// 只用于模拟器验收：注入被测应用进程，让它写自己容器里的文件时报“空间不足”。不属于任何构建目标，
// 不影响别的进程，也不占用本机磁盘。
//
// FUBIAO_NOSPACE 指向开关文件：文件在，就按“空间已满”处理；文件内容是还能写多少字节（默认 0），
// 用来模拟写到一半才满。删掉文件等于腾出了空间。每拦下一次往 <开关文件>.hits 追加一行操作名。
#include <copyfile.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/clonefile.h>
#include <sys/param.h>
#include <sys/stat.h>
#include <sys/uio.h>
#include <unistd.h>

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static long long spent;
static ino_t counted;  // 换了一个开关文件就重新计额度

/// 应用数据容器和 App Group 容器里的路径才算。
static int inside(const char *path) {
    const char *home = getenv("HOME");
    if (path == NULL) return 0;
    if (path[0] != '/') return 0;
    if (strncmp(path, "/private", 8) == 0) path += 8;
    if (home && strncmp(home, "/private", 8) == 0) home += 8;
    return (home && strncmp(path, home, strlen(home)) == 0) || strstr(path, "/Containers/Shared/AppGroup/") != NULL;
}

/// 再写 bytes 字节是否放得下。放不下记一笔并置 ENOSPC。
static int fits(const char *path, long long bytes, const char *what) {
    const char *flag = getenv("FUBIAO_NOSPACE");
    if (flag == NULL || !inside(path)) return 1;
    pthread_mutex_lock(&lock);
    int result = 1;
    struct stat found;
    if (stat(flag, &found) == 0) {
        if (found.st_ino != counted) {
            counted = found.st_ino;
            spent = 0;
        }
        long long budget = 0;
        char text[32] = {0};
        int fd = open(flag, O_RDONLY);
        if (fd >= 0) {
            if (read(fd, text, sizeof text - 1) > 0) budget = atoll(text);
            close(fd);
        }
        if (bytes > 0 && spent + bytes <= budget) {
            spent += bytes;
        } else {
            result = 0;
            char hits[MAXPATHLEN];
            snprintf(hits, sizeof hits, "%s.hits", flag);
            int out = open(hits, O_WRONLY | O_CREAT | O_APPEND, 0600);
            if (out >= 0) {
                const char *name = strrchr(path, '/');
                char line[256];
                int length = snprintf(line, sizeof line, "%s %.120s\n", what, name ? name + 1 : path);
                write(out, line, length);
                close(out);
            }
        }
    }
    pthread_mutex_unlock(&lock);
    if (!result) errno = ENOSPC;
    return result;
}

static int descriptor_fits(int fd, long long bytes, const char *what) {
    struct stat found;
    char path[MAXPATHLEN];
    if (getenv("FUBIAO_NOSPACE") == NULL || fstat(fd, &found) != 0 || !S_ISREG(found.st_mode)) return 1;
    if (fcntl(fd, F_GETPATH, path) != 0) return 1;
    return fits(path, bytes, what);
}

#define INTERPOSE(replacement, original) \
    __attribute__((used)) static struct { const void *r; const void *o; } pair_##replacement \
    __attribute__((section("__DATA,__interpose"))) = { (const void *)(replacement), (const void *)(original) };

extern ssize_t write_nocancel(int, const void *, size_t) __asm("_write$NOCANCEL");
extern ssize_t pwrite_nocancel(int, const void *, size_t, off_t) __asm("_pwrite$NOCANCEL");
extern int open_nocancel(const char *, int, ...) __asm("_open$NOCANCEL");

// 系统的 SQLite 走受保护描述符这一组（xnu 的 sys/guarded.h，SDK 里没有声明）。
typedef uint64_t guard_t;
extern ssize_t guarded_write_np(int, const guard_t *, const void *, size_t);
extern ssize_t guarded_pwrite_np(int, const guard_t *, const void *, size_t, off_t);
extern int guarded_open_np(const char *, const guard_t *, unsigned, int, ...);
extern int guarded_open_dprotected_np(const char *, const guard_t *, unsigned, int, int, int, ...);

static ssize_t no_write(int fd, const void *data, size_t size) {
    return descriptor_fits(fd, (long long)size, "write") ? write(fd, data, size) : -1;
}
static ssize_t no_pwrite(int fd, const void *data, size_t size, off_t at) {
    return descriptor_fits(fd, (long long)size, "pwrite") ? pwrite(fd, data, size, at) : -1;
}
static ssize_t no_write_nocancel(int fd, const void *data, size_t size) {
    return descriptor_fits(fd, (long long)size, "write") ? write_nocancel(fd, data, size) : -1;
}
static ssize_t no_pwrite_nocancel(int fd, const void *data, size_t size, off_t at) {
    return descriptor_fits(fd, (long long)size, "pwrite") ? pwrite_nocancel(fd, data, size, at) : -1;
}
static ssize_t no_guarded_write(int fd, const guard_t *guard, const void *data, size_t size) {
    return descriptor_fits(fd, (long long)size, "guarded_write") ? guarded_write_np(fd, guard, data, size) : -1;
}
static ssize_t no_guarded_pwrite(int fd, const guard_t *guard, const void *data, size_t size, off_t at) {
    return descriptor_fits(fd, (long long)size, "guarded_pwrite") ? guarded_pwrite_np(fd, guard, data, size, at) : -1;
}
static ssize_t no_writev(int fd, const struct iovec *parts, int count) {
    long long size = 0;
    for (int i = 0; i < count; i++) size += (long long)parts[i].iov_len;
    return descriptor_fits(fd, size, "writev") ? writev(fd, parts, count) : -1;
}

/// 盘满时新建文件也会失败；打开已有文件不受影响。
static int may_create(const char *path, int flags) {
    struct stat found;
    return !(flags & O_CREAT) || stat(path, &found) == 0 || fits(path, 1, "create");
}
static int no_open(const char *path, int flags, ...) {
    va_list arguments;
    va_start(arguments, flags);
    int mode = (flags & O_CREAT) ? va_arg(arguments, int) : 0;
    va_end(arguments);
    return may_create(path, flags) ? open(path, flags, mode) : -1;
}
static int no_open_nocancel(const char *path, int flags, ...) {
    va_list arguments;
    va_start(arguments, flags);
    int mode = (flags & O_CREAT) ? va_arg(arguments, int) : 0;
    va_end(arguments);
    return may_create(path, flags) ? open_nocancel(path, flags, mode) : -1;
}
static int no_guarded_open(const char *path, const guard_t *guard, unsigned what, int flags, ...) {
    va_list arguments;
    va_start(arguments, flags);
    int mode = (flags & O_CREAT) ? va_arg(arguments, int) : 0;
    va_end(arguments);
    return may_create(path, flags) ? guarded_open_np(path, guard, what, flags, mode) : -1;
}
static int no_guarded_open_protected(const char *path, const guard_t *guard, unsigned what, int flags, int class,
                                     int options, ...) {
    va_list arguments;
    va_start(arguments, options);
    int mode = (flags & O_CREAT) ? va_arg(arguments, int) : 0;
    va_end(arguments);
    return may_create(path, flags) ? guarded_open_dprotected_np(path, guard, what, flags, class, options, mode) : -1;
}
static int no_mkdir(const char *path, mode_t mode) {
    struct stat found;
    return stat(path, &found) == 0 || fits(path, 1, "mkdir") ? mkdir(path, mode) : -1;
}
static long long size_of(const char *path) {
    struct stat found;
    return stat(path, &found) == 0 ? (long long)found.st_size : 1;
}
static int no_clonefile(const char *from, const char *to, uint32_t flags) {
    return fits(to, size_of(from), "clonefile") ? clonefile(from, to, flags) : -1;
}
static int no_copyfile(const char *from, const char *to, copyfile_state_t state, copyfile_flags_t flags) {
    return fits(to, size_of(from), "copyfile") ? copyfile(from, to, state, flags) : -1;
}
static int no_fcopyfile(int from, int to, copyfile_state_t state, copyfile_flags_t flags) {
    struct stat found;
    long long size = fstat(from, &found) == 0 ? (long long)found.st_size : 1;
    return descriptor_fits(to, size, "fcopyfile") ? fcopyfile(from, to, state, flags) : -1;
}

INTERPOSE(no_write, write)
INTERPOSE(no_pwrite, pwrite)
INTERPOSE(no_write_nocancel, write_nocancel)
INTERPOSE(no_pwrite_nocancel, pwrite_nocancel)
INTERPOSE(no_writev, writev)
INTERPOSE(no_guarded_write, guarded_write_np)
INTERPOSE(no_guarded_pwrite, guarded_pwrite_np)
INTERPOSE(no_guarded_open, guarded_open_np)
INTERPOSE(no_guarded_open_protected, guarded_open_dprotected_np)
INTERPOSE(no_open, open)
INTERPOSE(no_open_nocancel, open_nocancel)
INTERPOSE(no_mkdir, mkdir)
INTERPOSE(no_clonefile, clonefile)
INTERPOSE(no_copyfile, copyfile)
INTERPOSE(no_fcopyfile, fcopyfile)
