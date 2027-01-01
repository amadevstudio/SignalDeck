#import "folder_drag_tap.h"
#import "menu_internal.h"
#import "menubar_folders.h"

@implementation SDDragTap {
    SDDockDrag *_dockDrag;
    SDCmdDrag *_cmdDrag;
    CFMachPortRef _tap;
    CFRunLoopSourceRef _source;
}

static CGEventRef onMouseEvent(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *userInfo) {
    (void)proxy;
    SDDragTap *owner = (__bridge SDDragTap *)userInfo;
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        if (owner->_tap) CGEventTapEnable(owner->_tap, true);
        return event;
    }
    CGPoint cg = CGEventGetLocation(event);
    NSPoint point = NSMakePoint(cg.x, NSMaxY(NSScreen.screens.firstObject.frame) - cg.y);
    if (type == kCGEventLeftMouseDown) {
        if (cg.y > SDMenuBarStripHeight) {
            if (sd_dock_strip_contains(point)) [owner->_dockDrag beginAt:point dockPoint:cg];
        } else if (CGEventGetFlags(event) & kCGEventFlagMaskCommand) {
            [owner->_cmdDrag beginAt:cg];
        }
    } else if (type == kCGEventLeftMouseDragged) {
        if (![owner->_dockDrag moveTo:point]) [owner->_cmdDrag moveTo:point];
    } else if (type == kCGEventLeftMouseUp) {
        if (![owner->_dockDrag endAt:point]) [owner->_cmdDrag endAt:point eventPoint:cg];
    }
    return event;
}

- (instancetype)initWithDockDrag:(SDDockDrag *)dockDrag cmdDrag:(SDCmdDrag *)cmdDrag {
    if ((self = [super init])) {
        _dockDrag = dockDrag;
        _cmdDrag = cmdDrag;
    }
    return self;
}

- (void)dealloc { [self stop]; }

- (void)start {
    if (_tap) return;
    CGEventMask mask = CGEventMaskBit(kCGEventLeftMouseDown) |
                       CGEventMaskBit(kCGEventLeftMouseDragged) |
                       CGEventMaskBit(kCGEventLeftMouseUp);
    _tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionListenOnly,
                            mask, onMouseEvent, (__bridge void *)self);
    if (!_tap) return;
    _source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, _tap, 0);
    CFRunLoopAddSource(CFRunLoopGetMain(), _source, kCFRunLoopCommonModes);
    CGEventTapEnable(_tap, true);
}

- (void)stop {
    [_dockDrag cancel];
    [_cmdDrag cancel];
    if (!_tap) return;
    CFRunLoopRemoveSource(CFRunLoopGetMain(), _source, kCFRunLoopCommonModes);
    CFRelease(_source);
    CFMachPortInvalidate(_tap);
    CFRelease(_tap);
    _source = NULL;
    _tap = NULL;
}

@end

@implementation SDLiveStatusItems
- (SDFolderItem *)itemAtPoint:(CGPoint)point {
    AXUIElementRef sys = AXUIElementCreateSystemWide(), hit = NULL;
    AXUIElementSetMessagingTimeout(sys, 0.25f);
    AXError err = AXUIElementCopyElementAtPosition(sys, (float)point.x, (float)point.y, &hit);
    CFRelease(sys);
    if (err != kAXErrorSuccess || !hit) return nil;
    pid_t pid = 0;
    AXUIElementGetPid(hit, &pid);
    CFRelease(hit);
    if (pid <= 0 || pid == getpid()) return nil;
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    NSString *bid = app.bundleIdentifier;
    NSArray *system = @[@"com.apple.MenuBarAgent", @"com.apple.TextInputMenuAgent", @"com.apple.controlcenter", @"local.signaldeck.app"];
    if (!bid.length || [system containsObject:bid]) return nil;
    return [[SDFolderItem alloc] initWithPath:app.bundleURL.path ?: @"" bundleID:bid name:app.localizedName ?: bid];
}
@end
