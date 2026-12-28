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
static void update(int n) {
    NSString *snapshot=[NSString stringWithFormat:
        @"section\tSystem\npillbar\tCPU\t%d%%\t%d\tcpu\ncores\t2\t2\t2,5,7,%d\nspark\tCPU History\t2,5,%d\tcpu\t%%\t1,2,3\nkv\tRAM\t%d GB\n"
         "section\tNetwork\nkvbadge\tConnection\tOnline\tReachable\tgood\nspark\tDownload (%d B/s)\t1,2,%d\tgpu\tB/s\t1,2,3\nkv\tUpload\t%d B/s\n"
         "section\tDisks\ntiles\tFree\t%d GB\tinternaldrive\tRead\t%d B/s\tarrow.down.circle\tWrite\t2 B/s\tarrow.up.circle\n"
         "spark\tDisk Read (%d B/s)\t2,3,%d\tcpu\tB/s\t1,2,3\ninfo\tNVMe SMART\ninfo\tSampled %d s ago\nsection\tSettings\n",
         n,n,n,n,n,n,n,n,n,n,n,n,n];
    sd_menu_snapshot((const uint8_t *)snapshot.UTF8String,strlen(snapshot.UTF8String));
}
static BOOL hasLatest(NSView *view, NSString *number) {
    if ([view isKindOfClass:NSClassFromString(@"SDSparklineView")] &&
        [[view.accessibilityValue description] containsString:[@"Latest: " stringByAppendingString:number]]) return YES;
    for (NSView *child in view.subviews) if (hasLatest(child,number)) return YES;
    return NO;
}
int main(int argc,char **argv) {
    @autoreleasepool {
        assert(sd_menu_install()==0);
        update(10); sd_menu_wait(200,0); toggle();
        // Keep external clicks from closing the test fixture during long runs.
        sd_ui_close_menu_panel();
        assert(sd_ui_menu_panel().alphaValue == 1.0);
        sd_ui_menu_panel().delegate=nil;
        sd_ui_menu_panel().ignoresMouseEvents=YES;
        sd_ui_menu_panel().collectionBehavior=NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorIgnoresCycle;
        sd_ui_window().ignoresMouseEvents=YES;
        [sd_ui_window() orderFrontRegardless];
        [sd_ui_menu_panel() orderFrontRegardless];
        NSArray *panels=@[sd_ui_main_panel(),sd_ui_small_panel()];
        BOOL check=argc==1;
        double start=NSProcessInfo.processInfo.systemUptime;
        sample("start");
        int count=check?3:1800;
        for(int i=0;i<count;i++) @autoreleasepool {
            if (check || !(i%5)) for(SDPanel *panel in panels)
                [panel tab:panel.tabs[2+((check?i:i/5)%3)]];
            if (check) update(10);
            NSMutableArray *original=[NSMutableArray array];
            if (check) for (SDPanel *panel in panels)
                [original addObject:[panel.scroll.documentView subviews].firstObject];
            update(11+i%80);
            if (check) {
                for (SDPanel *panel in panels) {
                    NSView *body=panel.scroll.documentView;
                    assert(original[[panels indexOfObject:panel]]==body.subviews.firstObject);
                    assert(hasLatest(body,@(11+i).stringValue));
                }
            }
            uint8_t buf[512]; while(sd_menu_poll(buf,sizeof buf)>0){}
            double until=start+(i+1)*0.1;
            while (NSProcessInfo.processInfo.systemUptime<until)
                sd_menu_wait(MAX(1,(int)((until-NSProcessInfo.processInfo.systemUptime)*1000)),0);
            if (!sd_ui_menu_panel().visible || !sd_ui_window().visible) {
                fprintf(stderr,"Visibility failure at iteration %d: menu=%d window=%d (exists=%d)\n",
                    i, sd_ui_menu_panel().visible, sd_ui_window().visible, sd_ui_window() != nil);
                return 1;
            }
            if ((i+1)%300==0) sample("300 updates");
        }
        printf("elapsed %.2fs\n",NSProcessInfo.processInfo.systemUptime-start);
        sample("done"); sd_menu_remove();
    }
}
void sd_job_set_wake(void (*cb)(void)) { (void)cb; }
void sd_blood_pump(uint64_t box) { (void)box; }
