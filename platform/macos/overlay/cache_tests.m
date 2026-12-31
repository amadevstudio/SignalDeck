#import "quota_cache.m"
#include <stdatomic.h>
#include <unistd.h>
static atomic_int active,calls,peak,heavy,exclusive,overlap;
NSArray<SDQuotaWindow *> *sd_fetch_usage_windows(NSDictionary *profile, NSString **status) {
    ++calls;
    BOOL claude=sd_claude_profile(profile), agy=[profile[@"provider"] isEqual:@"Antigravity"];
    if (claude && ++heavy>1) ++overlap;
    if (agy) ++exclusive;
    int count=++active;
    if (exclusive && count>1) ++overlap;
    int old=peak;
    while (old<count && !atomic_compare_exchange_weak(&peak,&old,count)) {}
    usleep(100000);
    if (exclusive && active>1) ++overlap;
    --active;
    if (claude) --heavy;
    if (agy) --exclusive;
    *status=@"Offline";
    return @[];
}
#include <assert.h>
int main(void) {
    @autoreleasepool {
        NSDictionary *profile=@{@"id":@"fixture",@"provider":@"Unknown",@"path":@""};
        usageInit();
        cacheRoot=[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
        SDUsageEntry *entry=restoreUsage(profile);
        entries[@"fixture"]=entry;
        SDQuotaWindow *w=[SDQuotaWindow new];
        w.name=@"Weekly"; w.remaining=37; w.durationSeconds=604800;
        entry.windows=@[w];
        entry.sampled=NSDate.date;
        writeUsage(cacheRoot,entry.profile,entry.windows,entry.sampled);
        [entries removeAllObjects];
        NSArray<SDQuotaWindow *> *restored=sd_usage_windows(profile,NULL);
        assert(restored.count==1 && restored.firstObject.remaining==37 && !sd_usage_loading(@"fixture"));
        assert(!restoreUsage(@{@"id":@"other",@"provider":@"Unknown"}).windows.count);
        entry=entries[@"fixture"];
        w=restored.firstObject;
        sd_refresh_usage(@"fixture");
        sd_refresh_usage(@"fixture");
        NSString *status=nil;
        NSArray *cached=sd_usage_windows(profile,&status);
        assert(cached.count==1 && cached.firstObject==w);
        assert(status.length && entry.loading);
        NSDate *end=[NSDate dateWithTimeIntervalSinceNow:2];
        while (entry.loading && end.timeIntervalSinceNow>0)
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        assert(!entry.loading);
        assert(sd_usage_windows(profile,&status).count==1 && status.length);
        w.reset=[NSDate dateWithTimeIntervalSinceNow:-1];
        assert(!sd_usage_windows(profile,NULL).count);
        sd_forget_usage(@"fixture");
        assert(!restoreUsage(profile).windows.count);
        assert(calls==1);
        // Limits saved by an older version in the client's order read correctly at once.
        NSMutableArray *saved=[NSMutableArray new];
        for (NSArray *v in @[@[@"Gemini · week",@604800],@[@"Gemini · 5h",@18000],@[@"Claude/GPT · week",@604800],@[@"Claude/GPT · 5h",@18000]]) {
            SDQuotaWindow *x=[SDQuotaWindow new]; x.name=v[0]; x.remaining=100; x.durationSeconds=[v[1] doubleValue];
            [saved addObject:x];
        }
        NSDictionary *agy=@{@"id":@"agy",@"provider":@"Antigravity",@"path":@""};
        assert(writeFetchedUsage(cacheRoot,agy,saved,NSDate.date));
        assert(([[restoreUsage(agy).windows valueForKey:@"name"] isEqual:@[@"Gemini · 5h",@"Gemini · week",@"Claude/GPT · 5h",@"Claude/GPT · week"]]));
        NSDictionary *claude=@{@"id":@"local",@"provider":@"Claude",@"path":cacheRoot.path};
        w.reset=[NSDate dateWithTimeIntervalSinceNow:500];
        // Legacy migration, SDK fetch on expired sample, and independent fallback.
        NSURL *legacy=usageKeyURL(cacheRoot,claude,NO);
        assert(writeUsageAtURL(cacheRoot,legacy,@[w],[NSDate dateWithTimeIntervalSinceNow:-600]));
        assert(sd_usage_windows(claude,&status).firstObject.remaining==37 && sd_usage_loading(@"local"));
        assert(![NSData dataWithContentsOfURL:legacy]);
        end=[NSDate dateWithTimeIntervalSinceNow:2];
        while (sd_usage_loading(@"local") && end.timeIntervalSinceNow>0)
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        assert(calls==2 && !sd_usage_loading(@"local") && sd_usage_windows(claude,&status).count==1 && status.length);
        assert(entries[@"local"].next.timeIntervalSinceNow>290);
        w.remaining=83;
        assert(writeUsage(cacheRoot,claude,@[w],[NSDate dateWithTimeIntervalSinceNow:-20]));
        w.remaining=42;
        assert(writeFetchedUsage(cacheRoot,claude,@[w],[NSDate dateWithTimeIntervalSinceNow:-10]));
        [entries removeAllObjects];
        assert(sd_usage_windows(claude,&status).firstObject.remaining==42 && !status.length);
        w.remaining=91;
        assert(writeUsage(cacheRoot,claude,@[w],NSDate.date));
        [entries removeAllObjects];
        NSDictionary *alias=@{@"id":@"uuid",@"provider":@"Claude",@"path":cacheRoot.path};
        assert(sd_usage_windows(claude,&status).firstObject.remaining==91);
        assert(sd_usage_windows(alias,&status).firstObject.remaining==91 && !status.length);
        assert(calls==2 && !sd_usage_loading(@"uuid"));
        for (int i=0;i<6;i++) sd_usage_windows(@{@"id":@(i).stringValue,@"provider":@"Test"},NULL);
        end=[NSDate dateWithTimeIntervalSinceNow:3];
        while ((calls<8 || active) && end.timeIntervalSinceNow>0)
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        assert(calls==8 && peak>1 && peak<=3);
        SDQuotaWindow *session=[SDQuotaWindow new], *week=[SDQuotaWindow new];
        session.name=@"Session"; session.remaining=90;
        week.name=@"Week"; week.remaining=80;
        assert(writeFetchedUsage(cacheRoot,claude,@[session,week],[NSDate dateWithTimeIntervalSinceNow:-600]));
        session.remaining=21;
        assert(writeUsage(cacheRoot,claude,@[session],[NSDate dateWithTimeIntervalSinceNow:-5]));
        NSArray<SDQuotaWindow *> *mixed=restoreUsage(claude).windows;
        BOOL fresh=mixed.count==2 && mixed[0].remaining==21 && mixed[1].remaining==80;
        [entries removeAllObjects];
        sd_usage_windows(claude,NULL); sd_usage_windows(alias,NULL);
        sd_refresh_usage(@"local"); sd_refresh_usage(@"uuid");
        [usageQueue waitUntilAllOperationsAreFinished];
        fprintf(stderr,"Fresh partial sample: %d, requests for aliases: %d\n",fresh,(int)calls-8);
        assert(fresh && calls==9);
        sd_forget_usage(@"local");
        assert(sd_usage_loading(@"uuid") && restoreUsage(alias).windows.count==2);
        end=[NSDate dateWithTimeIntervalSinceNow:2];
        while (sd_usage_loading(@"uuid") && end.timeIntervalSinceNow>0)
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        assert(!sd_usage_loading(@"uuid") && entries[@"uuid"].failure);
        NSDate *base=[NSDate dateWithTimeIntervalSince1970:floor(NSDate.date.timeIntervalSince1970)];
        for (int i=0;i<2;i++) {
            session.remaining=20-i;
            NSDate *stamp=[base dateByAddingTimeInterval:-0.5+i*0.1];
            assert(writeUsage(cacheRoot,alias,@[session],stamp));
            assert([restoreUsage(alias).sampled isEqual:stamp]);
            statusLineChanged();
            assert(sd_usage_windows(alias,NULL).firstObject.remaining==session.remaining);
            assert(!sd_usage_loading(@"uuid"));
        }
        sd_forget_usage(@"uuid");
        assert(!restoreUsage(alias).windows.count);
        for (NSString *provider in @[@"Claude",@"Claude",@"Codex",@"Codex",@"Antigravity",@"Claude"]) {
            NSString *key=NSUUID.UUID.UUIDString;
            sd_usage_windows(@{@"id":key,@"path":[cacheRoot.path stringByAppendingPathComponent:key],@"provider":provider},NULL);
        }
        [usageQueue waitUntilAllOperationsAreFinished];
        assert(!overlap && calls==15);
        printf("Peak parallel profile requests: %d\n",(int)peak);
        [NSFileManager.defaultManager removeItemAtURL:cacheRoot error:nil];
        puts("Quota refresh, coalescing and failure passed");
    }
}
