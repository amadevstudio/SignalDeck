#import "folder_running_apps.h"
#import "folder_process_ledger.h"
#import "menubar_folders.h"

static void *kRunningAppsContext = &kRunningAppsContext;

static NSArray<NSRunningApplication *> *runningApps(id value) {
    if (![value isKindOfClass:NSArray.class]) return @[];
    return [value filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(id app, NSDictionary *bindings) {
        (void)bindings;
        return [app isKindOfClass:NSRunningApplication.class];
    }]];
}

static NSSet<NSNumber *> *processes(NSArray<NSRunningApplication *> *apps) {
    NSMutableSet<NSNumber *> *pids = [NSMutableSet setWithCapacity:apps.count];
    for (NSRunningApplication *app in apps) if (!app.terminated) [pids addObject:@(app.processIdentifier)];
    return pids;
}

static NSArray<NSRunningApplication *> *appsWithoutProcessIn(NSArray<NSRunningApplication *> *apps, NSArray<NSRunningApplication *> *others) {
    NSMutableSet<NSNumber *> *pids = [NSMutableSet setWithCapacity:others.count];
    for (NSRunningApplication *app in others) [pids addObject:@(app.processIdentifier)];
    NSMutableArray<NSRunningApplication *> *rest = [NSMutableArray new];
    for (NSRunningApplication *app in apps) if (![pids containsObject:@(app.processIdentifier)]) [rest addObject:app];
    return rest;
}

@implementation SDRunningApps {
    SDProcessLedger *_ledger;
    BOOL _started;
}

- (instancetype)init {
    if ((self = [super init])) _ledger = [SDProcessLedger new];
    return self;
}

- (void)dealloc { [self stop]; }

- (void)start {
    if (_started) return;
    _started = YES;
    NSNotificationCenter *workspace = NSWorkspace.sharedWorkspace.notificationCenter;
    [workspace addObserver:self selector:@selector(onLaunched:) name:NSWorkspaceDidLaunchApplicationNotification object:nil];
    [workspace addObserver:self selector:@selector(onTerminated:) name:NSWorkspaceDidTerminateApplicationNotification object:nil];
    [NSWorkspace.sharedWorkspace addObserver:self forKeyPath:@"runningApplications"
                                     options:NSKeyValueObservingOptionNew | NSKeyValueObservingOptionOld context:kRunningAppsContext];
}

- (void)stop {
    if (!_started) return;
    _started = NO;
    [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:self];
    [NSWorkspace.sharedWorkspace removeObserver:self forKeyPath:@"runningApplications" context:kRunningAppsContext];
}

- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary<NSKeyValueChangeKey, id> *)change
                       context:(void *)context {
    if (context != kRunningAppsContext) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }
    if (NSThread.isMainThread) {
        [self listChanged:change];
        return;
    }
    NSDictionary<NSKeyValueChangeKey, id> *snap = change.copy;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf listChanged:snap]; });
}

- (void)listChanged:(NSDictionary<NSKeyValueChangeKey, id> *)change {
    NSArray *before = runningApps(change[NSKeyValueChangeOldKey]), *now = runningApps(change[NSKeyValueChangeNewKey]);
    [self terminated:appsWithoutProcessIn(before, now)];
    [self launched:appsWithoutProcessIn(now, before)];
}

- (void)onLaunched:(NSNotification *)note {
    NSRunningApplication *app = note.userInfo[NSWorkspaceApplicationKey];
    if (app) [self launched:@[app]];
}

- (void)onTerminated:(NSNotification *)note {
    NSRunningApplication *app = note.userInfo[NSWorkspaceApplicationKey];
    if (app) [self terminated:@[app]];
}

- (void)launched:(NSArray<NSRunningApplication *> *)apps {
    NSMutableArray<NSRunningApplication *> *fresh = [NSMutableArray new];
    for (NSRunningApplication *app in apps) if ([_ledger launched:app.processIdentifier]) [fresh addObject:app];
    if (fresh.count) [self.observer appsLaunched:fresh];
}

- (void)terminated:(NSArray<NSRunningApplication *> *)apps {
    NSMutableArray<NSRunningApplication *> *fresh = [NSMutableArray new];
    for (NSRunningApplication *app in apps) if ([_ledger terminated:app.processIdentifier]) [fresh addObject:app];
    if (fresh.count) [self.observer appsTerminated:fresh];
}

- (NSArray<NSRunningApplication *> *)alive:(NSArray<NSRunningApplication *> *)apps {
    NSMutableArray<NSRunningApplication *> *alive = [NSMutableArray arrayWithCapacity:apps.count];
    for (NSRunningApplication *app in apps) if (!app.terminated && ![_ledger isGone:app.processIdentifier]) [alive addObject:app];
    return alive;
}

- (NSArray<NSRunningApplication *> *)all {
    NSArray<NSRunningApplication *> *listed = NSWorkspace.sharedWorkspace.runningApplications;
    [_ledger keepListed:processes(listed)];
    return [self alive:listed];
}

- (NSSet<NSString *> *)bundleIDs {
    NSMutableSet<NSString *> *ids = [NSMutableSet new];
    for (NSRunningApplication *app in [self all]) if (app.bundleIdentifier.length) [ids addObject:app.bundleIdentifier];
    return ids;
}

- (NSSet<NSString *> *)paths {
    NSMutableSet<NSString *> *paths = [NSMutableSet new];
    for (NSRunningApplication *app in [self all]) if (app.bundleURL.path.length) [paths addObject:app.bundleURL.path.stringByStandardizingPath];
    return paths;
}

- (NSArray<NSRunningApplication *> *)instancesOf:(NSString *)bundleID {
    return bundleID.length ? [self alive:sd_menubar_instances_for_bundle(bundleID)] : @[];
}

@end
