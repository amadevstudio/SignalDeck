#include "network.h"
#include "disks.h"
#include <assert.h>
#include <stdio.h>
#include <stdatomic.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
static atomic_int notifications;
void sd_telemetry_ready(int section) { atomic_fetch_or(&notifications,section); }
int main(int argc, char **argv) {
    uint8_t net[4096],disk[8192];
    // Hide during first measurement, then immediately reopen without
    // waiting for the old workers. No further timer poll is allowed.
    if (argc>1 && !strcmp(argv[1],"--reopen")) {
        assert(sd_network_snapshot(net,sizeof net)>0);
        assert(sd_disks_snapshot(disk,sizeof disk)>0);
        sd_network_deactivate();
        sd_disks_deactivate();
    }
    for(int pass=0;pass<2;pass++) {
        atomic_store(&notifications,0);
        uint64_t start=clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        assert(sd_network_snapshot(net,sizeof net)>0);
        assert(sd_disks_snapshot(disk,sizeof disk)>0);
        assert(strstr((char *)net,"Warming up"));
        for(int i=0;i<500 && atomic_load(&notifications)!=3;i++) usleep(10000);
        printf("pass %d: notifications=%d after %.2fs\n",pass,atomic_load(&notifications),
               (clock_gettime_nsec_np(CLOCK_UPTIME_RAW)-start)/1e9);
        fflush(stdout);
        assert(atomic_load(&notifications)==3);
        assert(sd_network_latest(net,sizeof net)>0 && strstr((char *)net,"processes matched"));
        assert(sd_disks_latest(disk,sizeof disk)>0 && strstr((char *)disk,"Sampled "));
        printf("process rates ready, SMART %s\n",strstr((char *)disk,"Temperature")?"metrics available":"device reported");
        assert(strstr((char *)disk,"Temperature"));
        assert(!strstr((char *)net,"Interface counters unavailable"));
        if (argc>1 && !strcmp(argv[1],"--slow") && !pass) {
            for(int i=1;i<=2;i++) {
                sleep(60);
                atomic_store(&notifications,0);
                assert(sd_network_snapshot(net,sizeof net)>0);
                assert(sd_disks_snapshot(disk,sizeof disk)>0 && strstr((char *)disk,"Sampled "));
                for(int j=0;j<500 && atomic_load(&notifications)!=3;j++) usleep(10000);
                assert(atomic_load(&notifications)==3);
                assert(sd_disks_latest(disk,sizeof disk)>0 && strstr((char *)disk,"Sampled 0 s ago"));
                assert(sd_network_latest(net,sizeof net)>0 && strstr((char *)net,"processes matched"));
                printf("%ds refresh delivered\n",60*i); fflush(stdout);
            }
        }
        sd_network_shutdown();
        sd_disks_deactivate();
        assert(!sd_network_latest(net,sizeof net) && !sd_disks_latest(disk,sizeof disk));
    }
}
