#include "driver.h"
#include "xdr.h"
#include "protocol.h"
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern char **environ;
enum { EXIT_USAGE = 2, EXIT_TIMEOUT = 124, MAX_CAPTURE = 65536, MAX_LIST_MS = 4000,
       ENUMERATE_MS = 1000, PROBE_MS = 1400, SET_MS = 2400 };

static uint64_t now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000u + (uint64_t)ts.tv_nsec / 1000000u;
}

static char executable[PATH_MAX];

// Capture files, not pipes: even a process stuck inside kernel/driver I/O
// cannot retain the caller's stdout/stderr and indefinitely block its reader.
// On expiry SIGKILL our exact child, make only nonblocking waitpid calls, and
// return. A truly uninterruptible worker may remain until its driver returns.
static int run_worker(char *const args[], unsigned timeout_ms, char *out, size_t outcap,
                      char *err, size_t errcap) {
    if (outcap) out[0] = 0;
    if (errcap) err[0] = 0;
    FILE *of = tmpfile(), *ef = tmpfile();
    if (!of || !ef) {
        if (of) fclose(of);
        if (ef) fclose(ef);
        return 1;
    }
    int fdout = fileno(of), fderr = fileno(ef);
    if (fcntl(fdout, F_SETFD, FD_CLOEXEC) < 0 || fcntl(fderr, F_SETFD, FD_CLOEXEC) < 0) {
        fclose(of); fclose(ef); return 1;
    }
    posix_spawn_file_actions_t actions;
    int rc = posix_spawn_file_actions_init(&actions);
    if (rc) { fclose(of); fclose(ef); return 1; }
    rc = posix_spawn_file_actions_adddup2(&actions, fdout, STDOUT_FILENO);
    if (!rc) rc = posix_spawn_file_actions_adddup2(&actions, fderr, STDERR_FILENO);
    if (!rc) rc = posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    pid_t pid = 0;
    if (!rc) rc = posix_spawn(&pid, executable, &actions, NULL, args, environ);
    posix_spawn_file_actions_destroy(&actions);
    if (rc) {
        fclose(of); fclose(ef);
        if (errcap) snprintf(err, errcap, "Cannot start display worker (%d)\n", rc);
        return 1;
    }
    int status = 0, code = 1;
    uint64_t deadline = now_ms() + timeout_ms;
    for (;;) {
        pid_t ended = waitpid(pid, &status, WNOHANG);
        if (ended == pid) { code = WIFEXITED(status) ? WEXITSTATUS(status) : 1; break; }
        if (ended < 0 && errno != EINTR) break;
        if (now_ms() >= deadline) {
            (void)kill(pid, SIGKILL);
            (void)waitpid(pid, &status, WNOHANG);
            code = EXIT_TIMEOUT;
            break;
        }
        struct timespec pause = {0, 10000000};
        (void)nanosleep(&pause, NULL);
    }
    if (code != EXIT_TIMEOUT && outcap > 0) {
        ssize_t n = pread(fdout, out, outcap - 1, 0);
        out[n > 0 ? (size_t)n : 0] = 0;
    }
    if (errcap > 0 && (code != EXIT_TIMEOUT || getenv("SD_DISPLAY_DIAGNOSTICS"))) {
        ssize_t n = pread(fderr, err, errcap - 1, 0);
        err[n > 0 ? (size_t)n : 0] = 0;
    }
    fclose(of); fclose(ef);
    return code;
}

static unsigned remaining_ms(uint64_t deadline, unsigned cap) {
    uint64_t now = now_ms();
    if (now >= deadline) return 0;
    uint64_t left = deadline - now;
    return left < cap ? (unsigned)left : cap;
}

static int list(bool allow_ddc) {
    char rows[MAX_CAPTURE], diagnostic[2048];
    uint64_t deadline = now_ms() + MAX_LIST_MS;
    char *args[] = { executable, "_enumerate", NULL };
    int status = run_worker(args, ENUMERATE_MS, rows, sizeof rows, diagnostic, sizeof diagnostic);
    if (status) {
        if (status == EXIT_TIMEOUT) fputs("Display enumeration timed out\n", stderr);
        else if (*diagnostic) fputs(diagnostic, stderr);
        else fputs("Display enumeration failed\n", stderr);
        return status;
    }
    char *cursor = rows;
    char *line;
    while ((line = strsep(&cursor, "\n"))) {
        char *name = strchr(line, '\t');
        if (!name) continue;
        *name++ = 0;
        uint32_t id;
        if (!sd_parse_uint32(line, &id) || !id || !*name || strchr(name, '\t')) continue;
        // A timed-out/unavailable monitor remains visible, but controls are disabled.
        int brightness = -1;
        char value[64] = {0};
        unsigned budget = remaining_ms(deadline, PROBE_MS);
        if (budget >= 100) {
            char *probe[] = { executable, allow_ddc ? "_probe" : "_probe-native", line, NULL };
            int result = run_worker(probe, budget, value, sizeof value, diagnostic, sizeof diagnostic);
            uint32_t parsed;
            char *newline = strchr(value, '\n');
            if (newline && newline[1] == 0) *newline = 0;
            if (result == 0 && sd_parse_uint32(value, &parsed) && parsed <= 100) brightness = (int)parsed;
            if (getenv("SD_DISPLAY_DIAGNOSTICS")) {
                fprintf(stderr, "Display %u status=%d\n%s", id, result, diagnostic);
            }
        }
        printf("%u\t%s\t%d\t%d\n", id, name, brightness, brightness >= 0);
    }
    return 0;
}

static bool write_all(int fd, const void *buf, size_t len) {
    const uint8_t *p = buf;
    while (len > 0) {
        ssize_t n = write(fd, p, len);
        if (n > 0) { p += n; len -= (size_t)n; continue; }
        if (n < 0 && errno == EINTR) continue;
        return false;
    }
    return true;
}

static int run_native_line(char *line, void *ctx) {
    (void)ctx;
    char *tok[4] = {0};
    int n = 0;
    char *cur = line;
    while (n < 4) {
        while (*cur == ' ') cur++;
        if (!*cur) break;
        tok[n++] = cur;
        while (*cur && *cur != ' ') cur++;
        if (*cur) *cur++ = 0;
    }
    uint32_t id = 0, percent = 0;
    if (n == 2 && !strcmp(tok[0], "_probe-native") && sd_parse_uint32(tok[1], &id) && id)
        return sd_probe(id, false);
    if (n == 3 && !strcmp(tok[0], "_drag-native") && sd_parse_uint32(tok[1], &id) && id &&
        sd_parse_uint32(tok[2], &percent) && percent <= 100)
        return sd_set_native(id, percent);
    fputs("Invalid native display command\n", stderr);
    return 2;
}

typedef struct {
    uint32_t display_id;
    SDDDCSession session;
} DDCLoopCtx;

static int run_ddc_line(char *line, void *raw) {
    DDCLoopCtx *ctx = raw;
    char *tok[4] = {0};
    int n = 0;
    char *cur = line;
    while (n < 4) {
        while (*cur == ' ') cur++;
        if (!*cur) break;
        tok[n++] = cur;
        while (*cur && *cur != ' ') cur++;
        if (*cur) *cur++ = 0;
    }
    uint32_t id = 0, percent = 0;
    if (n == 2 && !strcmp(tok[0], "_probe") && sd_parse_uint32(tok[1], &id) && id == ctx->display_id) {
        unsigned val = 0;
        if (ctx->session.service) {
            if (sd_ddc_probe(&ctx->session, &val) == 0) { printf("%u\n", val); return 0; }
        }
        if (sd_ddc_open(&ctx->session, id, &val)) { printf("%u\n", val); return 0; }
        return 1;
    }
    if (n == 3 && !strcmp(tok[0], "_drag") && sd_parse_uint32(tok[1], &id) && id == ctx->display_id &&
        sd_parse_uint32(tok[2], &percent) && percent <= 100) {
        if (!ctx->session.service && !sd_ddc_open(&ctx->session, id, NULL)) {
            fputs("No unambiguous readable DDC brightness channel; no change made\n", stderr);
            return 1;
        }
        return sd_ddc_drag(&ctx->session, percent);
    }
    fputs("Invalid DDC display command\n", stderr);
    return 2;
}

// Shared framed stdio loop for warm on-demand workers (native DisplayServices
// and per-display isolated DDC sessions). Auto-exits cleanly after idle_ms.
static int serve_loop(pid_t parent, int idle_ms, int (*handler)(char *, void *), void *ctx) {
    if (parent <= 1 || getppid() != parent) return EXIT_USAGE;
    signal(SIGPIPE, SIG_IGN);
    FILE *cap = tmpfile();
    if (!cap) return 1;
    int cap_fd = fileno(cap);
    int proto_fd = dup(STDOUT_FILENO);
    if (proto_fd < 0 || fcntl(proto_fd, F_SETFD, FD_CLOEXEC) < 0 || fcntl(cap_fd, F_SETFD, FD_CLOEXEC) < 0) {
        if (proto_fd >= 0) close(proto_fd);
        fclose(cap);
        return 1;
    }
    if (dup2(cap_fd, STDOUT_FILENO) < 0 || dup2(cap_fd, STDERR_FILENO) < 0) {
        close(proto_fd); fclose(cap); return 1;
    }
    char buf[128];
    size_t used = 0;
    for (;;) {
        if (getppid() != parent) break;
        struct pollfd p = { .fd = STDIN_FILENO, .events = POLLIN };
        int r = poll(&p, 1, idle_ms);
        if (r < 0) { if (errno == EINTR) continue; break; }
        if (r == 0 || !(p.revents & POLLIN)) break;
        char chunk[64];
        ssize_t n = read(STDIN_FILENO, chunk, sizeof(chunk));
        if (n <= 0) { if (n < 0 && errno == EINTR) continue; break; }
        for (ssize_t i = 0; i < n; ++i) {
            if (chunk[i] != '\n') {
                if (chunk[i] == 0 || used >= sizeof(buf) - 1) { close(proto_fd); fclose(cap); return 1; }
                buf[used++] = chunk[i];
                continue;
            }
            buf[used] = 0;
            used = 0;
            int rc = 1;
            fflush(stdout); fflush(stderr);
            if (ftruncate(cap_fd, 0) == 0 && lseek(cap_fd, 0, SEEK_SET) == 0) {
                alarm(4);
                rc = handler(buf, ctx);
                alarm(0);
                fflush(stdout); fflush(stderr);
            }
            off_t off = lseek(cap_fd, 0, SEEK_CUR);
            size_t len = (off > 0) ? (size_t)off : 0;
            if (len > 65535) len = 65535;
            char hdr[48];
            int hlen = snprintf(hdr, sizeof(hdr), "%d\t%zu\n", rc, len);
            if (hlen <= 0 || !write_all(proto_fd, hdr, (size_t)hlen)) { close(proto_fd); fclose(cap); return 0; }
            size_t sent = 0;
            while (sent < len) {
                char out[4096];
                size_t want = len - sent < sizeof(out) ? len - sent : sizeof(out);
                ssize_t got = pread(cap_fd, out, want, (off_t)sent);
                if (got <= 0) break;
                if (!write_all(proto_fd, out, (size_t)got)) { close(proto_fd); fclose(cap); return 0; }
                sent += (size_t)got;
            }
        }
    }
    close(proto_fd);
    fclose(cap);
    return 0;
}

static int serve_native(pid_t parent) {
    return serve_loop(parent, 4000, run_native_line, NULL);
}

static int serve_ddc(uint32_t display_id, pid_t parent) {
    DDCLoopCtx ctx = { .display_id = display_id, .session = { .lock_fd = -1 } };
    int rc = serve_loop(parent, 6000, run_ddc_line, &ctx);
    sd_ddc_close(&ctx.session);
    return rc;
}

static int usage(void) {
    fputs("Usage: sd-displays list | list-native | set <display-id> <0..100> | xdr-list | xdr-run <id> <1..25> <parent-pid>\n", stderr);
    return EXIT_USAGE;
}

int main(int argc, char **argv) {
    // All actual Apple framework calls are executed in disposable children;
    // the supervisor never enters a display driver.
    uint32_t id, percent, parent_pid;
    if (argc == 3 && !strcmp(argv[1], "serve") && sd_parse_uint32(argv[2], &parent_pid) && parent_pid > 1) return serve_native((pid_t)parent_pid);
    if (argc == 4 && !strcmp(argv[1], "serve-ddc") && sd_parse_uint32(argv[2], &id) && id && sd_parse_uint32(argv[3], &parent_pid) && parent_pid > 1) return serve_ddc(id, (pid_t)parent_pid);
    if (argc == 2 && !strcmp(argv[1], "_xdr-list")) { alarm(4); return sd_xdr_list(); }
    if (argc == 5 && !strcmp(argv[1], "xdr-run") && sd_parse_uint32(argv[2], &id) && id && sd_parse_uint32(argv[3], &percent) && percent >= 1 && percent <= 25 && sd_parse_uint32(argv[4], &parent_pid)) return sd_xdr_run(id, percent, parent_pid);
    if (argc == 2 && !strcmp(argv[1], "_enumerate")) { alarm(4); return sd_enumerate(); }
    if (argc == 3 && (!strcmp(argv[1], "_probe") || !strcmp(argv[1], "_probe-native")) &&
        sd_parse_uint32(argv[2], &id) && id) { alarm(4); return sd_probe(id, !strcmp(argv[1], "_probe")); }
    if (argc == 4 && !strcmp(argv[1], "_drag-native") &&
        sd_parse_uint32(argv[2], &id) && id &&
        sd_parse_uint32(argv[3], &percent) && percent <= 100) { alarm(4); return sd_set_native(id, percent); }
    if (argc == 4 && (!strcmp(argv[1], "_set") || !strcmp(argv[1], "_drag")) &&
        sd_parse_uint32(argv[2], &id) && id &&
        sd_parse_uint32(argv[3], &percent) && percent <= 100) { alarm(4); return sd_set(id, percent, !strcmp(argv[1], "_set")); }

    char path[PATH_MAX];
    uint32_t size = sizeof path;
    if (_NSGetExecutablePath(path, &size) || !realpath(path, executable)) {
        fputs("Could not resolve display helper executable\n", stderr);
        return 1;
    }
#ifdef SD_TEST
    if (argc == 2 && !strcmp(argv[1], "_test_sleep")) { sleep(30); return 0; }
    if (argc == 2 && !strcmp(argv[1], "_test_timeout")) {
        char out[64], err[64];
        char *args[] = { executable, "_test_sleep", NULL };
        uint64_t start = now_ms();
        int code = run_worker(args, 150, out, sizeof out, err, sizeof err);
        return code == EXIT_TIMEOUT && now_ms() - start < 1000 ? 0 : 1;
    }
#endif
    if (argc == 2 && !strcmp(argv[1], "list")) return list(true);
    if (argc == 2 && !strcmp(argv[1], "list-native")) return list(false);
    if (argc == 2 && !strcmp(argv[1], "xdr-list")) {
        char out[8192], err[2048];
        char *args[] = { executable, "_xdr-list", NULL };
        int result = run_worker(args, ENUMERATE_MS, out, sizeof out, err, sizeof err);
        if (!result) fputs(out, stdout);
        return result;
    }
    if (argc != 4 || strcmp(argv[1], "set") || !sd_parse_uint32(argv[2], &id) || !id ||
        !sd_parse_uint32(argv[3], &percent) || percent > 100) return usage();
    char *args[] = { executable, "_set", argv[2], argv[3], NULL };
    char out[64], err[2048];
    int status = run_worker(args, SET_MS, out, sizeof out, err, sizeof err);
    if (status == EXIT_TIMEOUT) fputs("Display operation timed out; result unknown, refresh before retrying\n", stderr);
    else if (status && *err) fputs(err, stderr);
    else if (status) fputs("Display operation failed\n", stderr);
    return status;
}
