#ifndef SD_LOG_H
#define SD_LOG_H

#include <fcntl.h>
#include <limits.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

// Lightweight dev-only diagnostic log at ~/Library/Logs/SignalDeck/dev.log.
// Compiled active with -DSD_DEV_LOG (./build.sh --dev) or opted in at runtime
// with SD_LOG=1; zero I/O and zero files created in normal release runs.
static inline int sd_log_fd(void) {
    static int fd = -2;
    if (fd != -2) return fd;
    const char *env = getenv("SD_LOG");
#ifdef SD_DEV_LOG
    bool on = !env || strcmp(env, "0") != 0;
#else
    bool on = env && strcmp(env, "1") == 0;
#endif
    if (!on) { fd = -1; return fd; }
    const char *home = getenv("HOME");
    if (!home || !*home) { fd = -1; return fd; }
    char dir[PATH_MAX], path[PATH_MAX];
    if (snprintf(dir, sizeof dir, "%s/Library/Logs/SignalDeck", home) >= (int)sizeof dir) { fd = -1; return fd; }
    (void)mkdir(dir, 0700);
    if (snprintf(path, sizeof path, "%s/dev.log", dir) >= (int)sizeof path) { fd = -1; return fd; }
    struct stat st;
    int flags = O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC | O_NOFOLLOW;
    if (stat(path, &st) == 0 && st.st_size > 2 * 1024 * 1024) flags |= O_TRUNC;
    fd = open(path, flags, 0600);
    return fd;
}

static inline void sd_logf(const char *tag, const char *fmt, ...) {
    int fd = sd_log_fd();
    if (fd < 0) return;
    struct timeval tv;
    gettimeofday(&tv, NULL);
    struct tm tm;
    localtime_r(&tv.tv_sec, &tm);
    char line[512];
    int head = snprintf(line, sizeof line, "%02d:%02d:%02d.%03d [%s:%d] ",
                        tm.tm_hour, tm.tm_min, tm.tm_sec, (int)(tv.tv_usec / 1000),
                        tag ? tag : "sd", (int)getpid());
    if (head < 0 || (size_t)head >= sizeof line) return;
    va_list args;
    va_start(args, fmt);
    int body = vsnprintf(line + head, sizeof line - (size_t)head - 1, fmt, args);
    va_end(args);
    size_t total = (size_t)head + (body > 0 ? (size_t)body : 0);
    if (total >= sizeof line - 1) total = sizeof line - 2;
    line[total++] = '\n';
    (void)write(fd, line, total);
}

#endif
