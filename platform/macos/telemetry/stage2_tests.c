#include "network.h"
#include "disks.h"
#include "ports.h"

#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <netinet/in.h>
#include <arpa/inet.h>

static int find_port(pid_t pid, uint16_t port) {
    SDPortEntry entries[256];
    size_t n = sd_ports_collect(entries, 256);
    for (size_t i = 0; i < n; i++) {
        if (entries[i].pid == pid && entries[i].port == port) return 1;
    }
    return 0;
}

int main(void) {
    // 1. Network VPN utun* no-double-count test
    SDNetIfaceBytes ifaces[3] = {
        {"lo0", 0, 1, 50000, 50000},
        {"en0", 0, 0, 1200, 600},
        {"utun3", 1, 0, 1100, 550},
    };
    SDNetTotals totals = sd_net_aggregate(ifaces, 3);
    assert(totals.vpn_active == 1);
    assert(totals.rx_bytes == 1200);
    assert(totals.tx_bytes == 600);

    uint8_t buf[2048];
    int net_len = sd_network_snapshot(buf, sizeof(buf));
    assert(net_len > 0);
    assert(strstr((char *)buf, "no double-count") != NULL);
    assert(strstr((char *)buf, "kvbadge\tConnection\t") != NULL);
    assert(strstr((char *)buf, "Download speed") != NULL);
    assert(strstr((char *)buf, "Upload speed") != NULL);
    assert(strstr((char *)buf, "Per-app\tComing soon") != NULL);

    // 2. Disks SMART parser + live snapshot
    SDSmartInfo smart = sd_disk_parse_smart("percentage_used=5\ntemp_c=36\npower_on_hours=900\ntb_written=21\n");
    assert(smart.available == 1);
    assert(smart.health_pct == 95);
    assert(smart.temp_c == 36);
    assert(smart.power_on_hours == 900);
    assert(smart.tb_written == 21);
    SDSmartInfo bad = sd_disk_parse_smart("error=unsupported\n");
    assert(bad.available == 0);
    int disk_len = sd_disks_snapshot(buf, sizeof(buf));
    assert(disk_len > 0);
    assert(strstr((char *)buf, "Macintosh HD") != NULL);
    assert(strstr((char *)buf, "Purgeable") != NULL);

    // 3. Port Manager real integration test with temporary local TCP/HTTP listener
    int pfd[2];
    assert(pipe(pfd) == 0);
    pid_t child = fork();
    assert(child >= 0);
    if (child == 0) {
        close(pfd[0]);
        int s = socket(AF_INET, SOCK_STREAM, 0);
        struct sockaddr_in addr = {0};
        addr.sin_len = sizeof(addr);
        addr.sin_family = AF_INET;
        addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        addr.sin_port = 0;
        if (bind(s, (struct sockaddr *)&addr, sizeof(addr)) != 0) _exit(2);
        if (listen(s, 1) != 0) _exit(3);
        socklen_t alen = sizeof(addr);
        if (getsockname(s, (struct sockaddr *)&addr, &alen) != 0) _exit(4);
        uint16_t port = ntohs(addr.sin_port);
        (void)write(pfd[1], &port, sizeof(port));
        close(pfd[1]);
        sleep(10);
        _exit(0);
    }
    close(pfd[1]);
    uint16_t port = 0;
    assert(read(pfd[0], &port, sizeof(port)) == sizeof(port));
    close(pfd[0]);
    assert(port > 0);

    // Found via in-process libproc
    assert(find_port(child, port) == 1);
    // Unconfirmed kill MUST fail and keep port open
    assert(sd_ports_kill(child, 0) == -1);
    assert(find_port(child, port) == 1);
    // Confirmed kill MUST stop child and close port
    assert(sd_ports_kill(child, 1) == 0);
    int status = 0;
    waitpid(child, &status, 0);
    assert(find_port(child, port) == 0);

    printf("stage2_tests: ok (network no-double-count, disks SMART, ports live server :%u -> killed -> closed)\n", port);
    return 0;
}
