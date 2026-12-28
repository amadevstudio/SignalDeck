#include "metric_history.h"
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
#include <net/if.h>
#include <net/route.h>
void sd_telemetry_ready(int section) { (void)section; }

static int find_port(pid_t pid, uint16_t port) {
    SDPortEntry entries[256];
    size_t n = sd_ports_collect(entries, 256);
    for (size_t i = 0; i < n; i++) {
        if (entries[i].pid == pid && entries[i].port == port) return 1;
    }
    return 0;
}

int main(void) {
    struct if_msghdr2 msg={.ifm_type=RTM_IFINFO2,.ifm_msglen=sizeof(msg),.ifm_index=2};
    msg.ifm_data.ifi_ibytes=UINT64_C(4294967296)+8;
    msg.ifm_data.ifi_obytes=UINT64_C(8589934592)+9;
    SDNetIfaceBytes link={0};
    assert(sd_net_link_bytes(&msg,sizeof(msg),2,&link));
    assert(link.rx_bytes==4294967304ULL && link.tx_bytes==8589934601ULL);
    assert(!sd_net_link_bytes(&msg,sizeof(msg)-1,2,&link));
    assert(!sd_net_link_bytes(&msg,sizeof(msg),3,&link));
    msg.ifm_msglen=0;
    assert(!sd_net_link_bytes(&msg,sizeof(msg),2,&link));
    // 1. Network VPN utun* no-double-count test
    SDNetIfaceBytes ifaces[3] = {
        {"lo0", 0, 1, 50000, 50000},
        {"en0", 0, 0, 1200, 600},
        {"utun3", 1, 0, 1100, 550},
    };
    SDNetTotals totals = sd_net_aggregate(ifaces, 3);
    // A tunnel with historical bytes does not make the current en0 route a VPN.
    assert(!sd_net_tunnel("en0") && sd_net_tunnel("utun4") && sd_net_tunnel("ipsec0"));
    assert(totals.rx_bytes == 1200);
    assert(totals.tx_bytes == 600);

    // Strict suffix CSV parser; name is never retained or emitted.
    SDNetProcessSample pa, pb;
    assert(sd_net_parse_process_row("Name, with comma.42,100,200,", &pa));
    assert(pa.pid == 42 && pa.rx_bytes == 100 && pa.tx_bytes == 200);
    assert(sd_net_parse_process_row("\"App, quoted.42\",400,600,\r", &pb));
    assert(pb.pid == 42 && pb.rx_bytes == 400 && pb.tx_bytes == 600);
    assert(!sd_net_parse_process_row("App.42,100,200", &pb));
    assert(!sd_net_parse_process_row("App.4294967296,100,200,", &pb));
    assert(!sd_net_parse_process_row("App.42,18446744073709551616,0,", &pb));
    assert(!sd_net_parse_process_row("App.42,1.0,200,", &pb));
    assert(!sd_net_parse_process_row(",bytes_in,bytes_out,", &pb));
    double rx, tx;
    pa.start_sec = 10; pa.start_usec = 999; pa.uid = 501; pa.identity_valid = 1;
    pb = pa; pb.rx_bytes += 900; pb.tx_bytes += 300;
    assert(sd_net_process_delta(&pa, &pb, 3000000000ULL, &rx, &tx));
    assert(rx == 300 && tx == 100);
    assert(sd_net_process_delta(&pa, &pb, 60000000000ULL, &rx, &tx));
    assert(rx == 15 && tx == 5);
    assert(!sd_net_process_delta(&pa, &pb, 90000000001ULL, &rx, &tx));
    assert(!sd_net_process_delta(&pa, &pb, 1, &rx, &tx));
    pb.start_usec = 0;
    assert(!sd_net_process_delta(&pa, &pb, 3000000000ULL, &rx, &tx));
    pb = pa; pb.rx_bytes = 99;
    assert(!sd_net_process_delta(&pa, &pb, 3000000000ULL, &rx, &tx));
    pb = pa; pb.uid++;
    assert(!sd_net_process_delta(&pa, &pb, 3000000000ULL, &rx, &tx));
    pb = pa; pb.identity_valid = 0;
    assert(!sd_net_process_delta(&pa, &pb, 3000000000ULL, &rx, &tx));
    char appkey[256];
    assert(sd_net_bundle_key("/Applications/Main.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper", appkey, sizeof(appkey)));
    assert(strcmp(appkey, "/Applications/Main.app") == 0);
    assert(!sd_net_bundle_key("/usr/bin/curl", appkey, sizeof(appkey)));
    assert(!sd_net_bundle_key("/Applications/Main.app/Contents/MacOS/Main", appkey, 8));

    // Graph transport keeps actual B/s samples, including real zero, and
    // never emits a partial last number when a bounded buffer is exhausted.
    const double rates[] = {0, 512.4, 1024.7, 12003456.0};
    char csv[80];
    assert(sd_net_history_format(rates, 4, csv, sizeof csv));
    assert(!strcmp(csv, "0,512,1025,12003456"));
    assert(sd_net_history_format(rates, 0, csv, sizeof csv) && !csv[0]);
    assert(!sd_net_history_format(rates, 4, csv, 8) && !csv[0]);

    const double invalid[] ={0,NAN};
    assert(!sd_net_history_format(invalid,2,csv,sizeof csv) && !csv[0]);
    SDRateHistory hist={0};
    SDCounterPair counters[]={{1,100,200},{2,500,600}};
    double a,b;
    assert(!sd_rate_observe(&hist,counters,2,1000000000,1700000000.,&a,&b));
    assert(hist.first.count==0 && hist.second.count==0);
    counters[0].first+=10;
    assert(!sd_rate_observe(&hist,counters,2,1010000000,1700000000.01,&a,&b));
    counters[0].first+=190;
    counters[1].second+=100;
    assert(sd_rate_observe(&hist,counters,2,3000000000,1700000002.125,&a,&b));
    assert(a==100 && b==50 && hist.first.epochs[0]==1700000002.125);
    SDCounterPair swap=counters[0];counters[0]=counters[1];counters[1]=swap;
    assert(sd_rate_observe(&hist,counters,2,4000000000,1700000003.,&a,&b));
    assert(a==0 && b==0 && hist.first.count==2 && hist.second.count==2);
    counters[0].first=0; counters[1].first+=100000;
    assert(!sd_rate_observe(&hist,counters,2,5000000000,1700000004.,&a,&b));
    assert(hist.first.count==0 && hist.second.count==0);
    assert(!sd_rate_observe(&hist,counters,1,6000000000,1700000005.,&a,&b));
    assert(!sd_rate_observe(&hist,NULL,0,7000000000,1700000006.,&a,&b) && hist.count==0);
    assert(!sd_rate_observe(&hist,counters,2,8000000000,1700000007.,&a,&b));
    assert(!sd_rate_observe(&hist,counters,2,100000000000,1700000099.,&a,&b));
    assert(hist.first.count==0);
    uint8_t buf[32768];
    int net_len = sd_network_snapshot(buf, sizeof(buf));
    assert(net_len > 0);
    assert(strstr((char *)buf, "kvbadge\tConnection\t") != NULL);
    assert(strstr((char *)buf, "Default route\t") != NULL);
    assert(strstr((char *)buf, "Local IP\t") != NULL);
    assert(strstr((char *)buf, "Download speed") != NULL);
    assert(strstr((char *)buf, "\t\tgpu\tB/s\t\n") != NULL);
    assert(strstr((char *)buf, "\t0\tgpu\tB/s\t") == NULL);
    assert(strstr((char *)buf, "spark\tUpload speed") != NULL);
    assert(strstr((char *)buf, "\t\tcpu\tB/s\t\n") != NULL);
    assert(strstr((char *)buf, "Coming soon") == NULL);
    assert(strstr((char *)buf, "Process / app traffic") != NULL);
    assert(strstr((char *)buf, "VPN/proxy traffic may overlap") != NULL);
    assert(strstr((char *)buf, "Warming up process traffic") != NULL);
    uint8_t one[2] = {255,255};
    assert(sd_network_snapshot(one, 1) == 0 && one[0] == 0 && one[1] == 255);
    sd_network_shutdown();
    int reset_len = sd_network_snapshot(buf, sizeof(buf));
    assert(reset_len > 0 && strstr((char *)buf, "Warming up process traffic") != NULL);
    sd_network_shutdown();

    // 2. NVMe SMART log: explicit little-endian fields and exact 128-bit counters.
    uint8_t page[SD_SMART_LOG_BYTES] = {0};
    SDSmartInfo smart;
    assert(!sd_disk_decode_smart(page, sizeof(page) - 1, &smart) && !smart.available);
    assert(!sd_disk_decode_smart(page, sizeof(page), &smart) && !smart.available);
    page[20] = 123; // reserved noise must not create a healthy disk
    assert(!sd_disk_decode_smart(page, sizeof(page), &smart) && !smart.available);
    page[1] = page[2] = 0xFF; page[3] = page[4] = 0xFF;
    assert(!sd_disk_decode_smart(page, sizeof(page), &smart) && !smart.available);
    page[0] = 0x05; page[1] = 0x35; page[2] = 0x01; // 309 K = 35.85°C
    page[3] = 100; page[4] = 10; page[5] = 5;
    page[32] = 0x01; page[40] = 0x01; // reads = 2^64 + 1
    page[48] = 0xD1; page[49] = 0x03; // writes = 977, rounds to 0.001 TB
    page[128] = 0x84; page[129] = 0x03; // 900 power-on hours
    page[112] = 0x12; // 18 power cycles
    assert(sd_disk_decode_smart(page, sizeof(page), &smart) && smart.available);
    assert(smart.percentage_used == 5 && smart.temp_known && smart.temp_c > 35.8 && smart.temp_c < 35.9);
    assert(smart.critical_warning == 5 && smart.available_spare == 100 && smart.spare_threshold == 10);
    assert(smart.data_units_read.hi == 1 && smart.data_units_read.lo == 1);
    assert(smart.power_on_hours.hi == 0 && smart.power_on_hours.lo == 900 && smart.power_cycles.lo == 18);
    char digits[64];
    assert(sd_disk_u128_decimal((SDUInt128){UINT64_MAX, UINT64_MAX}, digits, sizeof(digits)));
    assert(strcmp(digits, "340282366920938463463374607431768211455") == 0);
    assert(sd_disk_units_tb((SDUInt128){UINT64_MAX, UINT64_MAX}, digits, sizeof(digits)));
    assert(strcmp(digits, "174224571863520493293247799005065.324") == 0);
    assert(sd_disk_units_tb(smart.data_units_written, digits, sizeof(digits)) && strcmp(digits, "0.001") == 0);
    assert(sd_disk_units_tb((SDUInt128){0,0}, digits, sizeof(digits)) && strcmp(digits, "Unavailable") == 0);
    assert(!sd_disk_u128_decimal((SDUInt128){100,0}, digits, 2) && digits[0] == 0);
    assert(!sd_disk_units_tb((SDUInt128){100,0}, digits, 2) && digits[0] == 0);
    int report_len = sd_disk_format_smart_drive(&smart, 1, buf, sizeof(buf));
    assert(report_len > 0 && (size_t)report_len == strlen((char *)buf));
    assert(strstr((char *)buf, "Endurance remaining\t95% (estimate)") != NULL);
    assert(strstr((char *)buf, "Spare below threshold") != NULL);
    assert(strstr((char *)buf, "Reliability degraded") != NULL);
    assert(strstr((char *)buf, "Lifetime host written\t0.001 TB") != NULL);
    page[1] = page[2] = 0; page[5] = 255;
    assert(sd_disk_decode_smart(page, sizeof(page), &smart) && !smart.temp_known);
    sd_disk_format_smart_drive(&smart, 2, buf, sizeof(buf));
    assert(strstr((char *)buf, "Endurance remaining\t0% (estimate)") != NULL);
    assert(strstr((char *)buf, "Temperature\tUnavailable") != NULL);
    assert(strstr((char *)buf, "≥255%") != NULL);
    for (size_t cap = 1; cap <= sizeof(buf); ++cap) {
        size_t n = (size_t)sd_disk_format_smart_drive(&smart, 2, buf, cap);
        assert(n < cap && strlen((char *)buf) == n);
        assert(!n || buf[n-1] == '\n');
    }
    assert(sd_disk_smart_should_refresh(1, 0, 0));
    assert(!sd_disk_smart_should_refresh(SD_SMART_REFRESH_NS, 1, 0));
    assert(sd_disk_smart_should_refresh(SD_SMART_REFRESH_NS + 1, 1, 0));
    assert(!sd_disk_smart_should_refresh(SD_SMART_REFRESH_NS + 1, 1, 1));
    assert(!sd_disk_smart_timed_out(SD_SMART_TIMEOUT_NS, 1, 1));
    assert(sd_disk_smart_timed_out(SD_SMART_TIMEOUT_NS + 1, 1, 1));
    int disk_len = sd_disks_snapshot(buf, sizeof(buf));
    assert(disk_len > 0);
    assert(strstr((char *)buf, "Macintosh HD") != NULL);
    assert(strstr((char *)buf, "NVMe SMART") != NULL);
    assert(strstr((char *)buf, "/Volumes/Recovery") == NULL);
    assert(strstr((char *)buf, "Coming soon") == NULL);
    sd_disks_deactivate();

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
