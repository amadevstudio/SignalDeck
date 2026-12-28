#include "network.h"
#include "completion.h"
#include "metric_history.h"

#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <net/if_dl.h>
#include <net/route.h>
#include <sys/sysctl.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <errno.h>
#include <limits.h>
#include <stdarg.h>
#include <ctype.h>
#include <libproc.h>
#include <sys/proc_info.h>
#include <sys/time.h>
#include <pthread.h>
#include <spawn.h>
#include <sys/wait.h>
#include <signal.h>
#include <poll.h>
#include <fcntl.h>
#include <unistd.h>
#include <time.h>

#include <SystemConfiguration/SystemConfiguration.h>

// getifaddrs exposes 32-bit counters on Darwin. Read the routing table once
// per sample and match 64-bit link records by interface index.
int sd_net_link_bytes(const void *messages, size_t len, unsigned index, SDNetIfaceBytes *out) {
    const unsigned char *p=messages;
    while (p && out && len>=4) {
        uint16_t size;
        memcpy(&size,p,sizeof size);
        if (size<4 || size>len) return 0;
        if (p[3]==RTM_IFINFO2 && size>=sizeof(struct if_msghdr2)) {
            struct if_msghdr2 msg;
            memcpy(&msg,p,sizeof msg);
            if (msg.ifm_index==index) {
                out->rx_bytes=msg.ifm_data.ifi_ibytes;
                out->tx_bytes=msg.ifm_data.ifi_obytes;
                return 1;
            }
        }
        p+=size;
        len-=size;
    }
    return 0;
}

static void *link_table(size_t *len) {
    int mib[]={CTL_NET,PF_ROUTE,0,0,NET_RT_IFLIST2,0};
    for (int attempt=0;attempt<2;attempt++) {
        if (sysctl(mib,6,NULL,len,NULL,0) || !*len) break;
        void *buf=malloc(*len);
        if (!buf) break;
        if (!sysctl(mib,6,buf,len,NULL,0)) return buf;
        free(buf);
    }
    return NULL;
}

SDNetTotals sd_net_aggregate(const SDNetIfaceBytes *ifaces, size_t count) {
    SDNetTotals t = {0};
    for (size_t i = 0; i < count; i++) {
        if (ifaces[i].is_loopback) continue;
        if (ifaces[i].is_vpn_tunnel) {
            continue;
        }
        t.rx_bytes += ifaces[i].rx_bytes;
        t.tx_bytes += ifaces[i].tx_bytes;
    }
    return t;
}

int sd_net_tunnel(const char *name) {
    return name && (!strncmp(name,"utun",4) || !strncmp(name,"ipsec",5) || !strncmp(name,"ppp",3));
}

// Primary route and LAN address can belong to different interfaces.
static int default_route(char *name, size_t cap) {
    CFStringRef keys[] = {CFSTR("State:/Network/Global/IPv4"), CFSTR("State:/Network/Global/IPv6")};
    for (size_t i=0;i<2;i++) {
        CFPropertyListRef state=SCDynamicStoreCopyValue(NULL,keys[i]);
        if (!state) continue;
        CFStringRef iface=CFGetTypeID(state)==CFDictionaryGetTypeID() ?
            CFDictionaryGetValue(state,kSCDynamicStorePropNetPrimaryInterface) : NULL;
        int valid=iface && CFGetTypeID(iface)==CFStringGetTypeID() &&
            CFStringGetCString(iface,name,cap,kCFStringEncodingUTF8);
        CFRelease(state);
        if (valid) return 1;
    }
    return 0;
}

static char network_base[4096];
static SDRateHistory g_net_history;
// Keep whole measured bytes/sec, not the old percent-of-maximum display
// values. The maximum possible delta (uint64) over >0.05s fits 22 bytes.
int sd_net_history_format(const double *samples, size_t count, char *out, size_t cap) {
    if (!out || !cap) return 0;
    out[0] = 0;
    if (!samples && count) return 0;
    size_t pos = 0;
    for (size_t i=0; i<count; i++) {
        if (!isfinite(samples[i]) || samples[i]<0) { out[0]=0; return 0; }
        int n = snprintf(out+pos, cap-pos, "%s%.0f", i ? "," : "", samples[i]);
        if (n < 0 || (size_t)n >= cap-pos) { out[0]=0; return 0; }
        pos += (size_t)n;
    }
    return 1;
}

static void format_rate(double bps, char *out, size_t cap) {
    if (bps < 1024.0) snprintf(out, cap, "%.0f B/s", bps < 0 ? 0 : bps);
    else if (bps < 1024.0 * 1024.0) snprintf(out, cap, "%.1f KB/s", bps / 1024.0);
    else snprintf(out, cap, "%.2f MB/s", bps / (1024.0 * 1024.0));
}

// Parse strictly from the right: process labels themselves may contain commas.
// Only PID and the two counters are consumed; names come from libproc.
static int parse_u64(const char *p, const char *end, uint64_t *out) {
    if (p == end) return 0;
    uint64_t n = 0;
    for (; p < end; p++) {
        unsigned char c = (unsigned char)*p;
        if (c < '0' || c > '9' || n > (UINT64_MAX - (c - '0')) / 10) return 0;
        n = n * 10 + (c - '0');
    }
    *out = n;
    return 1;
}

int sd_net_parse_process_row(const char *line, SDNetProcessSample *out) {
    if (!out) return 0;
    *out = (SDNetProcessSample){0};
    if (!line) return 0;
    const char *end = line + strlen(line);
    if (end > line && end[-1] == '\r') end--;
    if (end == line || end[-1] != ',') return 0;
    const char *tx_end = end - 1, *tx_start = tx_end;
    while (tx_start > line && tx_start[-1] != ',') tx_start--;
    if (tx_start == line) return 0;
    const char *rx_end = tx_start - 1, *rx_start = rx_end;
    while (rx_start > line && rx_start[-1] != ',') rx_start--;
    if (rx_start == line) return 0;
    const char *label_end = rx_start - 1;
    // Some releases quote labels with special characters.
    if (label_end > line && label_end[-1] == '"' && line[0] == '"') label_end--;
    const char *pid_start = label_end;
    while (pid_start > line && pid_start[-1] >= '0' && pid_start[-1] <= '9') pid_start--;
    uint64_t pid = 0, rx = 0, tx = 0;
    if (pid_start <= line + 1 || pid_start[-1] != '.' ||
        !parse_u64(pid_start, label_end, &pid) || pid == 0 || pid > INT32_MAX ||
        !parse_u64(rx_start, rx_end, &rx) || !parse_u64(tx_start, tx_end, &tx)) return 0;
    out->pid = (int32_t)pid;
    out->rx_bytes = rx;
    out->tx_bytes = tx;
    return 1;
}

#define SD_NET_MAX_GAP_NS UINT64_C(90000000000)
#define SD_NET_MIN_GAP_NS UINT64_C(50000000)
#define SD_NET_MAX_ROWS 1024
#define SD_NET_OUTPUT_CAP (256 * 1024)
#define SD_NET_TIMEOUT_NS UINT64_C(2000000000)
#define SD_NET_MIN_LAUNCH_NS UINT64_C(500000000)
#ifndef SD_NETWORK_TEST_NETTOP_PATH
#define SD_NETWORK_TEST_NETTOP_PATH "/usr/bin/nettop"
#endif
#define SD_NET_TOP 4
#define SD_NET_NAME_CAP 64

int sd_net_process_delta(const SDNetProcessSample *prev, const SDNetProcessSample *cur,
                         uint64_t elapsed_ns, double *rx_bps, double *tx_bps) {
    if (!rx_bps || !tx_bps) return 0;
    *rx_bps = *tx_bps = 0;
    if (!prev || !cur || !prev->identity_valid || !cur->identity_valid ||
        prev->pid <= 0 || prev->pid != cur->pid || prev->uid != cur->uid ||
        prev->start_sec == 0 || prev->start_sec != cur->start_sec ||
        prev->start_usec != cur->start_usec || elapsed_ns < SD_NET_MIN_GAP_NS ||
        elapsed_ns > SD_NET_MAX_GAP_NS || cur->rx_bytes < prev->rx_bytes ||
        cur->tx_bytes < prev->tx_bytes) return 0;
    *rx_bps = (double)(cur->rx_bytes - prev->rx_bytes) * 1e9 / (double)elapsed_ns;
    *tx_bps = (double)(cur->tx_bytes - prev->tx_bytes) * 1e9 / (double)elapsed_ns;
    return 1;
}

int sd_net_bundle_key(const char *path, char *out, size_t cap) {
    if (!out || !cap) return 0;
    out[0] = 0;
    if (!path || path[0] != '/') return 0;
    const char *end = strcasestr(path, ".app/Contents/");
    if (!end || end == path || end[-1] == '/') return 0;
    size_t len = (size_t)(end - path) + 4;
    if (len >= cap) return 0;
    memcpy(out, path, len);
    out[len] = 0;
    return 1;
}

typedef struct {
    SDNetProcessSample sample;
    char name[SD_NET_NAME_CAP];
    char *bundle; // exact outer app path; never exposed in the TSV
} SDNetProcessRow;

typedef struct {
    uint64_t sampled_ns;
    size_t count, reported;
    SDNetProcessRow rows[SD_NET_MAX_ROWS];
} SDNetFrame;

typedef struct {
    char name[SD_NET_NAME_CAP];
    double rx_bps, tx_bps;
    int32_t pid;
} SDNetRank;

typedef enum { SD_NET_WARMING, SD_NET_READY, SD_NET_UNAVAILABLE } SDNetStatus;
typedef struct {
    SDNetStatus status;
    size_t matched, reported;
    uint64_t elapsed_ns, sampled_ns;
    SDNetRank rx[SD_NET_TOP], tx[SD_NET_TOP];
    size_t rx_count, tx_count;
} SDNetRankings;

typedef struct {
    pthread_mutex_t lock;
    unsigned long generation;
    int running, reopen;
    pid_t child;
    uint64_t last_launch_ns;
    SDNetFrame *previous;
    SDNetRankings rankings;
} SDNetCollector;

static pthread_cond_t net_cancel=PTHREAD_COND_INITIALIZER;
static SDNetCollector g_proc = { .lock = PTHREAD_MUTEX_INITIALIZER };
typedef struct { unsigned long generation; SDNetFrame *previous; } SDNetWork;

static void free_frame(SDNetFrame *frame) {
    if (!frame) return;
    for (size_t i = 0; i < frame->count; i++) free(frame->rows[i].bundle);
    free(frame);
}

// Keep only a printable, complete UTF-8 field for the TSV renderer.
static void net_safe_name(char *out, size_t cap, const char *src, size_t len) {
    size_t n = 0;
    for (size_t i = 0; i < len && src[i] && n + 1 < cap;) {
        unsigned char c = (unsigned char)src[i];
        size_t k = c < 0x80 ? 1 : (c >= 0xc2 && c <= 0xdf ? 2 :
                   (c >= 0xe0 && c <= 0xef ? 3 : (c >= 0xf0 && c <= 0xf4 ? 4 : 0)));
        if (k == 1) {
            out[n++] = c < 0x20 || c == 0x7f ? '?' : (char)c;
            ++i;
        } else {
            int ok = k && k <= len - i;
            for (size_t a = 1; ok && a < k; a++)
                ok = ((unsigned char)src[i + a] & 0xc0) == 0x80;
            if (ok && k == 3) {
                unsigned char b = (unsigned char)src[i+1];
                ok = !(c == 0xe0 && b < 0xa0) && !(c == 0xed && b > 0x9f);
            }
            if (ok && k == 4) {
                unsigned char b = (unsigned char)src[i+1];
                ok = !(c == 0xf0 && b < 0x90) && !(c == 0xf4 && b > 0x8f);
            }
            if (!ok) { out[n++] = '?'; ++i; continue; }
            if (n + k >= cap) break;
            memcpy(out + n, src + i, k);
            n += k; i += k;
        }
    }
    out[n] = 0;
}

static int read_identity(pid_t pid, struct proc_bsdinfo *bsd) {
    memset(bsd, 0, sizeof(*bsd));
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, bsd, sizeof(*bsd)) == sizeof(*bsd)
        && bsd->pbi_pid == (uint32_t)pid && bsd->pbi_start_tvsec != 0;
}

static int enrich_row(SDNetProcessRow *row, const struct timeval *started_wall) {
    struct proc_bsdinfo bsd, check;
    pid_t pid = row->sample.pid;
    if (!read_identity(pid, &bsd)) return 0;
    char path[PROC_PIDPATHINFO_MAXSIZE] = {0}, key[PROC_PIDPATHINFO_MAXSIZE] = {0};
    // A verified, exact path allows grouping; without it we keep PID separation.
    const int has_path = proc_pidpath(pid, path, sizeof(path)) > 0;
    if (!read_identity(pid, &check) || check.pbi_start_tvsec != bsd.pbi_start_tvsec ||
        check.pbi_start_tvusec != bsd.pbi_start_tvusec || check.pbi_uid != bsd.pbi_uid)
        return 0;
    // Refuse a PID whose current owner started after this enumerator began.
    // Avoid attribution if a listed process exited/reused its PID during capture.
    if (started_wall && (bsd.pbi_start_tvsec > (uint64_t)started_wall->tv_sec ||
        (bsd.pbi_start_tvsec == (uint64_t)started_wall->tv_sec &&
         bsd.pbi_start_tvusec > (uint64_t)started_wall->tv_usec))) return 0;
    row->sample.start_sec = bsd.pbi_start_tvsec;
    row->sample.start_usec = bsd.pbi_start_tvusec;
    row->sample.uid = bsd.pbi_uid;
    row->sample.identity_valid = 1;
    if (has_path && sd_net_bundle_key(path, key, sizeof(key))) {
        row->bundle = strdup(key);
        if (!row->bundle) return 0;
        const char *base = strrchr(key, '/');
        base = base ? base + 1 : key;
        size_t len = strlen(base);
        net_safe_name(row->name, sizeof(row->name), base, len >= 4 ? len - 4 : len);
    } else {
        const char *name = check.pbi_name[0] ? check.pbi_name : check.pbi_comm;
        size_t name_len = check.pbi_name[0] ? sizeof(check.pbi_name) : sizeof(check.pbi_comm);
        char suffix[20];
        snprintf(suffix, sizeof(suffix), " [%d]", pid);
        net_safe_name(row->name, sizeof(row->name) - strlen(suffix), name, name_len);
        if (!row->name[0]) strlcpy(row->name, "Process", sizeof(row->name));
        strlcat(row->name, suffix, sizeof(row->name));
    }
    return 1;
}

static int cmp_pid(const void *a, const void *b) {
    int32_t x = ((const SDNetProcessRow *)a)->sample.pid;
    int32_t y = ((const SDNetProcessRow *)b)->sample.pid;
    return (x > y) - (x < y);
}
static int same_group(const SDNetProcessRow *a, const SDNetProcessRow *b) {
    if (!!a->bundle != !!b->bundle) return 0;
    if (a->bundle) return a->sample.uid == b->sample.uid && strcmp(a->bundle, b->bundle) == 0;
    return a->sample.pid == b->sample.pid && strcmp(a->name, b->name) == 0;
}

static SDNetFrame *parse_frame(char *csv, uint64_t sampled_ns, const struct timeval *started_wall) {
    SDNetFrame *frame = calloc(1, sizeof(*frame));
    if (!frame) return NULL;
    frame->sampled_ns = sampled_ns;
    size_t rows = 0;
    int header = 0;
    char *next = csv;
    while (next && *next) {
        char *line = strsep(&next, "\n");
        if (!line || !*line || !strcmp(line, "\r")) continue;
        if (!strcmp(line, ",bytes_in,bytes_out,") || !strcmp(line, ",bytes_in,bytes_out,\r")) {
            if (header) goto bad;
            header = 1;
            continue;
        }
        if (!header || ++rows > SD_NET_MAX_ROWS) goto bad;
        SDNetProcessRow *row = &frame->rows[frame->count];
        frame->reported++;
        if (!sd_net_parse_process_row(line, &row->sample)) continue;
        if (enrich_row(row, started_wall)) frame->count++;
    }
    if (!header) goto bad;
    qsort(frame->rows, frame->count, sizeof(frame->rows[0]), cmp_pid);
    for (size_t i = 1; i < frame->count; i++)
        if (frame->rows[i-1].sample.pid == frame->rows[i].sample.pid) goto bad;
    return frame;
bad:
    free_frame(frame);
    return NULL;
}

typedef struct { const SDNetProcessRow *key; SDNetRank rank; } SDNetGroup;

static int cmp_rx(const void *a, const void *b) {
    const SDNetRank *x = a, *y = b;
    if (x->rx_bps != y->rx_bps) return x->rx_bps > y->rx_bps ? -1 : 1;
    int name = strcmp(x->name, y->name);
    return name ? name : (x->pid > y->pid) - (x->pid < y->pid);
}
static int cmp_tx(const void *a, const void *b) {
    const SDNetRank *x = a, *y = b;
    if (x->tx_bps != y->tx_bps) return x->tx_bps > y->tx_bps ? -1 : 1;
    int name = strcmp(x->name, y->name);
    return name ? name : (x->pid > y->pid) - (x->pid < y->pid);
}

static SDNetRankings build_rankings(const SDNetFrame *previous, const SDNetFrame *current) {
    SDNetRankings r = {.status = SD_NET_UNAVAILABLE};
    if (!current) return r;
    r.sampled_ns = current->sampled_ns;
    r.reported = current->reported;
    if (!current->count && current->reported) return r; // no readable identity
    r.status = SD_NET_WARMING;
    if (!previous || current->sampled_ns <= previous->sampled_ns) return r;
    r.elapsed_ns = current->sampled_ns - previous->sampled_ns;
    if (r.elapsed_ns < SD_NET_MIN_GAP_NS || r.elapsed_ns > SD_NET_MAX_GAP_NS) return r;
    if (!current->count) { r.status = SD_NET_READY; return r; }
    SDNetGroup *groups = calloc(current->count, sizeof(*groups));
    SDNetRank *list = calloc(current->count, sizeof(*list));
    if (!groups || !list) { free(groups); free(list); return r; }
    size_t group_count = 0;
    for (size_t i = 0; i < current->count; i++) {
        const SDNetProcessRow *cur = &current->rows[i];
        const SDNetProcessRow *prev = bsearch(cur, previous->rows, previous->count,
                                             sizeof(*prev), cmp_pid);
        double rx, tx;
        if (!prev || !same_group(prev, cur) ||
            !sd_net_process_delta(&prev->sample, &cur->sample, r.elapsed_ns, &rx, &tx)) continue;
        r.matched++;
        size_t j = 0;
        for (; j < group_count; j++) if (same_group(groups[j].key, cur)) break;
        if (j == group_count) {
            groups[j].key = cur;
            groups[j].rank.pid = cur->sample.pid;
            strlcpy(groups[j].rank.name, cur->name, sizeof(groups[j].rank.name));
            group_count++;
        }
        groups[j].rank.rx_bps += rx;
        groups[j].rank.tx_bps += tx;
    }
    for (size_t i = 0; i < group_count; i++) list[i] = groups[i].rank;
    qsort(list, group_count, sizeof(*list), cmp_rx);
    for (size_t i = 0; i < group_count && r.rx_count < SD_NET_TOP && list[i].rx_bps > 0; i++)
        r.rx[r.rx_count++] = list[i];
    qsort(list, group_count, sizeof(*list), cmp_tx);
    for (size_t i = 0; i < group_count && r.tx_count < SD_NET_TOP && list[i].tx_bps > 0; i++)
        r.tx[r.tx_count++] = list[i];
    r.status = r.matched ? SD_NET_READY : SD_NET_WARMING;
    free(groups); free(list);
    return r;
}

// One child at a time; watch the pipe off the UI thread, cap both output and
// duration, and always wait for our own PID. All child publication/reaping is
// serialized with deactivate so cancellation cannot signal a recycled PID.
static int generation_valid(unsigned long generation) {
    pthread_mutex_lock(&g_proc.lock);
    int valid = generation == g_proc.generation;
    pthread_mutex_unlock(&g_proc.lock);
    return valid;
}

static int reap_child(pid_t pid, int *status) {
    pthread_mutex_lock(&g_proc.lock);
    pid_t got;
    do { got = waitpid(pid, status, WNOHANG); } while (got < 0 && errno == EINTR);
    if (got != 0 && g_proc.child == pid) g_proc.child = 0;
    pthread_mutex_unlock(&g_proc.lock);
    return (int)got;
}
static void kill_and_reap_child(pid_t pid, int *status) {
    pthread_mutex_lock(&g_proc.lock);
    if (g_proc.child == pid) {
        (void)kill(pid, SIGKILL);
        // No other thread may signal this PID once the blocking reap begins.
        g_proc.child = 0;
    }
    pthread_mutex_unlock(&g_proc.lock);
    // If driver/kernel teardown delays the child, block only this worker,
    // with no periodic wakeups and no new workers until this one exits.
    while (waitpid(pid, status, 0) < 0 && errno == EINTR) {}
}

static SDNetFrame *read_nettop(unsigned long generation) {
    if (!generation_valid(generation)) return NULL;
    char *csv = malloc(SD_NET_OUTPUT_CAP + 1);
    if (!csv) return NULL;
    int fd[2] = {-1,-1};
    if (pipe(fd) != 0) { free(csv); return NULL; }
    for (size_t i = 0; i < 2; i++) {
        if (fd[i] >= 3) continue;
        int mv = fcntl(fd[i], F_DUPFD_CLOEXEC, 3);
        if (mv < 0) { close(fd[0]); close(fd[1]); free(csv); return NULL; }
        close(fd[i]);
        fd[i] = mv;
    }
    if (fcntl(fd[0], F_SETFL, O_NONBLOCK) < 0 ||
        fcntl(fd[0], F_SETFD, FD_CLOEXEC) < 0 || fcntl(fd[1], F_SETFD, FD_CLOEXEC) < 0) {
        close(fd[0]); close(fd[1]); free(csv); return NULL;
    }
    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attr;
    int err = posix_spawn_file_actions_init(&actions);
    if (err) { close(fd[0]); close(fd[1]); free(csv); return NULL; }
    err = posix_spawnattr_init(&attr);
    if (err) { posix_spawn_file_actions_destroy(&actions); close(fd[0]); close(fd[1]); free(csv); return NULL; }
    err = posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT);
    if (!err) err = posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    if (!err) err = posix_spawn_file_actions_adddup2(&actions, fd[1], STDOUT_FILENO);
    if (!err) err = posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);
    if (!err) err = posix_spawn_file_actions_addclose(&actions, fd[0]);
    if (!err) err = posix_spawn_file_actions_addclose(&actions, fd[1]);
    char *const argv[] = {SD_NETWORK_TEST_NETTOP_PATH,"-P","-n","-L","1","-J","bytes_in,bytes_out",NULL};
    char *const env[] = {"LC_ALL=C","PATH=/usr/bin:/bin",NULL};
    struct timeval started_wall = {0};
    int wall_ok = gettimeofday(&started_wall, NULL) == 0;
    uint64_t started = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    pid_t pid = 0;
    if (!err) err = posix_spawn(&pid, argv[0], &actions, &attr, argv, env);
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attr);
    close(fd[1]);
    if (err) { close(fd[0]); free(csv); return NULL; }
    pthread_mutex_lock(&g_proc.lock);
    g_proc.child = pid;
    if (generation != g_proc.generation) (void)kill(pid, SIGKILL);
    pthread_mutex_unlock(&g_proc.lock);
    size_t len = 0;
    int done = 0, failed = 0, reaped = 0, status = 0;
    while (!failed && !(done && reaped)) {
        uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        if (now < started || now - started >= SD_NET_TIMEOUT_NS || !generation_valid(generation)) {
            failed = 1; break;
        }
        if (!done) {
            struct pollfd pfd = { .fd = fd[0], .events = POLLIN | POLLHUP };
            int rc = poll(&pfd, 1, 25);
            if (rc < 0 && errno != EINTR) { failed = 1; break; }
            if (rc > 0 && pfd.revents & (POLLERR | POLLNVAL)) { failed = 1; break; }
            if (rc > 0 && pfd.revents & (POLLIN | POLLHUP)) {
                ssize_t n = read(fd[0], csv + len, SD_NET_OUTPUT_CAP + 1 - len);
                if (n > 0) { len += (size_t)n; if (len > SD_NET_OUTPUT_CAP) failed = 1; }
                else if (n == 0) done = 1;
                else if (errno != EAGAIN && errno != EINTR) failed = 1;
            }
        } else {
            struct timespec delay = {0, 10000000};
            nanosleep(&delay, NULL);
        }
        if (!reaped) {
            int got = reap_child(pid, &status);
            if (got < 0) { failed = 1; reaped = 1; }
            else if (got == pid) reaped = 1;
        }
    }
    uint64_t finished = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (!reaped) kill_and_reap_child(pid, &status);
    close(fd[0]);
    SDNetFrame *frame = NULL;
    if (!failed && reaped && WIFEXITED(status) && WEXITSTATUS(status) == 0
        && len > 0 && csv[len-1] == '\n' && memchr(csv, 0, len) == NULL) {
        csv[len] = 0;
        frame = parse_frame(csv, started + (finished - started) / 2, wall_ok ? &started_wall : NULL);
    }
    free(csv);
    return frame;
}

static int net_sample(SDNetWork *work) {
    SDNetFrame *frame = read_nettop(work->generation);
    // A cold start needs a pair. One cancellable half-second interval,
    // independent of the regular sampling cadence.
    if (!work->previous && frame && generation_valid(work->generation)) {
        work->previous=frame;
        struct timespec gap={0,SD_NET_MIN_LAUNCH_NS};
        pthread_mutex_lock(&g_proc.lock);
        if (work->generation==g_proc.generation)
            pthread_cond_timedwait_relative_np(&net_cancel,&g_proc.lock,&gap);
        pthread_mutex_unlock(&g_proc.lock);
        frame=read_nettop(work->generation);
    }
    SDNetRankings rankings = build_rankings(work->previous, frame);
    free_frame(work->previous);
    pthread_mutex_lock(&g_proc.lock);
    int publish=work->generation == g_proc.generation;
    if (publish) {
        g_proc.rankings = rankings;
        g_proc.previous = frame;
        frame = NULL;
    }
    int retry=!publish && g_proc.reopen;
    g_proc.running=retry;
    if (retry) {
        g_proc.reopen=0;
        g_proc.last_launch_ns=clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        *work=(SDNetWork){.generation=g_proc.generation};
    }
    pthread_mutex_unlock(&g_proc.lock);
    free_frame(frame);
    if (publish) sd_telemetry_ready(SD_NETWORK_READY);
    return retry;
}

static void *net_worker(void *arg) {
    while (net_sample(arg)) {}
    free(arg);
    return NULL;
}

static SDNetRankings poll_proc_rankings(uint64_t now) {
    pthread_mutex_lock(&g_proc.lock);
    SDNetRankings result = g_proc.rankings;
    if (result.sampled_ns && (now < result.sampled_ns || now - result.sampled_ns > SD_NET_MAX_GAP_NS))
        result = (SDNetRankings){.status = SD_NET_WARMING};
    if (g_proc.running && !g_proc.last_launch_ns) g_proc.reopen=1;
    if (!g_proc.running && (!g_proc.last_launch_ns || now < g_proc.last_launch_ns ||
                            now - g_proc.last_launch_ns >= SD_NET_MIN_LAUNCH_NS)) {
        SDNetWork *work = calloc(1, sizeof(*work));
        if (work) {
            work->previous = g_proc.previous;
            work->generation = g_proc.generation;
            pthread_attr_t attr;
            int attr_rc = pthread_attr_init(&attr);
            int err = attr_rc;
            if (!err) err = pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
            pthread_t thread;
            if (!err) err = pthread_create(&thread, &attr, net_worker, work);
            if (!attr_rc) pthread_attr_destroy(&attr);
            if (!err) {
                g_proc.running = 1;
                g_proc.last_launch_ns = now;
                g_proc.previous = NULL;
            } else {
                free(work);
                g_proc.rankings = result = (SDNetRankings){.status = SD_NET_UNAVAILABLE};
            }
        } else g_proc.rankings = result = (SDNetRankings){.status = SD_NET_UNAVAILABLE};
    }
    pthread_mutex_unlock(&g_proc.lock);
    return result;
}

void sd_network_deactivate(void) {
    pthread_mutex_lock(&g_proc.lock);
    ++g_proc.generation;
    g_proc.reopen=0;
    pthread_cond_signal(&net_cancel);
    if (g_proc.child > 0) (void)kill(g_proc.child, SIGKILL);
    SDNetFrame *previous = g_proc.previous;
    g_proc.previous = NULL;
    g_proc.rankings = (SDNetRankings){.status = SD_NET_WARMING};
    g_proc.last_launch_ns = 0;
    pthread_mutex_unlock(&g_proc.lock);
    free_frame(previous);
    // Drop physical baseline as well: reopen starts a new rate interval.
    sd_rate_clear(&g_net_history);
    network_base[0]=0;
}

// Only app exit may wait; the normal hidden/disabled path is nonblocking.
void sd_network_shutdown(void) {
    sd_network_deactivate();
    uint64_t started = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (;;) {
        pthread_mutex_lock(&g_proc.lock);
        int running = g_proc.running;
        pthread_mutex_unlock(&g_proc.lock);
        if (!running || clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - started >= SD_NET_TIMEOUT_NS)
            return;
        struct timespec delay = {0, 10000000};
        nanosleep(&delay, NULL);
    }
}

static int append_row(char *out, size_t cap, size_t *pos, const char *fmt, ...) __attribute__((format(printf,4,5)));
static int append_row(char *out, size_t cap, size_t *pos, const char *fmt, ...) {
    if (*pos >= cap) return 0;
    va_list ap; va_start(ap, fmt);
    int n = vsnprintf(out + *pos, cap - *pos, fmt, ap);
    va_end(ap);
    if (n < 0 || (size_t)n >= cap - *pos) { out[*pos] = 0; return 0; }
    *pos += (size_t)n;
    return 1;
}

static void render_rankings(const SDNetRankings *r, uint64_t now, char *out, size_t cap, size_t *pos) {
    if (!append_row(out, cap, pos, "info\tProcess / app traffic (TCP/UDP; includes loopback)\n")) return;
    if (!append_row(out, cap, pos, "info\tVPN/proxy traffic may overlap; not additive to interface totals\n")) return;
    if (r->status != SD_NET_READY) {
        append_row(out, cap, pos, "info\t%s\n", r->status == SD_NET_WARMING ?
                   "Warming up process traffic..." : "Process traffic unavailable");
        return;
    }
    double age = now >= r->sampled_ns ? (double)(now - r->sampled_ns) / 1e9 : 0;
    if (!append_row(out, cap, pos, "info\tSample %.1fs · %zu/%zu processes matched · %.1fs ago\n",
                    (double)r->elapsed_ns / 1e9, r->matched, r->reported, age)) return;
    if (!r->rx_count && !r->tx_count) {
        append_row(out, cap, pos, "info\tNo sampled process traffic\n");
        return;
    }
    if (!append_row(out, cap, pos, "info\tTop process / app download\n")) return;
    if (!r->rx_count) append_row(out, cap, pos, "info\tNo sampled download\n");
    for (size_t i = 0; i < r->rx_count; i++) {
        char rate[32];
        format_rate(r->rx[i].rx_bps, rate, sizeof(rate));
        if (!append_row(out, cap, pos, "pillbar\t%s\t%s\t%.1f\tgpu\t%d\n",
                        r->rx[i].name, rate, r->rx[i].rx_bps * 100.0 / r->rx[0].rx_bps, r->rx[i].pid)) return;
    }
    if (!append_row(out, cap, pos, "info\tTop process / app upload\n")) return;
    if (!r->tx_count) append_row(out, cap, pos, "info\tNo sampled upload\n");
    for (size_t i = 0; i < r->tx_count; i++) {
        char rate[32];
        format_rate(r->tx[i].tx_bps, rate, sizeof(rate));
        if (!append_row(out, cap, pos, "pillbar\t%s\t%s\t%.1f\tcpu\t%d\n",
                        r->tx[i].name, rate, r->tx[i].tx_bps * 100.0 / r->tx[0].tx_bps, r->tx[i].pid)) return;
    }
}

int32_t sd_network_snapshot(uint8_t *out, size_t cap) {
    if (!out || cap == 0) return 0;
    struct ifaddrs *list = NULL;
    if (getifaddrs(&list) != 0 || !list) {
        sd_network_deactivate();
        size_t pos = 0;
        out[0] = 0;
        append_row((char *)out, cap, &pos, "info\tNetwork interfaces unavailable\n");
        render_rankings(&((SDNetRankings){.status = SD_NET_UNAVAILABLE}), 0, (char *)out, cap, &pos);
        return (int32_t)pos;
    }
    char route[32]="—";
    int online=default_route(route,sizeof(route));
    size_t link_len=0;
    void *links=link_table(&link_len);
    SDCounterPair counters[SD_RATE_COUNTER_LIMIT];
    size_t count = 0;
    int counters_complete=1;
    char primary_ip[64] = "n/a";
    char primary_iface[32] = "n/a";
    for (struct ifaddrs *ifa = list; ifa; ifa = ifa->ifa_next) {
        if (!ifa->ifa_name || !ifa->ifa_addr) continue;
        if (ifa->ifa_addr->sa_family == AF_INET && !(ifa->ifa_flags & IFF_LOOPBACK) &&
            (ifa->ifa_flags & IFF_UP) && !sd_net_tunnel(ifa->ifa_name) &&
            (!strcmp(primary_ip, "n/a") || !strcmp(ifa->ifa_name,route))) {
            struct sockaddr_in *sin = (struct sockaddr_in *)ifa->ifa_addr;
            inet_ntop(AF_INET, &sin->sin_addr, primary_ip, sizeof(primary_ip));
            strncpy(primary_iface, ifa->ifa_name, sizeof(primary_iface) - 1);
        }
        if (ifa->ifa_addr->sa_family != AF_LINK) continue;
        if ((ifa->ifa_flags & IFF_LOOPBACK) || sd_net_tunnel(ifa->ifa_name)) continue;
        unsigned index=((struct sockaddr_dl *)ifa->ifa_addr)->sdl_index;
        SDNetIfaceBytes it={0};
        if (!index || count>=SD_RATE_COUNTER_LIMIT || !sd_net_link_bytes(links,link_len,index,&it)) {
            counters_complete=0;
            continue;
        }
        uint32_t name_hash=UINT32_C(2166136261);
        for (const unsigned char *p=(const unsigned char *)ifa->ifa_name;*p;p++) name_hash=(name_hash^*p)*UINT32_C(16777619);
        counters[count++]=(SDCounterPair){((uint64_t)index<<32)|name_hash,it.rx_bytes,it.tx_bytes};
    }
    freeifaddrs(list);
    free(links);

    uint64_t now_ns=clock_gettime_nsec_np(CLOCK_UPTIME_RAW), rx_bytes=0, tx_bytes=0;
    double epoch=sd_history_epoch_now();
    int counters_valid=counters_complete && sd_counter_totals(counters,count,&rx_bytes,&tx_bytes);
    double rx_bps=0,tx_bps=0;
    int rate_valid=sd_rate_observe(&g_net_history,counters,counters_valid?count:0,now_ns,epoch,&rx_bps,&tx_bps);
    char rx_spark[SD_RATE_HISTORY_LEN*32+1],tx_spark[SD_RATE_HISTORY_LEN*32+1];
    char rx_times[SD_RATE_HISTORY_LEN*32+1],tx_times[SD_RATE_HISTORY_LEN*32+1];
    sd_history_format(&g_net_history.first,SD_RATE_HISTORY_LEN,3,rx_spark,sizeof rx_spark,rx_times,sizeof rx_times);
    sd_history_format(&g_net_history.second,SD_RATE_HISTORY_LEN,3,tx_spark,sizeof tx_spark,tx_times,sizeof tx_times);
    char rx_rate[32], tx_rate[32];
    if (rate_valid) {
        format_rate(rx_bps, rx_rate, sizeof(rx_rate));
        format_rate(tx_bps, tx_rate, sizeof(tx_rate));
    } else {
        strlcpy(rx_rate,"—",sizeof rx_rate);
        strlcpy(tx_rate,"—",sizeof tx_rate);
    }
    double rx_gb = (double)rx_bytes / (1024.0 * 1024.0 * 1024.0);
    double tx_gb = (double)tx_bytes / (1024.0 * 1024.0 * 1024.0);

    char base[sizeof network_base];
    int n = snprintf(base, sizeof(base),
        "kvbadge\tConnection\t%s\t%s\t%s\n"
        "tiles\tLocal IP\t%s\tnetwork\tDefault route\t%s\t%s\tInterface\t%s\tcable.connector\n"
        "spark\tDownload speed (%s)\t%s\tgpu\tB/s\t%s\n"
        "spark\tUpload speed (%s)\t%s\tcpu\tB/s\t%s\n"
        "kv\tUpload speed\t%s\n"
        "info\tNon-tunnel interface totals (exclude loopback/tunnels)\n"
        "kv\tDownload (total)\t%.2f GB\n"
        "kv\tUpload (total)\t%.2f GB\n",
        online ? "Reachable" : "No route",
        online ? "Online" : "Offline",
        online ? "green" : "red",
        primary_ip,
        route, sd_net_tunnel(route) ? "lock.shield" : "arrow.triangle.branch",
        primary_iface,
        rx_rate,rx_spark,rx_times,
        tx_rate,tx_spark,tx_times,
        tx_rate,
        rx_gb, tx_gb);
    if (!counters_valid) {
        char *tail=strstr(base,"info\tNon-tunnel");
        if (tail) strlcpy(tail,"info\tInterface counters unavailable\n",sizeof base-(tail-base));
    }
    size_t pos = 0;
    out[0] = 0;
    if (n > 0 && n < (int)sizeof(base)) {
        strlcpy(network_base,base,sizeof network_base);
        char *next = base;
        char *line;
        while ((line = strsep(&next, "\n")) && *line)
            if (!append_row((char *)out, cap, &pos, "%s\n", line)) break;
    }
    SDNetRankings rankings = cap - pos > 192 ? poll_proc_rankings(now_ns) :
        (SDNetRankings){.status = SD_NET_WARMING};
    render_rankings(&rankings, now_ns, (char *)out, cap, &pos);
    return (int32_t)pos;
}

// Completion must not reset the speed baseline or launch another nettop.
int32_t sd_network_latest(uint8_t *out, size_t cap) {
    if (!out || !cap || !network_base[0]) return 0;
    size_t pos=0;
    if (!append_row((char *)out,cap,&pos,"%s",network_base)) return 0;
    pthread_mutex_lock(&g_proc.lock);
    SDNetRankings rankings=g_proc.rankings;
    pthread_mutex_unlock(&g_proc.lock);
    render_rankings(&rankings,clock_gettime_nsec_np(CLOCK_UPTIME_RAW),(char *)out,cap,&pos);
    return (int32_t)pos;
}
