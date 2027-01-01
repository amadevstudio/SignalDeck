#import "folder_cmd_drag.h"
#include <assert.h>

@interface FakeBar : NSObject <SDCmdDragHost, SDStatusItemReader>
@property SDFolderItem *pressed;
@property dispatch_semaphore_t gate; // holds a lookup until signalled
@property SDFolderRects *frames;
@property NSMutableArray<NSString *> *log;
@end
@implementation FakeBar
- (instancetype)init {
    if ((self = [super init])) {
        _log = [NSMutableArray new];
        _pressed = [[SDFolderItem alloc] initWithPath:@"/Applications/Pause.app" bundleID:@"com.pause" name:@"Pause"];
        _frames = @{ @"ai": [NSValue valueWithRect:NSMakeRect(1000, 876, 28, 24)], @"base": [NSValue valueWithRect:NSMakeRect(1100, 876, 28, 24)] };
    }
    return self;
}
- (SDFolderRects *)statusItemFrames { return self.frames; }
- (void)highlightFolder:(NSString *)fid on:(BOOL)on { [self.log addObject:[NSString stringWithFormat:@"%@ %@", on ? @"light" : @"dim", fid]]; }
- (void)pickedUpBundle:(NSString *)bid { [self.log addObject:[@"picked " stringByAppendingString:bid]]; }
- (void)dropItem:(SDFolderItem *)item intoFolder:(NSString *)fid { [self.log addObject:[NSString stringWithFormat:@"drop %@ %@ %@ %@", item.bundleID, item.name, item.path.lastPathComponent, fid]]; }
- (SDFolderItem *)itemAtPoint:(CGPoint)point {
    (void)point;
    SDFolderItem *item = self.pressed;
    dispatch_semaphore_t gate = self.gate;
    if (gate) dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER);
    return item;
}
- (NSArray *)take { [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]]; NSArray *log = self.log.copy; [self.log removeAllObjects]; return log; }
@end

// Event points have a top-left origin, screen points a bottom-left one.
static const CGPoint press = {1300, 12}, release = {1010, 12}, nudge = {1305, 12};
static const NSPoint overAI = {1010, 888}, overBase = {1110, 888}, nowhere = {700, 500};

int main(void) {
    @autoreleasepool {
        // Threshold, hit-testing, and a drop before or after the lookup.
        assert(!sd_cmd_drag_meets_threshold(CGPointMake(100, 12), CGPointMake(108, 12)));
        assert(sd_cmd_drag_meets_threshold(CGPointMake(100, 12), CGPointMake(112, 12)));
        SDFolderRects *frames = @{
            @"ai": [NSValue valueWithRect:NSMakeRect(1000, 1042, 32, 30)],
            @"base": [NSValue valueWithRect:NSMakeRect(1040, 1042, 32, 30)],
        };
        assert([sd_folder_id_at_point(frames, NSMakePoint(1016, 1056)) isEqual:@"ai"]);
        assert([sd_folder_id_at_point(frames, NSMakePoint(997, 1056)) isEqual:@"ai"]); // within 4pt X tolerance
        assert(!sd_folder_id_at_point(frames, NSMakePoint(900, 1056)));

        __block NSString *droppedFID = nil;
        __block NSString *droppedBID = nil;
        SDCmdDragState *state = [SDCmdDragState new];
        state.onDrop = ^(NSString *fid, NSString *bid, NSString *name, NSString *path) {
            (void)name; (void)path;
            droppedFID = fid;
            droppedBID = bid;
        };
        // Case 1: AX resolves before mouseUp -> immediate drop.
        NSUInteger t1 = [state beginAtPoint:CGPointMake(800, 12)];
        [state resolveToken:t1 bundleID:@"com.example.one" name:@"One" path:@"/Applications/One.app"];
        assert([state endAtPoint:CGPointMake(1016, 12) targetFolderID:@"ai"]);
        assert([droppedFID isEqual:@"ai"] && [droppedBID isEqual:@"com.example.one"]);

        // Case 2: mouseUp arrives BEFORE AX reply -> deferred drop fires when AX resolves!
        droppedFID = nil; droppedBID = nil;
        NSUInteger t2 = [state beginAtPoint:CGPointMake(800, 12)];
        assert([state endAtPoint:CGPointMake(1050, 12) targetFolderID:@"base"]);
        assert(!droppedFID);
        [state resolveToken:t2 bundleID:@"com.example.two" name:@"Two" path:@"/Applications/Two.app"];
        assert([droppedFID isEqual:@"base"] && [droppedBID isEqual:@"com.example.two"]);

        // Case 3: Stale token ignored; short drag (< 12pt) rejected.
        droppedFID = nil; droppedBID = nil;
        NSUInteger t3 = [state beginAtPoint:CGPointMake(800, 12)];
        assert(![state endAtPoint:CGPointMake(805, 12) targetFolderID:@"ai"]);
        [state resolveToken:t3 bundleID:@"com.example.stale" name:@"Stale" path:@""];
        assert(!droppedFID);

        FakeBar *bar = [FakeBar new];
        SDCmdDrag *drag = [[SDCmdDrag alloc] initWithHost:bar reader:bar];

        // Nothing is followed until a status item is pressed.
        [drag moveTo:overAI];
        [drag endAt:overAI eventPoint:release];
        assert(![bar take].count);

        // The folder under the pointer lights up. An accepted drop keeps it lit for its own animation.
        [drag beginAt:press];
        assert([[bar take] isEqual:@[@"picked com.pause"]]);
        [drag moveTo:overBase];
        [drag moveTo:overBase];
        [drag moveTo:overAI];
        assert(([[bar take] isEqual:@[@"light base", @"dim base", @"light ai"]]));
        [drag endAt:overAI eventPoint:release];
        assert([[bar take] isEqual:@[@"drop com.pause Pause Pause.app ai"]]);
        [drag moveTo:overBase];
        assert(![bar take].count);

        // A quick drag can finish before Accessibility answers. The drop waits for the answer.
        bar.gate = dispatch_semaphore_create(0);
        [drag beginAt:press];
        [drag endAt:overAI eventPoint:release];
        assert(![bar take].count);
        dispatch_semaphore_signal(bar.gate);
        assert([[bar take] containsObject:@"drop com.pause Pause Pause.app ai"]);

        // Two drags in a row: the late answer for the first one is not used for the second.
        [drag beginAt:press];
        SDFolderItem *second = [[SDFolderItem alloc] initWithPath:@"/Applications/Hex.app" bundleID:@"com.hex" name:@"Hex"];
        dispatch_semaphore_t first = bar.gate;
        [bar take];
        bar.pressed = second;
        bar.gate = nil;
        [drag beginAt:press];
        [drag endAt:overAI eventPoint:release];
        dispatch_semaphore_signal(first);
        NSArray *log = [bar take];
        assert([log containsObject:@"drop com.hex Hex Hex.app ai"] && ![log containsObject:@"drop com.pause Pause Pause.app ai"]);

        // Released elsewhere, or barely moved: no drop, and the light goes out.
        [drag beginAt:press];
        [drag moveTo:overAI];
        [bar take];
        [drag endAt:nowhere eventPoint:CGPointMake(700, 400)];
        assert([[bar take] isEqual:@[@"dim ai"]]);
        [drag beginAt:press];
        [bar take];
        [drag endAt:overAI eventPoint:nudge];
        assert(![bar take].count);

        // The clock and other system items cannot go into a folder.
        bar.pressed = nil;
        [drag beginAt:press];
        assert(![bar take].count);
        [drag endAt:overAI eventPoint:release];
        assert(![bar take].count);

        // Cancelled in the middle, when the event tap stops.
        bar.pressed = second;
        [drag beginAt:press];
        [drag moveTo:overAI];
        [bar take];
        [drag cancel];
        assert([[bar take] isEqual:@[@"dim ai"]]);
        [drag endAt:overAI eventPoint:release];
        assert(![bar take].count);

        // Without folders in the menu bar nothing is looked up.
        bar.frames = @{};
        [drag beginAt:press];
        assert(![bar take].count);
        puts("folder_cmd_drag_tests: ok");
    }
}
