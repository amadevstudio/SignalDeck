#import "menu_internal.h"
#import "quota.h"

// Explicit opt-in. Bypass disk cache so a stale sample cannot pass a live check.
// Only derived limits and reset times are printed. Never print raw CLI replies.
void sd_job_set_wake(void (*cb)(void)) { (void)cb; }
void sd_blood_pump(uint64_t box) { (void)box; }
int main(void) {
    @autoreleasepool {
        NSUserDefaults *store=[[NSUserDefaults alloc] initWithSuiteName:@"local.signaldeck.app"];
        NSArray *profiles=sd_profiles(store,YES);
        NSUInteger passed=0;
        NSDateFormatter *time=[NSDateFormatter new];
        time.dateFormat=@"yyyy-MM-dd HH:mm Z";
        for (NSDictionary *profile in profiles) @autoreleasepool {
            NSString *error=nil;
            NSArray *windows=sd_fetch_usage_windows(profile,&error);
            printf("%s · %s", [profile[@"provider"] UTF8String], [profile[@"name"] UTF8String]);
            if (windows.count) passed++;
            else printf(" %s",error.UTF8String);
            for (SDQuotaWindow *w in windows) {
                NSString *reset=w.reset ? [time stringFromDate:w.reset] : @"—";
                printf(" | %s %.1f%% (%s)",w.name.UTF8String,w.remaining,reset.UTF8String);
            }
            puts(""); fflush(stdout);
        }
        printf("%lu/%lu profiles returned live limits\n",passed,profiles.count);
        return passed && passed==profiles.count ? 0 : 1;
    }
}
