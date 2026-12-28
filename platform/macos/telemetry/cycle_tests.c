// Exercise private scheduling state without a device or a real clock delay.
#include <assert.h>
#include <pthread.h>
#include <stdatomic.h>
static atomic_int notified;
void sd_telemetry_ready(int section) { atomic_store(&notified,section); }
#define pthread_create(t,a,f,v) ((void)(t),(void)(f),0)
#include "disks.c"
#undef pthread_create

int main(void) {
    for (int i=1;i<=3;i++) {
        uint64_t now=60000000000ULL*i;
        smart_completed=now-59900000000ULL;
        smart_cache.count=1;
        smart_cache.devices[0].info.available=1;
        smart_in_flight=0;
        char buf[4096]={0}; size_t n=0;
        smart_snapshot(buf,sizeof buf,&n,now,1);
        assert(strstr(buf,"Sampled 59 s ago"));
    }
    sd_disks_deactivate();
    assert(!smart_completed && !smart_cache.count);
    puts("SMART slow refresh passed");
}
