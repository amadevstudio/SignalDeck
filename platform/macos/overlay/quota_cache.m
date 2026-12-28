#import "quota.h"

// One entry per configuration, shared by profile aliases and both surfaces. Only parsed usage windows
// cross the process boundary. Never persist CLI output, paths or credentials.
#import "quota_store.h"
static const NSTimeInterval kQuotaCacheTTL=300, kQuotaErrorTTL=30, kQuotaMaxAge=86400;
@interface SDUsageEntry : NSObject
@property(copy) NSDictionary *profile;
@property(copy) NSArray<SDQuotaWindow *> *windows;
@property(copy) NSString *failure;
@property(strong) NSDate *sampled;
@property(strong) NSDate *next;
@property(strong) NSTimer *timer;
@property BOOL loading;
@end
@implementation SDUsageEntry
@end

static NSMutableDictionary<NSString *,SDUsageEntry *> *entries;
static NSOperationQueue *usageQueue;
static void (^usageObserver)(void);
static NSURL *cacheRoot;
static SDUsageEntry *restoreUsage(NSDictionary *profile);

static void statusLineChanged(void) {
    for (SDUsageEntry *entry in [NSSet setWithArray:entries.allValues]) {
        if (!sd_claude_profile(entry.profile)) continue;
        SDUsageEntry *newer=restoreUsage(entry.profile);
        if (newer.sampled && (!entry.sampled || [newer.sampled compare:entry.sampled]==NSOrderedDescending)) {
            entry.windows=newer.windows;
            entry.sampled=newer.sampled;
            // Partial updates must not cancel a failed SDK request's backoff.
            if (!entry.failure || newer.next.timeIntervalSinceNow>0) {
                entry.next=newer.next;
                entry.failure=nil;
            }
            [entry.timer invalidate];
            entry.timer=nil;
        }
    }
    if (usageObserver) usageObserver();
}

static void usageInit(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        entries=[NSMutableDictionary new];
        usageQueue=[NSOperationQueue new];
        usageQueue.name=@"com.signaldeck.quota";
        usageQueue.qualityOfService=NSQualityOfServiceUtility;
        usageQueue.maxConcurrentOperationCount=3;
        cacheRoot=usageDirectory();
        int token;
        notify_register_dispatch(SD_STATUS_CHANGED,&token,dispatch_get_main_queue(),^(int ignored) {
            statusLineChanged();
        });
    });
}

void sd_set_usage_observer(void (^observer)(void)) {
    usageInit();
    usageObserver=[observer copy];
}

static SDUsageEntry *restoreUsageAtURL(NSDictionary *profile, NSURL *url) {
    SDUsageEntry *entry=[SDUsageEntry new];
    entry.profile=profile;
    NSDictionary *saved=[NSDictionary dictionaryWithContentsOfURL:url error:nil];
    NSDate *at=saved[@"at"];
    if (![at isKindOfClass:NSDate.class] || at.timeIntervalSinceNow>0 || -at.timeIntervalSinceNow>=kQuotaMaxAge ||
        ![saved[@"windows"] isKindOfClass:NSArray.class]) return entry;
    NSMutableArray *windows=[NSMutableArray new];
    for (NSArray *v in saved[@"windows"]) {
        if (![v isKindOfClass:NSArray.class] || v.count!=4 || ![v[0] isKindOfClass:NSString.class]) return entry;
        for (int i=1;i<4;i++) if (![v[i] isKindOfClass:NSNumber.class] || !isfinite([v[i] doubleValue])) return entry;
        SDQuotaWindow *w=[SDQuotaWindow new];
        w.sampledAt=at;
        w.name=v[0]; w.remaining=[v[1] doubleValue]; w.durationSeconds=[v[2] doubleValue];
        if (w.remaining<0 || w.remaining>100 || w.durationSeconds<0) return entry;
        if ([v[3] doubleValue]>0) w.reset=[NSDate dateWithTimeIntervalSince1970:[v[3] doubleValue]];
        [windows addObject:w];
    }
    if (windows.count) {
        entry.windows=windows;
        entry.sampled=at;
        entry.next=[at dateByAddingTimeInterval:kQuotaCacheTTL];
    }
    return entry;
}

static SDUsageEntry *restoreUsage(NSDictionary *profile) {
    migrateUsage(cacheRoot,profile);
    SDUsageEntry *active=restoreUsageAtURL(profile,sdkUsageURL(cacheRoot,profile));
    if (!sd_claude_profile(profile)) return active;
    SDUsageEntry *passive=restoreUsageAtURL(profile,usageURL(cacheRoot,profile));
    if (!active.sampled) return passive;
    if (!passive.sampled || [passive.sampled compare:active.sampled]!=NSOrderedDescending) return active;
    // A partial statusLine replaces only its own window. Never extend the
    // lifetime or refresh deadline of the missing SDK window.
    if (passive.windows.count==1) {
        SDQuotaWindow *fresh=passive.windows.firstObject;
        for (SDQuotaWindow *w in active.windows) {
            if ([w.name isEqual:fresh.name]) continue;
            passive.windows=w.durationSeconds<fresh.durationSeconds ? @[w,fresh] : @[fresh,w];
            passive.next=active.next;
            break;
        }
    }
    return passive;
}

void sd_forget_usage(NSString *key) {
    SDUsageEntry *entry=entries[key];
    if (!entry) return;
    [entries removeObjectForKey:key];
    if ([entries.allValues containsObject:entry]) return;
    [entry.timer invalidate];
    [NSFileManager.defaultManager removeItemAtURL:usageURL(cacheRoot,entry.profile) error:nil];
    if (sd_claude_profile(entry.profile)) [NSFileManager.defaultManager removeItemAtURL:sdkUsageURL(cacheRoot,entry.profile) error:nil];
}

// Codex can overlap other reads. Keep only one Claude runtime resident
// and give the larger Antigravity process the queue to itself.
static void scheduleUsage(NSDictionary *profile, void (^fetch)(void)) {
    static __weak NSOperation *previousClaude;
    if ([profile[@"provider"] isEqual:@"Antigravity"]) {
        [usageQueue addBarrierBlock:fetch];
        return;
    }
    NSBlockOperation *operation=[NSBlockOperation blockOperationWithBlock:fetch];
    if (sd_claude_profile(profile)) {
        NSOperation *prior=previousClaude;
        if (prior && !prior.finished) [operation addDependency:prior];
        previousClaude=operation;
    }
    [usageQueue addOperation:operation];
}

static void startUsageFetch(SDUsageEntry *entry) {
    if (!entry || entry.loading) return;
    entry.loading=YES;
    [entry.timer invalidate];
    entry.timer=nil;
    scheduleUsage(entry.profile, ^{
        NSString *status=nil;
        NSArray *windows=sd_fetch_usage_windows(entry.profile,&status);
        NSDate *sampled=NSDate.date;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (![entries.allValues containsObject:entry]) return;
            entry.loading=NO;
            if (windows.count) {
                writeFetchedUsage(cacheRoot,entry.profile,windows,sampled);
                if (!entry.sampled || [sampled compare:entry.sampled]!=NSOrderedAscending) {
                    entry.windows=windows;
                    entry.sampled=sampled;
                }
                entry.failure=nil;
            } else if (!entry.sampled || [entry.sampled compare:sampled]!=NSOrderedDescending) entry.failure=status ?: @"Usage unavailable";
            // Claude's experimental request is conservative: no rapid retry
            // on auth, transport, or provider errors. A statusLine can still refresh it.
            NSTimeInterval delay=(windows.count || sd_claude_profile(entry.profile)) ? kQuotaCacheTTL : kQuotaErrorTTL;
            entry.next=[NSDate dateWithTimeIntervalSinceNow:delay];
            if (usageObserver) usageObserver();
        });
    });
}

BOOL sd_usage_loading(NSString *key) { return entries[key].loading; }

NSArray<SDQuotaWindow *> *sd_usage_windows(NSDictionary *profile, NSString **outStatus) {
    usageInit();
    NSString *key=profile[@"id"];
    if (![key isKindOfClass:NSString.class] || !key.length) {
        if (outStatus) *outStatus=@"Usage unavailable";
        return @[];
    }
    SDUsageEntry *entry=entries[key];
    if (entry && ![entry.profile isEqual:profile] &&
        ![sdkUsageURL(cacheRoot,entry.profile) isEqual:sdkUsageURL(cacheRoot,profile)]) {
        sd_forget_usage(key);
        entry=nil;
    }
    if (!entry && sd_claude_profile(profile)) {
        NSURL *identity=sdkUsageURL(cacheRoot,profile);
        for (SDUsageEntry *candidate in entries.allValues) {
            if (sd_claude_profile(candidate.profile) && [sdkUsageURL(cacheRoot,candidate.profile) isEqual:identity]) {
                entries[key]=entry=candidate;
                break;
            }
        }
    }
    if (!entry) entries[key]=entry=restoreUsage(profile);
    NSDate *now=NSDate.date;
    NSDate *deadline=entry.next;
    BOOL stale=entry.sampled && -entry.sampled.timeIntervalSinceNow>=kQuotaCacheTTL;
    NSMutableArray *valid=[NSMutableArray new];
    for (SDQuotaWindow *w in entry.windows) {
        NSDate *at=w.sampledAt ?: entry.sampled;
        if ([now timeIntervalSinceDate:at]>=kQuotaMaxAge) continue;
        if (w.reset && [w.reset compare:now]!=NSOrderedDescending) {
            if (!entry.failure && [w.reset compare:at]==NSOrderedDescending) deadline=now;
            continue;
        }
        [valid addObject:w];
        if (w.reset && deadline) deadline=[deadline earlierDate:w.reset];
    }
    if (!deadline || [deadline compare:now]!=NSOrderedDescending) {
        startUsageFetch(entry);
    }
    else if (!entry.loading && !entry.timer && usageObserver) {
        // Expiry only asks visible surfaces to render. Hidden profiles never
        // start a CLI request from a timer.
        __weak SDUsageEntry *weakEntry=entry;
        entry.timer=[NSTimer scheduledTimerWithTimeInterval:[deadline timeIntervalSinceDate:now] repeats:NO block:^(NSTimer *timer) {
            weakEntry.timer=nil;
            if (usageObserver) usageObserver();
        }];
    }
    if (outStatus) *outStatus=entry.loading ? @"Checking usage…" : entry.failure ?: (stale && valid.count ? [@"Last updated · " stringByAppendingString:[NSDateFormatter localizedStringFromDate:entry.sampled dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterShortStyle]] : @"");
    return valid;
}

void sd_refresh_usage(NSString *key) {
    if (key.length) startUsageFetch(entries[key]);
}
