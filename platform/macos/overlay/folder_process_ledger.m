#import "folder_process_ledger.h"

@implementation SDProcessLedger {
    NSMutableSet<NSNumber *> *_launched, *_terminated, *_gone;
}

- (instancetype)init {
    if ((self = [super init])) {
        _launched = [NSMutableSet new];
        _terminated = [NSMutableSet new];
        _gone = [NSMutableSet new];
    }
    return self;
}

// NO when `pid` is already in `known`. Duplicates arrive close together, so old entries may be dropped.
static BOOL remember(NSMutableSet<NSNumber *> *known, NSNumber *pid) {
    if ([known containsObject:pid]) return NO;
    if (known.count > 256) [known removeAllObjects];
    [known addObject:pid];
    return YES;
}

- (BOOL)launched:(pid_t)pid {
    if (pid <= 0) return YES;
    if (!remember(_launched, @(pid))) return NO;
    [_terminated removeObject:@(pid)];
    [_gone removeObject:@(pid)];
    return YES;
}

- (BOOL)terminated:(pid_t)pid {
    if (pid <= 0) return YES;
    if (!remember(_terminated, @(pid))) return NO;
    [_launched removeObject:@(pid)];
    [_gone addObject:@(pid)];
    return YES;
}

- (BOOL)isGone:(pid_t)pid { return [_gone containsObject:@(pid)]; }
- (void)keepListed:(NSSet<NSNumber *> *)pids { [_gone intersectSet:pids]; }

@end
