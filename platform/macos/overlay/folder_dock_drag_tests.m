#import "folder_dock_drag.h"
#include <assert.h>

@interface FakeDock : NSObject <SDDockDragHost, SDDockReader>
@property(copy) NSString *pressed;
@property dispatch_semaphore_t gate; // holds a lookup until signalled
@property(copy) NSString *shown;
@property NSMutableArray<NSString *> *log;
@end
@implementation FakeDock
- (instancetype)init { if ((self = [super init])) { _log = [NSMutableArray new]; _pressed = @"/Applications/Notes.app"; } return self; }
- (NSArray<NSString *> *)dockFolderIDs { return @[@"ai"]; }
- (NSString *)shownFolderID { return self.shown; }
- (BOOL)shownFromDock { return YES; }
- (NSRect)shownPopupFrame { return self.shown ? NSMakeRect(300, 100, 260, 200) : NSZeroRect; }
- (void)openFolder:(NSString *)fid aboveTile:(NSRect)tile { [self.log addObject:[NSString stringWithFormat:@"open %@ %.0f", fid, NSMinX(tile)]]; self.shown = fid; }
- (void)dropApp:(NSString *)path intoFolder:(NSString *)fid aboveTile:(NSRect)tile { [self.log addObject:[NSString stringWithFormat:@"drop %@ %@ %.0f", path.lastPathComponent, fid, NSMinX(tile)]]; }
- (void)dockClickedAt:(NSPoint)point onFolderTile:(BOOL)own { (void)point; [self.log addObject:own ? @"click folder" : @"click"]; }
- (NSString *)appPathAtPoint:(CGPoint)point {
    (void)point;
    NSString *path = self.pressed;
    dispatch_semaphore_t gate = self.gate;
    if (gate) dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER);
    return path;
}
- (BOOL)isFolderTile:(NSString *)path { return [path hasPrefix:@"/helpers/"]; }
- (SDFolderRects *)tileFramesForFolders:(NSArray<NSString *> *)ids { return @{ ids[0]: [NSValue valueWithRect:NSMakeRect(400, 8, 54, 54)] }; }
@end

static void spin(double seconds) { [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]]; }
static const NSPoint start = {100, 30}, tile = {425, 30}, desktop = {700, 600};

int main(void) {
    @autoreleasepool {
        FakeDock *dock = [FakeDock new];
        SDDockDrag *drag = [[SDDockDrag alloc] initWithHost:dock reader:dock];
        __block NSTimeInterval now = 1000;
        drag.clock = ^{ return now; };

        // Nothing is followed until the Dock is pressed.
        assert(![drag moveTo:tile] && ![drag endAt:tile] && !drag.recentAppPath);

        // Drop on a folder tile.
        [drag beginAt:start dockPoint:NSZeroPoint];
        spin(.05);
        assert([drag.recentAppPath isEqual:@"/Applications/Notes.app"]);
        assert([drag moveTo:tile] && [drag endAt:tile]);
        spin(.05);
        assert([dock.log isEqual:@[@"drop Notes.app ai 400"]]);
        assert(![drag endAt:tile]);

        // A flick can finish before the Dock answers. The drop waits for the answer.
        [dock.log removeAllObjects];
        dock.gate = dispatch_semaphore_create(0);
        [drag beginAt:start dockPoint:NSZeroPoint];
        [drag moveTo:tile];
        [drag endAt:tile];
        spin(.05);
        assert(!dock.log.count);
        dispatch_semaphore_signal(dock.gate);
        spin(.05);
        assert([dock.log isEqual:@[@"drop Notes.app ai 400"]]);

        // An answer for an earlier press never completes a later one.
        [dock.log removeAllObjects];
        dispatch_semaphore_t slow = dock.gate;
        [drag beginAt:start dockPoint:NSZeroPoint];
        [drag moveTo:tile];
        [drag endAt:tile];
        spin(.05);
        dock.gate = nil;
        dock.pressed = nil; // the second press is not on an app
        [drag beginAt:start dockPoint:NSZeroPoint];
        dispatch_semaphore_signal(slow);
        spin(.05);
        [drag endAt:start];
        spin(.05);
        assert([dock.log isEqual:@[@"click"]]);

        // Away from every folder, and a folder's own tile: nothing to add.
        [dock.log removeAllObjects];
        dock.pressed = @"/Applications/Notes.app";
        [drag beginAt:start dockPoint:NSZeroPoint];
        spin(.05);
        [drag moveTo:desktop];
        [drag endAt:desktop];
        dock.pressed = @"/helpers/ai.app";
        [drag beginAt:start dockPoint:NSZeroPoint];
        spin(.05);
        [drag moveTo:tile];
        [drag endAt:tile];
        spin(.05);
        assert(!dock.log.count);

        // Below the drag threshold it is a click.
        dock.shown = @"ai";
        [drag beginAt:start dockPoint:NSZeroPoint];
        spin(.05);
        [drag moveTo:NSMakePoint(start.x + 5, start.y)];
        [drag endAt:start];
        assert([dock.log isEqual:@[@"click folder"]]);
        dock.shown = nil;

        // Hovering a closed folder opens it once, and leaving in time does not.
        [dock.log removeAllObjects];
        dock.pressed = @"/Applications/Notes.app";
        [drag beginAt:start dockPoint:NSZeroPoint];
        spin(.05);
        [drag moveTo:tile];
        [drag moveTo:desktop];
        spin(.35);
        assert(!dock.log.count);
        [drag moveTo:tile];
        spin(.35);
        [drag moveTo:tile];
        spin(.35);
        assert([dock.log isEqual:@[@"open ai 400"]]);
        [drag cancel];
        assert(![drag endAt:tile]);
        spin(.05);
        assert(dock.log.count == 1);

        now += 14;
        assert(drag.recentAppPath);
        now += 2;
        assert(!drag.recentAppPath);
        puts("folder_dock_drag_tests: ok");
    }
}
