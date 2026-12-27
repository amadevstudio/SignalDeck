#include "network.h"

#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <net/if_dl.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <dlfcn.h>

#include <SystemConfiguration/SystemConfiguration.h>

SDNetTotals sd_net_aggregate(const SDNetIfaceBytes *ifaces, size_t count) {
    SDNetTotals t = {0, 0, 0};
    for (size_t i = 0; i < count; i++) {
        if (ifaces[i].is_loopback) continue;
        if (ifaces[i].is_vpn_tunnel) {
            if (ifaces[i].rx_bytes > 0 || ifaces[i].tx_bytes > 0) t.vpn_active = 1;
            continue;
        }
        t.rx_bytes += ifaces[i].rx_bytes;
        t.tx_bytes += ifaces[i].tx_bytes;
    }
    return t;
}

int sd_net_has_nstat_api(void) {
    static int checked = 0;
    static int avail = 0;
    if (!checked) {
        checked = 1;
        void *h = dlopen("/System/Library/PrivateFrameworks/NetworkStatistics.framework/NetworkStatistics", RTLD_LAZY);
        if (h && dlsym(h, "NStatManagerCreate")) avail = 1;
    }
    return avail;
}

static int has_active_route(struct ifaddrs *list) {
    for (struct ifaddrs *ifa = list; ifa; ifa = ifa->ifa_next) {
        if (!ifa->ifa_addr) continue;
        if (ifa->ifa_flags & IFF_LOOPBACK) continue;
        if ((ifa->ifa_flags & IFF_UP) && (ifa->ifa_flags & IFF_RUNNING)) {
            if (ifa->ifa_addr->sa_family == AF_INET || ifa->ifa_addr->sa_family == AF_INET6) return 1;
        }
    }
    return 0;
}

#include <time.h>

static uint64_t g_prev_rx = 0, g_prev_tx = 0, g_prev_net_ns = 0;
static double g_rx_hist[24];
static size_t g_rx_hist_n = 0;

static void format_rate(double bps, char *out, size_t cap) {
    if (bps < 1024.0) snprintf(out, cap, "%.0f B/s", bps < 0 ? 0 : bps);
    else if (bps < 1024.0 * 1024.0) snprintf(out, cap, "%.1f KB/s", bps / 1024.0);
    else snprintf(out, cap, "%.2f MB/s", bps / (1024.0 * 1024.0));
}

int32_t sd_network_snapshot(uint8_t *out, size_t cap) {
    if (!out || cap == 0) return 0;
    struct ifaddrs *list = NULL;
    if (getifaddrs(&list) != 0 || !list) {
        return (int32_t)snprintf((char *)out, cap, "info\tNetwork interfaces unavailable\n");
    }
    int online = has_active_route(list);
    SDNetIfaceBytes items[64];
    size_t count = 0;
    char primary_ip[64] = "n/a";
    for (struct ifaddrs *ifa = list; ifa && count < 64; ifa = ifa->ifa_next) {
        if (!ifa->ifa_name || !ifa->ifa_addr) continue;
        if (ifa->ifa_addr->sa_family == AF_INET && !(ifa->ifa_flags & IFF_LOOPBACK) && strcmp(primary_ip, "n/a") == 0) {
            struct sockaddr_in *sin = (struct sockaddr_in *)ifa->ifa_addr;
            inet_ntop(AF_INET, &sin->sin_addr, primary_ip, sizeof(primary_ip));
        }
        if (ifa->ifa_addr->sa_family != AF_LINK || !ifa->ifa_data) continue;
        struct if_data *d = (struct if_data *)ifa->ifa_data;
        SDNetIfaceBytes *it = &items[count++];
        memset(it, 0, sizeof(*it));
        strncpy(it->name, ifa->ifa_name, sizeof(it->name) - 1);
        it->is_loopback = (ifa->ifa_flags & IFF_LOOPBACK) ? 1 : 0;
        it->is_vpn_tunnel = (strncmp(ifa->ifa_name, "utun", 4) == 0 || strncmp(ifa->ifa_name, "ipsec", 5) == 0) ? 1 : 0;
        it->rx_bytes = d->ifi_ibytes;
        it->tx_bytes = d->ifi_obytes;
    }
    freeifaddrs(list);

    SDNetTotals totals = sd_net_aggregate(items, count);
    uint64_t now_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    double rx_bps = 0.0, tx_bps = 0.0;
    if (g_prev_net_ns > 0 && now_ns > g_prev_net_ns && totals.rx_bytes >= g_prev_rx && totals.tx_bytes >= g_prev_tx) {
        double dt = (double)(now_ns - g_prev_net_ns) / 1e9;
        if (dt > 0.05) {
            rx_bps = (double)(totals.rx_bytes - g_prev_rx) / dt;
            tx_bps = (double)(totals.tx_bytes - g_prev_tx) / dt;
        }
    }
    g_prev_rx = totals.rx_bytes;
    g_prev_tx = totals.tx_bytes;
    g_prev_net_ns = now_ns;
    if (g_rx_hist_n < 24) g_rx_hist[g_rx_hist_n++] = rx_bps;
    else { memmove(g_rx_hist, g_rx_hist + 1, 23 * sizeof(double)); g_rx_hist[23] = rx_bps; }
    double max_hist = 1024.0;
    for (size_t i = 0; i < g_rx_hist_n; i++) if (g_rx_hist[i] > max_hist) max_hist = g_rx_hist[i];
    char spark[256];
    size_t spos = 0;
    spark[0] = '\0';
    for (size_t i = 0; i < g_rx_hist_n && spos + 12 < sizeof(spark); i++) {
        int pct = (int)((g_rx_hist[i] * 100.0) / max_hist);
        if (pct < 0) pct = 0;
        if (pct > 100) pct = 100;
        spos += (size_t)snprintf(spark + spos, sizeof(spark) - spos, "%s%d", i ? "," : "", pct);
    }
    char rx_rate[32], tx_rate[32];
    format_rate(rx_bps, rx_rate, sizeof(rx_rate));
    format_rate(tx_bps, tx_rate, sizeof(tx_rate));

    double rx_gb = (double)totals.rx_bytes / (1024.0 * 1024.0 * 1024.0);
    double tx_gb = (double)totals.tx_bytes / (1024.0 * 1024.0 * 1024.0);
    int nstat = sd_net_has_nstat_api();

    int n = snprintf((char *)out, cap,
        "kvbadge\tConnection\t%s\t%s\t%s\n"
        "tiles\tIP\t%s\tnetwork\tVPN\t%s\tlock.shield\tPer-app\t%s\tapp.badge\n"
        "spark\tDownload speed (%s)\t%s\tgpu\n"
        "kv\tDownload speed\t%s\n"
        "kv\tUpload speed\t%s\n"
        "kv\tDownload (total)\t%.2f GB\n"
        "kv\tUpload (total)\t%.2f GB\n"
        "info\tVPN traffic is counted once (no double-count)\n",
        online ? "Reachable" : "No route",
        online ? "Online" : "Offline",
        online ? "green" : "red",
        primary_ip,
        totals.vpn_active ? "Active" : "Off",
        nstat ? "Coming soon" : "Unavailable",
        rx_rate, spark,
        rx_rate, tx_rate,
        rx_gb, tx_gb);
    return n > 0 ? (int32_t)n : 0;
}
