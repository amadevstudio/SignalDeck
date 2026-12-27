#include "ports.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <signal.h>
#include <unistd.h>
#include <arpa/inet.h>
#include <libproc.h>
#include <sys/proc_info.h>

size_t sd_ports_collect(SDPortEntry *entries, size_t max_entries) {
    if (!entries || max_entries == 0) return 0;
    int pid_count = proc_listallpids(NULL, 0);
    if (pid_count <= 0) return 0;
    if (pid_count > 2048) pid_count = 2048;
    pid_t *pids = calloc((size_t)pid_count, sizeof(pid_t));
    if (!pids) return 0;
    int got = proc_listallpids(pids, pid_count * (int)sizeof(pid_t));
    if (got <= 0) { free(pids); return 0; }

    size_t found = 0;
    for (int i = 0; i < got && found < max_entries; i++) {
        pid_t pid = pids[i];
        if (pid <= 0) continue;
        int buf_sz = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
        if (buf_sz <= 0) continue;
        struct proc_fdinfo *fds = malloc((size_t)buf_sz);
        if (!fds) continue;
        int got_sz = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, fds, buf_sz);
        int num_fds = got_sz / (int)sizeof(struct proc_fdinfo);

        char name[64] = {0};
        char proj[128] = {0};
        int meta_loaded = 0;

        for (int j = 0; j < num_fds && found < max_entries; j++) {
            if (fds[j].proc_fdtype != PROX_FDTYPE_SOCKET) continue;
            struct socket_fdinfo si;
            int r = proc_pidfdinfo(pid, fds[j].proc_fd, PROC_PIDFDSOCKETINFO, &si, sizeof(si));
            if (r != (int)sizeof(si)) continue;
            if (si.psi.soi_kind != SOCKINFO_TCP) continue;
            if (si.psi.soi_proto.pri_tcp.tcpsi_state != TSI_S_LISTEN) continue;
            uint16_t port = (uint16_t)ntohs((uint16_t)si.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport);
            if (port == 0) continue;

            // Deduplicate (pid, port)
            int dup = 0;
            for (size_t k = 0; k < found; k++) {
                if (entries[k].pid == pid && entries[k].port == port) { dup = 1; break; }
            }
            if (dup) continue;

            if (!meta_loaded) {
                meta_loaded = 1;
                proc_name(pid, name, sizeof(name));
                struct proc_vnodepathinfo vpi;
                if (proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vpi, sizeof(vpi)) == (int)sizeof(vpi)) {
                    const char *cwd = vpi.pvi_cdir.vip_path;
                    const char *slash = strrchr(cwd, '/');
                    strncpy(proj, slash && slash[1] ? slash + 1 : cwd, sizeof(proj) - 1);
                }
            }
            SDPortEntry *e = &entries[found++];
            memset(e, 0, sizeof(*e));
            e->pid = pid;
            e->port = port;
            strncpy(e->process, name[0] ? name : "unknown", sizeof(e->process) - 1);
            strncpy(e->project, proj, sizeof(e->project) - 1);
        }
        free(fds);
    }
    free(pids);
    return found;
}

int32_t sd_ports_kill(int32_t pid, int confirmed) {
    if (!confirmed || pid <= 1 || pid == getpid() || pid == getppid()) return -1;
    SDPortEntry entries[128];
    size_t count = sd_ports_collect(entries, 128);
    for (size_t i = 0; i < count; ++i)
        if (entries[i].pid == pid) return kill((pid_t)pid, SIGTERM) == 0 ? 0 : -1;
    return -1;
}

int32_t sd_ports_snapshot(uint8_t *out, size_t cap) {
    if (!out || cap == 0) return 0;
    SDPortEntry entries[32];
    size_t n = sd_ports_collect(entries, 32);
    if (n == 0) return (int32_t)snprintf((char *)out, cap, "info\tNo listening TCP ports found\n");
    size_t pos = 0;
    for (size_t i = 0; i < n && pos < cap; i++) {
        int w = snprintf((char *)out + pos, cap - pos, "port\t%u\t%d\t%s\t%s\n",
                         entries[i].port, entries[i].pid, entries[i].process,
                         entries[i].project[0] ? entries[i].project : "");
        if (w < 0 || (size_t)w >= cap - pos) break;
        pos += (size_t)w;
    }
    return (int32_t)pos;
}
