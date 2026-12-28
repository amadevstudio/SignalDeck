#include "job.h"
#include "../log.h"
#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

// Job state lives on the UI thread; detached exact-child waits run off-thread.
// No shell; all OS operations run in child processes.
// Nonblocking pipes, WNOHANG and optional GCD read-sources ensure a stuck driver
// cannot freeze the UI while healthy replies wake the host in <1ms.
enum { SLOT_COUNT=70, WATCH_SLOT=69, CAP=65536, INITIAL_BUF=512, WARM_DDC_MAX=8 };

typedef struct {
    _Atomic(pid_t) pid; // process ownership protected by warm_exit_lock
    dispatch_source_t exit_source; // same lock; per-child EXIT notification
    _Atomic(uint64_t) generation; // per-child, including deferred descriptor cleanup
    int in_fd;
    int out_fd;
    char path[4096];
    uint64_t display_id;
    bool busy;
} WarmWorker;

typedef struct {
    pid_t pid;
    int fd;
    uint64_t started_ms;
    uint64_t deadline;
    char *data;
    size_t len;
    size_t cap;
    bool cancelled;
    bool reaped;
    bool persistent;
    bool watch;
    bool ready_reported;
    bool ready_pending;
    bool exited_ok;
    WarmWorker *warm;
    bool warm_header_done;
    int warm_rc;
    size_t warm_expected;
    char hdr[64];
    size_t hdr_len;
    char op[24];
    uint64_t target_id;
    int32_t target_value;
    dispatch_source_t wake_source;
} Job;

static Job jobs[SLOT_COUNT];
static WarmWorker warm_audio = { .in_fd = -1, .out_fd = -1 };
static WarmWorker warm_display = { .in_fd = -1, .out_fd = -1 };
static WarmWorker warm_ddc[WARM_DDC_MAX];
static bool warm_ddc_inited = false;
static pthread_mutex_t warm_exit_lock = PTHREAD_MUTEX_INITIALIZER;
static void (*wake_cb)(void) = NULL;

static void init_warm_ddc(void) {
    if (warm_ddc_inited) return;
    warm_ddc_inited = true;
    for (int i = 0; i < WARM_DDC_MAX; i++) {
        warm_ddc[i].in_fd = -1;
        warm_ddc[i].out_fd = -1;
    }
}

static WarmWorker *ddc_worker_for(uint64_t id) {
    init_warm_ddc();
    WarmWorker *free_slot = NULL;
    for (int i = 0; i < WARM_DDC_MAX; i++) {
        if (warm_ddc[i].display_id == id && warm_ddc[i].pid > 0) return &warm_ddc[i];
        if (!free_slot && warm_ddc[i].pid <= 0 && !warm_ddc[i].busy) free_slot = &warm_ddc[i];
    }
    return free_slot;
}

void sd_job_set_wake(void (*cb)(void)) { wake_cb = cb; }

static uint64_t now_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint64_t)t.tv_sec*1000u+(uint64_t)t.tv_nsec/1000000u;
}
uint64_t sd_job_time(void) { return now_ms(); }

static void disarm_wake(Job *j) {
    if (j->wake_source) {
        dispatch_source_cancel(j->wake_source);
        j->wake_source = NULL;
    }
}
static void arm_wake(Job *j) {
    if (!wake_cb || j->wake_source || j->fd < 0) return;
    int watch_fd = dup(j->fd);
    if (watch_fd < 0) return;
    if (fcntl(watch_fd, F_SETFD, FD_CLOEXEC) < 0) { close(watch_fd); return; }
    dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)watch_fd, 0, dispatch_get_main_queue());
    if (!src) { close(watch_fd); return; }
    dispatch_source_set_cancel_handler(src, ^{ close(watch_fd); });
    dispatch_source_set_event_handler(src, ^{
        if (j->wake_source == src) j->wake_source = NULL;
        dispatch_source_cancel(src);
        if (wake_cb) wake_cb();
    });
    j->wake_source = src;
    dispatch_resume(src);
}

// EINTR never means that a child was reaped. The owner must retain the PID
// until waitpid succeeds, ECHILD confirms it is gone, or ownership transfers.
static pid_t wait_exact(pid_t pid, int *status, int options) {
    pid_t result;
    do { result = waitpid(pid, status, options); } while (result < 0 && errno == EINTR);
    return result;
}

// The child is owned exclusively by the caller until this transfer. Never
// access a job/worker slot from the block: it may already hold a new child.
// Waiting off-thread keeps a slow exit (including a stuck driver) off the UI,
// and no polling or additional wakeups are needed. A concurrent queue means
// one slow child cannot prevent already-exited siblings from being reaped.
static void detach_reap(pid_t pid) {
    if (pid <= 0) return;
    if (wait_exact(pid, NULL, WNOHANG) != 0) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        (void)wait_exact(pid, NULL, 0);
    });
}

static void clear_warm(WarmWorker *w) {
    if (w->in_fd >= 0) { close(w->in_fd); w->in_fd = -1; }
    if (w->out_fd >= 0) { close(w->out_fd); w->out_fd = -1; }
    w->path[0] = 0;
    w->display_id = 0;
    w->busy = false;
}

// Called with warm_exit_lock held. A cancelled source may still have a
// queued callback, which must check source identity and PID under this lock.
static void cancel_warm_exit(WarmWorker *w) {
    dispatch_source_t src = w->exit_source;
    w->exit_source = NULL;
    if (src) {
        dispatch_source_cancel(src);
        dispatch_release(src);
    }
}

static void kill_warm(WarmWorker *w) {
    if (!w) return;
    pthread_mutex_lock(&warm_exit_lock);
    pid_t pid = w->pid;
    cancel_warm_exit(w);
    // Transfer ownership only if this exact child is still live.
    if (pid > 0 && wait_exact(pid, NULL, WNOHANG) == 0) {
        kill(-pid, SIGKILL);
        detach_reap(pid);
    }
    w->pid = 0;
    pthread_mutex_unlock(&warm_exit_lock);
    clear_warm(w);
}

// Warm helpers auto-exit after 4–6 s idle. Observe exit independently of
// the UI/event loop so their zombies cannot remain until the next request.
// The worker's pipe stays readable when a busy helper exits after replying.
static bool arm_warm_exit(WarmWorker *w, pid_t pid) {
    uint64_t generation = ++w->generation;
    dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC,
        (uintptr_t)pid, DISPATCH_PROC_EXIT, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    if (!src) return false;
    dispatch_source_set_event_handler(src, ^{
        pthread_mutex_lock(&warm_exit_lock);
        bool owns = w->exit_source == src && w->pid == pid && w->generation == generation;
        if (owns) {
            // Callback is now the sole waiter. The UI can immediately reuse
            // the slot but may never signal/wait on this PID again.
            w->pid = 0;
            cancel_warm_exit(w);
        }
        pthread_mutex_unlock(&warm_exit_lock);
        if (!owns) return;
        (void)wait_exact(pid, NULL, 0);
        // Only the UI closes descriptors, and only if this slot still holds
        // the dead child and has no pending frame to drain.
        dispatch_async(dispatch_get_main_queue(), ^{
            if (w->generation == generation && w->pid == 0 && !w->busy)
                clear_warm(w);
        });
    });
    pthread_mutex_lock(&warm_exit_lock);
    w->exit_source = src;
    dispatch_resume(src);
    // Catch exits which occurred before the source was registered.
    if (wait_exact(pid, NULL, WNOHANG) != 0) {
        w->pid = 0;
        cancel_warm_exit(w);
    }
    pthread_mutex_unlock(&warm_exit_lock);
    return true;
}

static void release_warm_job(Job *j) {
    WarmWorker *w = j->warm;
    w->busy = false;
    j->warm = NULL;
    j->fd = -1;
    if (w->pid == 0) clear_warm(w);
}

static void terminate(Job *j) {
    disarm_wake(j);
    if (j->warm) {
        kill_warm(j->warm);
        j->warm = NULL;
        j->fd = -1;
        j->reaped = true;
    } else if (j->pid > 0 && !j->reaped) {
        bool xdr = j->persistent && !j->watch;
        kill(-j->pid, xdr ? SIGTERM : SIGKILL);
        j->ready_pending = false;
        if (xdr) j->deadline = now_ms() + 1200;
    }
    j->cancelled = true;
}

static void reset(Job *j) {
    disarm_wake(j);
    if (j->warm) {
        release_warm_job(j);
    } else if (j->fd >= 0) {
        close(j->fd);
    }
    free(j->data);
    memset(j, 0, sizeof *j);
    j->fd = -1;
}

static bool copy_arg(char *dst,size_t cap,const uint8_t *src,size_t n) {
    if (!n || n>=cap || memchr(src,0,n)) return false;
    memcpy(dst,src,n); dst[n]=0; return true;
}
static bool ensure_space(Job *j,size_t extra) {
    size_t need=j->len+extra+1;
    if (need>CAP) need=CAP;
    if (j->cap>=need) return true;
    size_t next=j->cap?j->cap:INITIAL_BUF;
    while (next<need) next=next*2>CAP?CAP:next*2;
    char *buf=realloc(j->data,next);
    if (!buf) return false;
    j->data=buf;
    j->cap=next;
    return true;
}

static size_t build_child_env(char *env[6], char home_buf[PATH_MAX + 8]) {
    size_t n = 0;
    env[n++] = "PATH=/usr/bin:/bin:/usr/sbin:/sbin";
    env[n++] = "LC_ALL=C";
    const char *sd_log = getenv("SD_LOG");
    const char *home = getenv("HOME");
    if (sd_log && !strcmp(sd_log, "1") && home && *home &&
        snprintf(home_buf, PATH_MAX + 8, "HOME=%s", home) < PATH_MAX + 8) {
        env[n++] = "SD_LOG=1";
        env[n++] = home_buf;
    }
    env[n] = NULL;
    return n;
}

static bool spawn_warm(WarmWorker *w, const char *executable, const char *parent, uint64_t ddc_id) {
    kill_warm(w);
    int in_p[2], out_p[2];
    if (pipe(in_p)) return false;
    if (pipe(out_p)) { close(in_p[0]); close(in_p[1]); return false; }
    int oflags = fcntl(out_p[0], F_GETFL);
    if (oflags < 0 || fcntl(out_p[0], F_SETFL, oflags | O_NONBLOCK) < 0 ||
        fcntl(in_p[0], F_SETFD, FD_CLOEXEC) < 0 || fcntl(in_p[1], F_SETFD, FD_CLOEXEC) < 0 ||
        fcntl(out_p[0], F_SETFD, FD_CLOEXEC) < 0 || fcntl(out_p[1], F_SETFD, FD_CLOEXEC) < 0 ||
        fcntl(in_p[1], F_SETNOSIGPIPE, 1) < 0) {
        close(in_p[0]); close(in_p[1]); close(out_p[0]); close(out_p[1]);
        return false;
    }
    posix_spawn_file_actions_t fa;
    posix_spawnattr_t attr;
    if (posix_spawn_file_actions_init(&fa)) {
        close(in_p[0]); close(in_p[1]); close(out_p[0]); close(out_p[1]);
        return false;
    }
    if (posix_spawnattr_init(&attr)) {
        posix_spawn_file_actions_destroy(&fa);
        close(in_p[0]); close(in_p[1]); close(out_p[0]); close(out_p[1]);
        return false;
    }
    int rc = posix_spawn_file_actions_adddup2(&fa, in_p[0], STDIN_FILENO);
    if (!rc) rc = posix_spawn_file_actions_adddup2(&fa, out_p[1], STDOUT_FILENO);
    if (!rc) rc = posix_spawn_file_actions_addopen(&fa, STDERR_FILENO, "/dev/null", O_WRONLY, 0);
    if (!rc) rc = posix_spawn_file_actions_addclose(&fa, in_p[0]);
    if (!rc) rc = posix_spawn_file_actions_addclose(&fa, in_p[1]);
    if (!rc) rc = posix_spawn_file_actions_addclose(&fa, out_p[0]);
    if (!rc) rc = posix_spawn_file_actions_addclose(&fa, out_p[1]);
    if (!rc) rc = posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETPGROUP);
    if (!rc) rc = posix_spawnattr_setpgroup(&attr, 0);
    char idbuf[32];
    snprintf(idbuf, sizeof idbuf, "%llu", (unsigned long long)ddc_id);
    char *args_std[] = { (char *)executable, "serve", (char *)parent, NULL };
    char *args_ddc[] = { (char *)executable, "serve-ddc", idbuf, (char *)parent, NULL };
    char home_buf[PATH_MAX + 8];
    char *env[6];
    build_child_env(env, home_buf);
    pid_t pid = 0;
    if (!rc) rc = posix_spawn(&pid, executable, &fa, &attr, ddc_id ? args_ddc : args_std, env);
    posix_spawnattr_destroy(&attr);
    posix_spawn_file_actions_destroy(&fa);
    close(in_p[0]);
    close(out_p[1]);
    if (rc) { close(in_p[1]); close(out_p[0]); return false; }
    w->pid = pid;
    w->in_fd = in_p[1];
    w->out_fd = out_p[0];
    w->display_id = ddc_id;
    snprintf(w->path, sizeof w->path, "%s", executable);
    w->busy = false;
    if (!arm_warm_exit(w, pid)) { kill_warm(w); return false; }
    return true;
}

static bool try_start_warm(Job *j, WarmWorker *w, const char *executable, const char *parent, uint64_t ddc_id, const char *line) {
    if (!w || w->busy) return false;
    size_t len = strlen(line);
    for (int attempt = 0; attempt < 2; attempt++) {
        if (w->pid > 0) {
            if (strcmp(w->path, executable) != 0 || w->display_id != ddc_id) {
                // A different adapter must replace, not abandon, the old one.
                kill_warm(w);
            }
        }
        if (w->pid <= 0 && !spawn_warm(w, executable, parent, ddc_id)) return false;
        // The EXIT callback may clear the worker PID immediately after the
        // write, but a successful write still produces an outstanding job
        // that must consume the final frame (or EOF).
        pid_t request_pid = w->pid;
        if (request_pid <= 0) continue;
        ssize_t written = write(w->in_fd, line, len);
        if (written == (ssize_t)len) {
            w->busy = true;
            free(j->data);
            memset(j, 0, sizeof *j);
            j->pid = request_pid;
            j->fd = w->out_fd;
            j->deadline = now_ms() + 6000;
            j->warm = w;
            arm_wake(j);
            return true;
        }
        kill_warm(w);
    }
    return false;
}

static const char *base_name(const char *path) {
    const char *slash = strrchr(path, '/');
    return slash ? slash + 1 : path;
}

int32_t sd_job_start(uint32_t slot,const uint8_t *path,size_t pn,
                     const uint8_t *op,size_t on,uint64_t id,int32_t value) {
    if (slot>=SLOT_COUNT || jobs[slot].pid>0) return -1;
    char executable[4096], action[24], ids[32], values[16];
    if (!copy_arg(executable,sizeof executable,path,pn) || executable[0]!='/' ||
        !copy_arg(action,sizeof action,op,on)) return -1;
    bool is_set=!strcmp(action,"set"), select=!strcmp(action,"select");
    bool apps=!strcmp(action,"apps"), mix=!strcmp(action,"app-set"), stop=!strcmp(action,"mixer-stop");
    bool xlist=!strcmp(action,"xdr-list"), xrun=!strcmp(action,"xdr-run");
    bool probe=!strcmp(action,"_probe"), direct=!strcmp(action,"_drag");
    bool probe_native=!strcmp(action,"_probe-native"), direct_native=!strcmp(action,"_drag-native");
    bool watch=!strcmp(action,"watch");
    bool valid = (slot>=5 && slot<WATCH_SLOT && (direct || probe || direct_native || probe_native)) ||
        (slot==0 && (!strcmp(action,"list") || !strcmp(action,"list-native") || is_set)) ||
        (slot==1 && (!strcmp(action,"list") || is_set || select)) ||
        (slot==2 && (apps || mix || stop)) ||
        (slot==3 && xlist) || (slot==4 && xrun) || (slot==WATCH_SLOT && watch);
    if (!valid) return -1;
    if ((probe || direct || probe_native || direct_native || is_set || select || mix || xrun) && (id==0 || id>UINT32_MAX)) return -1;
    if ((direct || direct_native || is_set || mix) && (value<0 || value>100)) return -1;
    if (xrun && (value<1 || value>60)) return -1;
    snprintf(ids,sizeof ids,"%llu",(unsigned long long)id);
    snprintf(values,sizeof values,"%d",value);
    char parent[32];
    snprintf(parent,sizeof parent,"%d",getpid());

    const char *leaf = base_name(executable);
    if (!strcmp(leaf, "sd-audio") && (slot == 1 || slot == 2)) {
        char line[128];
        int n = 0;
        if (!strcmp(action, "list")) n = snprintf(line, sizeof line, "list\n");
        else if (is_set) n = snprintf(line, sizeof line, "set %s %s\n", ids, values);
        else if (select) n = snprintf(line, sizeof line, "select %s\n", ids);
        else if (apps) n = snprintf(line, sizeof line, "apps %s\n", parent);
        else if (mix) n = snprintf(line, sizeof line, "app-set %s %s %s\n", parent, ids, values);
        else if (stop) n = snprintf(line, sizeof line, "mixer-stop %s\n", parent);
        if (n > 0 && (size_t)n < sizeof line && try_start_warm(&jobs[slot], &warm_audio, executable, parent, 0, line)) {
            Job *j = &jobs[slot]; j->started_ms = now_ms(); snprintf(j->op, sizeof j->op, "%s", action); j->target_id = id; j->target_value = value;
            sd_logf("job", "start warm slot=%u op=%s id=%llu val=%d", slot, action, (unsigned long long)id, value);
            return 0;
        }
    } else if (!strcmp(leaf, "sd-displays") && slot >= 5 && slot < WATCH_SLOT && (direct_native || probe_native)) {
        char line[128];
        int n = probe_native ? snprintf(line, sizeof line, "_probe-native %s\n", ids)
                             : snprintf(line, sizeof line, "_drag-native %s %s\n", ids, values);
        if (n > 0 && (size_t)n < sizeof line && try_start_warm(&jobs[slot], &warm_display, executable, parent, 0, line)) {
            Job *j = &jobs[slot]; j->started_ms = now_ms(); snprintf(j->op, sizeof j->op, "%s", action); j->target_id = id; j->target_value = value;
            sd_logf("job", "start warm slot=%u op=%s id=%llu val=%d", slot, action, (unsigned long long)id, value);
            return 0;
        }
    } else if (!strcmp(leaf, "sd-displays") && slot >= 5 && slot < WATCH_SLOT && (direct || probe)) {
        char line[128];
        int n = probe ? snprintf(line, sizeof line, "_probe %s\n", ids)
                      : snprintf(line, sizeof line, "_drag %s %s\n", ids, values);
        WarmWorker *dw = ddc_worker_for(id);
        if (n > 0 && (size_t)n < sizeof line && try_start_warm(&jobs[slot], dw, executable, parent, id, line)) {
            Job *j = &jobs[slot]; j->started_ms = now_ms(); snprintf(j->op, sizeof j->op, "%s", action); j->target_id = id; j->target_value = value;
            sd_logf("job", "start warm-ddc slot=%u op=%s id=%llu val=%d", slot, action, (unsigned long long)id, value);
            return 0;
        }
    }

    char *args[]={executable,action,NULL,NULL,NULL,NULL};
    if (probe || direct || probe_native || direct_native || is_set || select) args[2]=ids;
    if (direct || direct_native || is_set) args[3]=values;
    if (apps || stop || watch) args[2]=parent;
    if (mix) { args[2]=parent; args[3]=ids; args[4]=values; }
    if (xrun) { args[2]=ids; args[3]=values; args[4]=parent; }
    int p[2];
    if (pipe(p)) return -1;
    int flags=fcntl(p[0],F_GETFL);
    if (flags<0 || fcntl(p[0],F_SETFL,flags|O_NONBLOCK)<0 ||
        fcntl(p[0],F_SETFD,FD_CLOEXEC)<0 || fcntl(p[1],F_SETFD,FD_CLOEXEC)<0) {
        close(p[0]);close(p[1]);return -1;
    }
    posix_spawn_file_actions_t fa;
    posix_spawnattr_t attr;
    if(posix_spawn_file_actions_init(&fa)){close(p[0]);close(p[1]);return -1;}
    if(posix_spawnattr_init(&attr)){posix_spawn_file_actions_destroy(&fa);close(p[0]);close(p[1]);return -1;}
    int rc=posix_spawn_file_actions_adddup2(&fa,p[1],STDOUT_FILENO);
    if(!rc)rc=posix_spawn_file_actions_adddup2(&fa,p[1],STDERR_FILENO);
    if(!rc)rc=posix_spawn_file_actions_addclose(&fa,p[0]);
    if(!rc)rc=posix_spawn_file_actions_addclose(&fa,p[1]);
    if(!rc)rc=posix_spawn_file_actions_addopen(&fa,STDIN_FILENO,"/dev/null",O_RDONLY,0);
    if(!rc)rc=posix_spawnattr_setflags(&attr,POSIX_SPAWN_SETPGROUP);
    if(!rc)rc=posix_spawnattr_setpgroup(&attr,0);
    pid_t pid=0;
    // Do not pass credentials or the user's environment to a hardware adapter.
    char home_buf[PATH_MAX + 8];
    char *env[5];
    build_child_env(env, home_buf);
    if(!rc)rc=posix_spawn(&pid,executable,&fa,&attr,args,env);
    posix_spawnattr_destroy(&attr);
    posix_spawn_file_actions_destroy(&fa);
    close(p[1]);
    if(rc){close(p[0]);return -1;}
    Job *j=&jobs[slot];
    free(j->data);
    memset(j,0,sizeof *j); j->pid=pid;j->fd=p[0];j->started_ms=now_ms();j->deadline=j->started_ms+6000; j->persistent=xrun||watch; j->watch=watch;
    snprintf(j->op, sizeof j->op, "%s", action); j->target_id = id; j->target_value = value;
    sd_logf("job", "start spawn slot=%u op=%s id=%llu val=%d pid=%d", slot, action, (unsigned long long)id, value, (int)pid);
    arm_wake(j);
    return 0;
}

static const char *finished_result(const Job *j,int32_t *status) {
    if (j->cancelled) { *status=-1; return "Operation timed out or was cancelled"; }
    if (!j->exited_ok) {
        *status=-1;
        return j->len && j->data ? j->data : "Hardware adapter failed";
    }
    *status=1;
    return j->data ? j->data : "";
}

static int32_t advance_warm(Job *j) {
    if (j->reaped) return 1;
    if (!j->cancelled && now_ms() >= j->deadline) {
        terminate(j);
        return 1;
    }
    for (int count = 0; count < 16; count++) {
        if (!j->warm_header_done) {
            char ch;
            ssize_t n = read(j->fd, &ch, 1);
            if (n > 0) {
                if (ch == '\n') {
                    j->hdr[j->hdr_len] = 0;
                    int rc = 1;
                    size_t expected = 0;
                    char extra = 0;
                    if (sscanf(j->hdr, "%d\t%zu%c", &rc, &expected, &extra) != 2 || expected >= CAP) {
                        kill_warm(j->warm);
                        j->warm = NULL; j->fd = -1; j->reaped = true; j->exited_ok = false;
                        return 1;
                    }
                    j->warm_header_done = true;
                    j->warm_rc = rc;
                    j->warm_expected = expected;
                    if (expected == 0) {
                        disarm_wake(j);
                        release_warm_job(j);
                        j->reaped = true;
                        j->exited_ok = (rc == 0);
                        return 1;
                    }
                } else if (j->hdr_len + 1 < sizeof(j->hdr)) {
                    j->hdr[j->hdr_len++] = ch;
                } else {
                    kill_warm(j->warm);
                    j->warm = NULL; j->fd = -1; j->reaped = true; j->exited_ok = false;
                    return 1;
                }
                continue;
            }
            if (n == 0) {
                kill_warm(j->warm);
                j->warm = NULL; j->fd = -1; j->reaped = true; j->exited_ok = false;
                return 1;
            }
            if (errno == EINTR) continue;
            break;
        } else {
            size_t rem = j->warm_expected - j->len;
            char chunk[4096];
            size_t want = rem < sizeof(chunk) ? rem : sizeof(chunk);
            ssize_t n = read(j->fd, chunk, want);
            if (n > 0) {
                if (!ensure_space(j, (size_t)n)) { terminate(j); return 1; }
                memcpy(j->data + j->len, chunk, (size_t)n);
                j->len += (size_t)n;
                j->data[j->len] = 0;
                if (j->len >= j->warm_expected) {
                    disarm_wake(j);
                    release_warm_job(j);
                    j->reaped = true;
                    j->exited_ok = (j->warm_rc == 0);
                    return 1;
                }
                continue;
            }
            if (n == 0) {
                kill_warm(j->warm);
                j->warm = NULL; j->fd = -1; j->reaped = true; j->exited_ok = false;
                return 1;
            }
            if (errno == EINTR) continue;
            break;
        }
    }
    arm_wake(j);
    return 0;
}

// Advance job I/O and process state without consuming the final result.
// Returns -2=idle, 0=running, 2=persistent ready pending, 1=reaped and ready to consume.
static int32_t advance_job(Job *j) {
    if(j->pid<=0)return -2;
    if(j->cancelled && j->persistent && !j->watch && !j->reaped && now_ms()>=j->deadline)
        kill(-j->pid,SIGKILL);
    if(j->ready_pending)return 2;
    if(j->warm)return advance_warm(j);
    if(!j->reaped){
        int st = 0;
        pid_t w=wait_exact(j->pid,&st,WNOHANG);
        if(w==j->pid){
            j->reaped=true;
            j->exited_ok = WIFEXITED(st) && WEXITSTATUS(st)==0;
        } else if(w<0 && errno!=EINTR){
            j->reaped=true;j->cancelled=true;
        }
    }
    if(!j->reaped && !j->cancelled && !j->ready_reported && now_ms()>=j->deadline)terminate(j);
    char chunk[1024];
    for(int count=0;count<16 && j->len<CAP-1;count++){
        size_t avail=CAP-1-j->len;
        size_t want=avail<sizeof chunk?avail:sizeof chunk;
        ssize_t n=read(j->fd,chunk,want);
        if(n>0){
            if(!ensure_space(j,(size_t)n)){terminate(j);break;}
            memcpy(j->data+j->len,chunk,(size_t)n);
            j->len+=(size_t)n;
            j->data[j->len]=0;
            continue;
        }
        if(n<0 && errno==EINTR)continue;
        break;
    }
    if(j->len==CAP-1 && !j->cancelled){if(!j->reaped)terminate(j);else j->cancelled=true;}
    if(!j->reaped) {
        if(j->watch && !j->cancelled && j->data) {
            if(!j->ready_reported && (!strncmp(j->data,"ready\n",6) || strstr(j->data,"\nready\n"))) {
                j->ready_reported=true;
            }
            if(!strncmp(j->data,"changed\n",8) || strstr(j->data,"\nchanged\n")) {
                j->ready_reported=true;
                j->ready_pending=true;
                j->len=0;
                j->data[0]=0;
                return 2;
            }
            if(j->ready_reported && j->len>0) { j->len=0; j->data[0]=0; }
        } else if(j->persistent && !j->ready_reported && !j->cancelled && j->data) {
            if(!strncmp(j->data,"ready\n",6) || strstr(j->data,"\nready\n")) {
                j->ready_reported=true;
                j->ready_pending=true;
                j->len=0;
                if(j->data)j->data[0]=0;
                return 2;
            }
        }
        if(j->ready_reported && j->len>CAP/2) { j->len=0; if(j->data)j->data[0]=0; }
        arm_wake(j);
        return 0;
    }
    disarm_wake(j);
    if(j->data)j->data[j->len]=0;
    return 1;
}

int32_t sd_job_step(uint32_t slot) {
    if(slot>=SLOT_COUNT)return -2;
    Job *j=&jobs[slot];
    int32_t state=advance_job(j);
    if(state<=0)return state;
    if(state==2)return (int32_t)(j->watch ? sizeof("changed") : sizeof("ready"));
    int32_t status=1;
    const char *result=finished_result(j,&status);
    return (int32_t)(strlen(result)+1);
}

int32_t sd_job_poll(uint32_t slot,uint8_t *out,size_t cap) {
    if(slot>=SLOT_COUNT || !out || !cap) return -2;
    out[0]=0;
    Job *j=&jobs[slot];
    int32_t state=advance_job(j);
    if(state<=0)return state;
    if(state==2){
        j->ready_pending=false;
        snprintf((char*)out,cap,"%s",j->watch?"changed":"ready");
        arm_wake(j);
        return 2;
    }
    int32_t status=1;
    const char *result=finished_result(j,&status);
    sd_logf("job", "done slot=%u op=%s id=%llu val=%d status=%d ms=%llu",
            slot, j->op, (unsigned long long)j->target_id, j->target_value, status,
            (unsigned long long)(now_ms() - j->started_ms));
    snprintf((char*)out,cap,"%s",result);
    reset(j);
    return status;
}

void sd_job_cancel(uint32_t slot){if(slot<SLOT_COUNT && jobs[slot].pid>0)terminate(&jobs[slot]);}
void sd_job_shutdown(void){
    for(uint32_t i=0;i<SLOT_COUNT;i++){
        Job *j=&jobs[i];if(j->pid<=0)continue;
        terminate(j);
        // Warm termination already transferred ownership. Only unreaped
        // standalone jobs reach the detached waiter; a consumed PID must
        // never be passed to another wait or signal.
        if(!j->reaped && !j->warm) detach_reap(j->pid);
        reset(j);
    }
    kill_warm(&warm_audio);
    kill_warm(&warm_display);
    if (warm_ddc_inited) {
        for (int i = 0; i < WARM_DDC_MAX; i++) kill_warm(&warm_ddc[i]);
    }
}
