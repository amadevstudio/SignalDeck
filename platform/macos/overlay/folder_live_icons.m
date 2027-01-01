#import "folder_live_icons.h"

static const NSTimeInterval kBatchDelay = .35, kSettleDelay = .45;
// The clock reveals originals for at least 500 ms. Leave the capture time to check the position twice.
static const NSTimeInterval kRevealDelay = .1;
static const NSUInteger kAttempts = 3;

@implementation SDLiveIcons {
    __weak id<SDLiveIconsHost> _host;
    id<SDIconSource> _source;
    NSMutableDictionary<NSString *, NSImage *> *_captured;
    NSMutableDictionary<NSString *, id> *_templates; // NSNull: the app has none
    NSMutableSet<NSString *> *_waiting;              // changed, not captured yet
    dispatch_block_t _scheduled;
    BOOL _capturing, _revealed;
    NSUInteger _generation; // work started in an older generation is out of date
}

- (instancetype)initWithHost:(id<SDLiveIconsHost>)host source:(id<SDIconSource>)source {
    if ((self = [super init])) {
        _host = host;
        _source = source;
        _captured = [NSMutableDictionary new];
        _templates = [NSMutableDictionary new];
        _waiting = [NSMutableSet new];
        _after = ^(NSTimeInterval delay, dispatch_block_t block) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), block);
        };
    }
    return self;
}

#pragma mark Known icons

- (NSImage *)iconForBundle:(NSString *)bid appPath:(NSString *)path {
    NSImage *icon = _captured[bid];
    if (icon || !path.length) return icon;
    if (!_templates[path]) _templates[path] = [_source templateForApp:path] ?: (id)NSNull.null;
    return _templates[path] == NSNull.null ? nil : _templates[path];
}

- (NSSet<NSString *> *)missing:(NSSet<NSString *> *)ids {
    NSMutableSet *missing = [ids mutableCopy];
    [missing minusSet:[NSSet setWithArray:_captured.allKeys]];
    return missing;
}

- (BOOL)hasCaptured:(NSSet<NSString *> *)ids { return ![self missing:ids].count; }

- (BOOL)keepOnly:(NSSet<NSString *> *)ids {
    [_templates removeAllObjects];
    for (NSString *bid in _captured.allKeys) if (![ids containsObject:bid]) [_captured removeObjectForKey:bid];
    NSSet *missing = [self missing:ids];
    SDIcons *saved = missing.count ? [_source savedIcons:missing] : nil;
    [_captured addEntriesFromDictionary:saved ?: @{}];
    return saved.count > 0;
}

- (void)accept:(SDIcons *)icons badges:(SDBadges *)badges {
    if (icons.count) {
        [_captured addEntriesFromDictionary:icons];
        [_source saveIcons:icons];
    }
    [_host showIcons:icons badges:badges];
}

#pragma mark Changes

- (void)changed:(NSString *)bid {
    if (!bid.length || ![_host.liveBundleIDs containsObject:bid]) return;
    [_waiting addObject:bid];
    [self schedule];
}

- (void)revealed:(NSSet<NSString *> *)ids {
    if (!ids.count) return;
    [_waiting unionSet:ids];
    if (_revealed) return;
    _revealed = YES;
    [self unschedule];
    [self schedule];
}

- (void)unschedule {
    if (_scheduled) dispatch_block_cancel(_scheduled);
    _scheduled = nil;
}

- (void)schedule {
    if (!_waiting.count || _capturing || _scheduled) return;
    __weak typeof(self) weakSelf = self;
    _scheduled = dispatch_block_create(0, ^{ [weakSelf captureWaiting]; });
    self.after(_revealed ? kRevealDelay : kBatchDelay, _scheduled);
}

- (void)captureWaiting {
    _scheduled = nil;
    _revealed = NO;
    [_waiting intersectSet:_host.liveBundleIDs ?: [NSSet set]];
    NSSet *ids = _waiting.copy;
    [_waiting removeAllObjects];
    if (!ids.count) return;
    _capturing = YES;
    NSUInteger generation = _generation;
    __weak typeof(self) weakSelf = self;
    [self capture:ids done:^(SDIcons *icons, SDBadges *badges) { [weakSelf finishBatch:icons badges:badges generation:generation]; }];
}

- (void)finishBatch:(SDIcons *)icons badges:(SDBadges *)badges generation:(NSUInteger)generation {
    _capturing = NO;
    if (generation == _generation) [self accept:icons badges:badges];
    [self schedule];
}

- (void)capture:(NSSet<NSString *> *)ids done:(void (^)(SDIcons *, SDBadges *))done {
    [_source capture:ids badges:_host.showsBadges done:done];
}

- (void)prefetch:(NSString *)bid {
    if (_captured[bid] || !_source.canCapture) return;
    __weak typeof(self) weakSelf = self;
    [_source capture:[NSSet setWithObject:bid] badges:NO done:^(SDIcons *icons, SDBadges *badges) {
        (void)badges;
        SDLiveIcons *owner = weakSelf;
        if (owner) [owner->_captured addEntriesFromDictionary:icons];
    }];
}

#pragma mark Apps that have just started

- (void)watch:(NSSet<NSString *> *)ids {
    __weak typeof(self) weakSelf = self;
    [_source watch:ids changed:^(NSString *bid) { [weakSelf changed:bid]; }];
}

- (void)follow:(NSSet<NSString *> *)ids ready:(void (^)(void))ready {
    [self warmUp:ids ready:ready];
    NSUInteger generation = _generation;
    __weak typeof(self) weakSelf = self;
    // A new process needs a moment to publish its status item.
    self.after(kSettleDelay, ^{ [weakSelf watch:ids generation:generation]; });
}

- (void)watch:(NSSet<NSString *> *)ids generation:(NSUInteger)generation {
    if (generation == _generation) [self watch:ids];
}

- (void)warmUp:(NSSet<NSString *> *)ids ready:(void (^)(void))ready {
    [self warmUp:ids ready:ready generation:++_generation attempts:kAttempts];
}

- (void)warmUp:(NSSet<NSString *> *)ids ready:(void (^)(void))ready generation:(NSUInteger)generation attempts:(NSUInteger)attempts {
    __weak typeof(self) weakSelf = self;
    void (^finish)(SDIcons *, SDBadges *) = ^(SDIcons *icons, SDBadges *badges) {
        (void)badges;
        [weakSelf finishWarmUp:ids icons:icons ready:ready generation:generation attempts:attempts];
    };
    self.after(kSettleDelay, ^{
        SDLiveIcons *owner = weakSelf;
        if (!owner) return;
        if (ids.count) [owner->_source capture:ids badges:NO done:finish];
        else finish(@{}, nil);
    });
}

- (void)finishWarmUp:(NSSet<NSString *> *)ids icons:(SDIcons *)icons ready:(void (^)(void))ready
          generation:(NSUInteger)generation attempts:(NSUInteger)attempts {
    if (generation != _generation) {
        // A late icon still helps an app that is shown and has none. It never replaces a newer one.
        NSMutableSet *useful = [[self missing:[NSSet setWithArray:icons.allKeys]] mutableCopy];
        [useful intersectSet:_host.liveBundleIDs ?: [NSSet set]];
        if (useful.count) [self accept:[icons dictionaryWithValuesForKeys:useful.allObjects] badges:nil];
        return;
    }
    if (icons.count) [self accept:icons badges:nil];
    NSSet *missing = [self missing:ids];
    if (missing.count && attempts > 1 && _source.canCapture)
        [self warmUp:missing ready:ready generation:generation attempts:attempts - 1];
    else ready();
}

- (void)supersede { _generation++; }

- (void)stop {
    [self supersede];
    [_waiting removeAllObjects];
    [self unschedule];
    _revealed = NO;
    [self watch:[NSSet set]];
}

@end
