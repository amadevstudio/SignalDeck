#import <AppKit/AppKit.h>
#include <stdint.h>

// An explicitly labelled SOFTWARE dimming fallback. It never writes DDC,
// changes gamma, captures display content, or modifies persistent OS settings.
@interface SDShadeWindow : NSWindow
@end
@implementation SDShadeWindow
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
@end
static NSMutableDictionary<NSNumber *, NSWindow *> *shades;
static NSMutableDictionary<NSNumber *, NSNumber *> *levels;
static id change_observer;

void sd_dim_clear(void) {
    for (NSWindow *window in shades.allValues) [window orderOut:nil];
    [shades removeAllObjects];
    [levels removeAllObjects];
    if (change_observer) {
        [NSNotificationCenter.defaultCenter removeObserver:change_observer];
        change_observer=nil;
    }
}
static NSScreen *screen_for(uint32_t id) {
    for (NSScreen *screen in NSScreen.screens) {
        if ([screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue] == id) return screen;
    }
    return nil;
}
int32_t sd_dim_level(uint32_t id) {
    if (!NSThread.isMainThread || !screen_for(id)) return -1;
    NSNumber *n = levels[@(id)];
    return n ? n.intValue : 100;
}
int32_t sd_dim_set(uint32_t id,int32_t percent) {
    if (!NSThread.isMainThread || percent<20 || percent>100) return -1;
    NSScreen *screen=screen_for(id);
    if (!screen) return -1;
    NSNumber *key=@(id);
    NSWindow *window=shades[key];
    if (percent==100) {
        [window orderOut:nil];
        [shades removeObjectForKey:key];
        [levels removeObjectForKey:key];
        if (!shades.count) sd_dim_clear();
        return 0;
    }
    if (!shades) shades=[NSMutableDictionary new];
    if (!levels) levels=[NSMutableDictionary new];
    if (!window) {
        window=[[SDShadeWindow alloc] initWithContentRect:screen.frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
        window.releasedWhenClosed=NO;
        window.opaque=NO;
        window.backgroundColor=NSColor.blackColor;
        window.hasShadow=NO;
        // Never receive mouse or keyboard events; do not appear in Cmd+Tab.
        window.ignoresMouseEvents=YES;
        window.collectionBehavior=NSWindowCollectionBehaviorCanJoinAllSpaces|NSWindowCollectionBehaviorStationary|NSWindowCollectionBehaviorFullScreenAuxiliary|NSWindowCollectionBehaviorIgnoresCycle;
        window.level=NSStatusWindowLevel-1;
        window.sharingType=NSWindowSharingNone;
        shades[key]=window;
    }
    [window setFrame:screen.frame display:NO];
    window.alphaValue=1.0-(double)percent/100.0;
    levels[key]=@(percent);
    [window orderFrontRegardless];
    if (!change_observer) {
        // Clear all overlays after hotplug/arrangement changes. Never guess which
        // new monitor inherits an ID, and never darken a disconnected display.
        change_observer=[NSNotificationCenter.defaultCenter
            addObserverForName:NSApplicationDidChangeScreenParametersNotification object:nil queue:NSOperationQueue.mainQueue
            usingBlock:^(__unused NSNotification *note){sd_dim_clear();}];
    }
    return 0;
}
