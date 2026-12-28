#import "menu_internal.h"
#import "quota.h"
#include "../telemetry/network.h"
#include "../telemetry/disks.h"
#include <assert.h>

void sd_job_set_wake(void (*cb)(void)) { (void)cb; }
void sd_blood_pump(uint64_t box) { (void)box; }
static void render(uint8_t *net,uint8_t *disk) {
    NSString *s=[NSString stringWithFormat:@"section\tNetwork\n%ssection\tDisks\n%ssection\tAI Agents\naction\taddProfile\t0\t0\t1\tAdd profile…\nsection\tSettings\n",net,disk];
    sd_menu_snapshot((const uint8_t *)s.UTF8String,strlen(s.UTF8String));
}

static void capture(NSView *view, NSString *file) {
    NSBitmapImageRep *image=[view bitmapImageRepForCachingDisplayInRect:view.bounds];
    [view cacheDisplayInRect:view.bounds toBitmapImageRep:image];
    [[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:file atomically:YES];
}

int main(int argc,char **argv) {
    @autoreleasepool {
        assert(sd_menu_install()==0);
        uint8_t net[4096]={0},disk[8192]={0},event[512];
        render(net,disk);
        sd_menu_wait(150,0);
        NSStatusBarButton *b=sd_ui_main_item().button;
        assert([b sendAction:b.action to:b.target]);
        SDPanel *main=sd_ui_main_panel(), *tray=sd_ui_small_panel();
        for (int pass=0;pass<2;pass++) {
            [main tab:main.tabs[3+pass]];
            [tray tab:tray.tabs[4-pass]];
            assert(sd_menu_network_visible() && sd_menu_disks_visible());
            assert(sd_network_snapshot(net,sizeof net)>0 && sd_disks_snapshot(disk,sizeof disk)>0);
            render(net,disk);
            NSDate *end=[NSDate dateWithTimeIntervalSinceNow:6];
            BOOL receivedNet=NO,receivedDisk=NO;
            while ((!receivedNet || !receivedDisk) && end.timeIntervalSinceNow>0) {
                sd_menu_wait(6000,0);
                while(sd_menu_poll(event,sizeof event)>0) {
                    if (!strcmp((char *)event,"networkReady")) receivedNet=sd_network_latest(net,sizeof net)>0;
                    if (!strcmp((char *)event,"disksReady")) receivedDisk=sd_disks_latest(disk,sizeof disk)>0;
                }
                render(net,disk);
            }
            assert(receivedNet && receivedDisk && end.timeIntervalSinceNow>0);
            assert([[(pass?tray:main).structure description] containsString:@"processes matched"]);
            assert([[(pass?main:tray).structure description] containsString:@"Sampled "]);
            sd_network_deactivate(); sd_disks_deactivate();
        }
        puts("Live network and disk callback delivery passed in both surfaces");
        if (argc>1 && !strcmp(argv[1],"--profiles")) {
            [main tab:main.tabs[6]];
            [tray tab:tray.tabs[6]];
            NSArray *profiles=sd_profiles(NSUserDefaults.standardUserDefaults,YES);
            NSDate *end=[NSDate dateWithTimeIntervalSinceNow:90];
            NSUInteger loaded=0;
            while (end.timeIntervalSinceNow>0) {
                BOOL busy=NO;
                for (NSDictionary *profile in profiles) busy|=sd_usage_loading(profile[@"id"]);
                if (!busy) break;
                sd_menu_wait(100,0);
            }
            for (NSDictionary *profile in profiles) if (sd_usage_windows(profile,NULL).count) loaded++;
            printf("Live quota profiles with data: %lu of %lu\n",loaded,profiles.count);
            capture(tray.view,@"build/usage.png");
            if (loaded) {
                for (NSDictionary *profile in profiles) if (sd_usage_windows(profile,NULL).count) {
                    sd_refresh_usage(profile[@"id"]);
                    sd_refresh_panels();
                    assert([[main.structure description] containsString:@"loading"]);
                    assert([[tray.structure description] containsString:@"loading"]);
                    capture(tray.view,@"build/usage-loading.png");
                    while (sd_usage_loading(profile[@"id"]) && end.timeIntervalSinceNow>0) sd_menu_wait(100,0);
                    assert(!sd_usage_loading(profile[@"id"]));
                    break;
                }
            }
        }
        sd_network_shutdown();
        sd_menu_remove();
    }
}
