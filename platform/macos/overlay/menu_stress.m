#import "menu_internal.h"
#include <assert.h>
#include <libproc.h>
#include <sys/resource.h>
static void sample(const char *phase) {
    struct rusage_info_v4 r = {0};
    assert(!proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&r));
    printf("%s footprint %.2f peak %.2f RSS %.2f CPU %.3f s\n",phase,
        r.ri_phys_footprint/1048576.,r.ri_lifetime_max_phys_footprint/1048576.,
        r.ri_resident_size/1048576.,clock()/(double)CLOCKS_PER_SEC);
    fflush(stdout);
}
static void toggle(void) {
    NSStatusBarButton *b = sd_ui_main_item().button;
    assert([b sendAction:b.action to:b.target]);
}
int main(void) {
    @autoreleasepool {
        assert(sd_menu_install()==0);
        const char *snap="section\tDisplays\nslider\tbrightness\t4\t77\t1\t100\t1\tZQE-CBA\nslider\tnative\t1\t60\t0\t100\t1\tBuilt-in Display\nsection\tAudio\naction\toutput\t75\t1\t1\tSpeakers\naction\toutput\t87\t0\t1\tDisplay\nslider\tvolume\t75\t43\t0\t100\t1\tSpeakers\nslider\tmix\t99\t100\t0\t100\t1\tChrome\nslider\tmix\t77\t95\t0\t100\t1\tHex\nsection\tSettings\n";
        sd_menu_snapshot((const uint8_t *)snap,strlen(snap));
        sd_menu_wait(200,0); sample("start");
        for(int batch=0;batch<3;batch++){
            toggle();
            for(int i=0;i<100;i++) @autoreleasepool {
                for(SDPanel *panel in @[sd_ui_main_panel(),sd_ui_small_panel()]){
                    [panel tab:panel.tabs[1-i%2]];
                    assert(panel.sliders.count==(i%2 ? 2:3));
                }
                uint8_t buf[512]; while(sd_menu_poll(buf,sizeof buf)>0){}
                sd_menu_wait(25,0);
                assert(sd_ui_menu_panel().visible && sd_ui_window().visible);
            }
            sample("100 pairs");toggle();assert(!sd_ui_menu_panel().visible);sd_menu_wait(200,0);
        }
        sd_menu_wait(500,0);sample("closed");sd_menu_remove();
    }
}
void sd_job_set_wake(void (*cb)(void)) { (void)cb; }
void sd_blood_pump(uint64_t box) { (void)box; }
