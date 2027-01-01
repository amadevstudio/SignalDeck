#import <AppKit/AppKit.h>
#import "folder_live_icons.h"
#include <assert.h>

typedef void (^Done)(SDIcons *, SDBadges *);

@interface FakeMenuBar : NSObject <SDLiveIconsHost, SDIconSource>
@property NSSet<NSString *> *live;
@property BOOL allowed, badges;
@property SDIcons *disk;
@property SDIcons *answer; // answers at once when set, else the test answers through `pending`
@property NSMutableArray<NSSet *> *requests;
@property NSMutableArray<Done> *pending;
@property NSMutableArray<SDIcons *> *shown, *saved;
@property NSSet *watched;
@property(copy) void (^changed)(NSString *);
@end
@implementation FakeMenuBar
- (instancetype)init {
    if ((self = [super init])) {
        _live = [NSSet setWithObjects:@"a", @"b", nil];
        _allowed = YES;
        _requests = [NSMutableArray new]; _pending = [NSMutableArray new];
        _shown = [NSMutableArray new]; _saved = [NSMutableArray new];
    }
    return self;
}
- (NSSet<NSString *> *)liveBundleIDs { return self.live; }
- (BOOL)showsBadges { return self.badges; }
- (void)showIcons:(SDIcons *)icons badges:(SDBadges *)badges { (void)badges; [self.shown addObject:icons]; }
- (BOOL)canCapture { return self.allowed; }
- (void)capture:(NSSet *)ids badges:(BOOL)badges done:(Done)done {
    assert(ids.count && NSThread.isMainThread && badges == self.badges);
    [self.requests addObject:ids];
    if (self.answer) done(self.answer, nil); else [self.pending addObject:done];
}
- (void)watch:(NSSet *)ids changed:(void (^)(NSString *))changed { self.watched = ids; self.changed = changed; }
- (NSImage *)templateForApp:(NSString *)path { return [path isEqual:@"/A.app"] ? [NSImage imageNamed:NSImageNameApplicationIcon] : nil; }
- (SDIcons *)savedIcons:(NSSet *)ids { return [self.disk dictionaryWithValuesForKeys:[self.disk.allKeys filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF IN %@", ids]]]; }
- (void)saveIcons:(SDIcons *)icons { [self.saved addObject:icons]; }
- (void)reply:(SDIcons *)icons { Done done = self.pending.firstObject; [self.pending removeObjectAtIndex:0]; done(icons, nil); }
@end

// A clock the test moves by hand.
static NSMutableArray<NSArray *> *timers; // due time, block
static double now;
static void spin(double seconds) {
    for (double end = now + seconds;;) {
        NSArray *next = nil;
        for (NSArray *t in timers) if ([t[0] doubleValue] <= end && (!next || [t[0] doubleValue] < [next[0] doubleValue])) next = t;
        if (!next) { now = end; return; }
        [timers removeObjectIdenticalTo:next];
        now = [next[0] doubleValue];
        ((dispatch_block_t)next[1])();
    }
}
static NSSet *ids(NSString *names) { return [NSSet setWithArray:[names componentsSeparatedByString:@" "]]; }
static FakeMenuBar *bar;
static SDLiveIcons *icons;
static void fresh(void) {
    timers = [NSMutableArray new];
    bar = [FakeMenuBar new];
    icons = [[SDLiveIcons alloc] initWithHost:bar source:bar];
    icons.after = ^(NSTimeInterval delay, dispatch_block_t block) { [timers addObject:@[@(now + delay), block]]; };
}

int main(void) {
    @autoreleasepool {
        NSImage *one = [NSImage new], *two = [NSImage new];

        // A burst of changes is one capture. Apps outside the folders are ignored.
        fresh();
        for (int i = 0; i < 30; i++) [icons changed:@"a"];
        [icons changed:@"other"];
        [icons changed:nil];
        spin(.5);
        assert([bar.requests isEqual:@[ids(@"a")]]);
        // Changes during a capture wait for it, then share the next one.
        [icons changed:@"a"];
        [icons changed:@"b"];
        spin(.5);
        assert(bar.requests.count == 1);
        [bar reply:@{ @"a": one }];
        assert([icons iconForBundle:@"a" appPath:nil] == one && bar.shown.count == 1 && bar.saved.count == 1);
        spin(.5);
        assert(bar.requests.count == 2 && [bar.requests[1] isEqual:ids(@"a b")]);
        // An empty capture keeps the last icon.
        [bar reply:@{}];
        assert([icons iconForBundle:@"a" appPath:nil] == one);
        spin(.5);
        assert(bar.requests.count == 2);
        // An app that quit before the batch ran is not captured.
        [icons changed:@"a"];
        bar.live = ids(@"b");
        spin(.5);
        assert(bar.requests.count == 2);

        // Hidden originals are visible for half a second only: a reveal does not wait for the usual delay.
        fresh();
        [icons changed:@"a"];
        [icons revealed:ids(@"b")];
        [icons revealed:ids(@"b")];
        spin(.2);
        assert([bar.requests isEqual:@[ids(@"a b")]]);
        [icons revealed:[NSSet set]];
        [bar reply:@{}];
        spin(.2);
        assert(bar.requests.count == 1);

        // The template is only a stand-in. It never passes for a captured icon.
        fresh();
        assert([icons iconForBundle:@"a" appPath:@"/A.app"] && ![icons iconForBundle:@"b" appPath:@"/B.app"]);
        assert(![icons hasCaptured:ids(@"a")]);
        [icons accept:@{ @"a": one } badges:nil];
        assert([icons iconForBundle:@"a" appPath:@"/A.app"] == one && [icons hasCaptured:ids(@"a")] && ![icons hasCaptured:ids(@"a b")]);

        // After a restart icons come back from disk. Apps no longer shown are forgotten.
        bar.disk = @{ @"b": two, @"c": two };
        assert([icons keepOnly:ids(@"b")]);
        assert(![icons iconForBundle:@"a" appPath:nil] && [icons iconForBundle:@"b" appPath:nil] == two && ![icons hasCaptured:ids(@"c")]);
        assert(![icons keepOnly:ids(@"b")]);

        // Originals may be hidden only once every icon is known.
        fresh();
        __block int ready = 0;
        [icons follow:ids(@"a b") ready:^{ ready++; }];
        assert(!bar.requests.count && !bar.watched);
        spin(.55);
        assert([bar.watched isEqual:ids(@"a b")] && [bar.requests isEqual:@[ids(@"a b")]] && !ready);
        [bar reply:@{ @"a": one }];
        assert(!ready);
        spin(.55);
        assert(bar.requests.count == 2 && [bar.requests[1] isEqual:ids(@"b")]); // only what is missing
        [bar reply:@{ @"b": two }];
        assert(ready == 1);
        spin(.55);
        assert(bar.requests.count == 2);

        // An app that shows nothing gets three attempts. Without permission there is only one.
        fresh();
        ready = 0;
        bar.answer = @{};
        [icons warmUp:ids(@"a") ready:^{ ready++; }];
        spin(1.6);
        assert(bar.requests.count == 3 && ready == 1 && !bar.watched);
        bar.allowed = NO;
        [icons warmUp:ids(@"a") ready:^{ ready++; }];
        spin(.6);
        assert(bar.requests.count == 4 && ready == 2);
        [icons warmUp:[NSSet set] ready:^{ ready++; }];
        spin(.6);
        assert(bar.requests.count == 4 && ready == 3);

        // Two folder changes in a row: the older one must not hide originals or replace newer icons.
        fresh();
        ready = 0;
        [icons follow:ids(@"a b") ready:^{ ready += 100; }];
        spin(.5);
        [icons follow:ids(@"a") ready:^{ ready++; }];
        [icons accept:@{ @"a": two } badges:nil];
        [bar reply:@{ @"a": one, @"b": one, @"gone": one }];
        assert(!ready && [icons iconForBundle:@"a" appPath:nil] == two && [icons iconForBundle:@"b" appPath:nil] == one);
        assert(![icons iconForBundle:@"gone" appPath:nil]);
        spin(.5);
        [bar reply:@{}];
        assert(ready == 1 && [bar.watched isEqual:ids(@"a")]);

        // The same for a batch that was overtaken, and for work dropped on purpose.
        [icons changed:@"a"];
        spin(.4);
        [icons supersede];
        [bar reply:@{ @"a": one }];
        assert([icons iconForBundle:@"a" appPath:nil] == two);
        [icons warmUp:ids(@"a") ready:^{ ready += 100; }];
        [icons supersede];
        spin(.55);
        while (bar.pending.count) [bar reply:@{}];
        assert(ready == 1);

        // Prefetch fills the memory only, and only when the icon is unknown.
        fresh();
        [icons prefetch:@"a"];
        [bar reply:@{ @"a": one }];
        assert([icons iconForBundle:@"a" appPath:nil] == one && !bar.shown.count && !bar.saved.count);
        [icons prefetch:@"a"];
        bar.allowed = NO;
        [icons prefetch:@"b"];
        assert(bar.requests.count == 1);

        // A watched app reports a change by itself. After stop nothing happens any more.
        [icons watch:ids(@"a")];
        bar.changed(@"a");
        spin(.4);
        assert(bar.requests.count == 2);
        [bar reply:@{}];
        [bar.shown removeAllObjects];
        [icons changed:@"b"];
        [icons follow:ids(@"a") ready:^{ ready += 100; }];
        [icons stop];
        assert(!bar.watched.count);
        spin(.6);
        while (bar.pending.count) [bar reply:@{}];
        spin(.4);
        assert(ready == 1 && !bar.watched.count && !bar.shown.count);
        puts("folder_live_icons_tests: ok");
    }
}
